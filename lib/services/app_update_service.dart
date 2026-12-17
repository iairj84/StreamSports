import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../utils/constants.dart';
import 'storage_service.dart';

/// One published build, as listed in the project's GitHub releases.
@immutable
class AppRelease {
  const AppRelease({
    required this.tag,
    required this.version,
    required this.buildNumber,
    required this.apkUrl,
    required this.sizeBytes,
    required this.notes,
    this.isEarly = false,
    this.sha256 = '',
  });

  /// The release tag exactly as published (`v0.1.5-2470`).
  final String tag;
  final String version;

  /// Android versionCode parsed out of the tag; 0 when the tag carries none.
  final int buildNumber;
  final String apkUrl;
  final int sizeBytes;
  final String notes;

  /// Published SHA-256 of the APK in lowercase hex, or empty when the release
  /// body carries none. Compared against the downloaded bytes before install.
  final String sha256;

  /// True when this build came from the `beta-latest` rolling release rather
  /// than `stable-latest`, so the offer can name its channel.
  final bool isEarly;

  String get label => buildNumber > 0 ? '$version ($buildNumber)' : version;

  String get sizeLabel => sizeBytes <= 0
      ? ''
      : '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  /// Newer than the running build. Build numbers are the real ordering (a
  /// version string alone can't tell two builds of 0.1.5 apart), falling back
  /// to the version string only for tags that don't carry one.
  bool isNewerThan({required String currentVersion, required int currentBuild}) {
    if (buildNumber > 0 && currentBuild > 0) return buildNumber > currentBuild;
    return _compareVersions(version, currentVersion) > 0;
  }
}

/// `v0.1.5-2470-sports-epg` -> version `0.1.5`, build `2470`.
({String version, int build}) parseReleaseTag(String tag) {
  final versionMatch = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(tag);
  if (versionMatch == null) return (version: tag, build: 0);
  final buildMatch =
      RegExp(r'(\d+)').firstMatch(tag.substring(versionMatch.end));
  return (
    version: versionMatch.group(0)!,
    build: int.tryParse(buildMatch?.group(1) ?? '') ?? 0,
  );
}

int _compareVersions(String a, String b) {
  final left = a.split('.');
  final right = b.split('.');
  for (var i = 0; i < left.length || i < right.length; i++) {
    final l = i < left.length ? int.tryParse(left[i]) ?? 0 : 0;
    final r = i < right.length ? int.tryParse(right[i]) ?? 0 : 0;
    if (l != r) return l.compareTo(r);
  }
  return 0;
}

/// Published SHA-256 of the APK, from either the mirror body
/// (`- SHA-256: <hex>`) or a versioned release body (`SHA-256  <hex>`).
/// Empty when the body carries no 64-character hex digest.
String parseReleaseSha256(String body) {
  final match = RegExp(r'SHA-256[:\s]+([0-9a-fA-F]{64})\b').firstMatch(body);
  return match?.group(1)?.toLowerCase() ?? '';
}

/// Lowercase hex SHA-256 of [file], read in chunks so a 60 MB APK does not sit
/// in memory all at once.
Future<String> fileSha256(File file) async {
  final collector = _DigestCollector();
  final input = sha256.startChunkedConversion(collector);
  await for (final chunk in file.openRead()) {
    input.add(chunk);
  }
  input.close();
  return (collector.value ?? sha256.convert(const [])).toString();
}

class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// What happened when a downloaded APK was handed to the package installer.
enum AppInstallResult { started, needsPermission, missingFile, failed }

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);
  final String message;
}

/// In-app updates from the project's own GitHub releases.
///
/// There is no store listing to notify anyone, so this is the whole update
/// path: find the newest release with an APK asset, download it into the app
/// cache, then let Android's package installer replace the app in place. Data
/// survives because the package id and signing key never change.
class AppUpdateService extends ChangeNotifier {
  AppUpdateService(this._storage);

  static const MethodChannel _channel =
      MethodChannel('com.nox.nox_iptv/updater');

  /// How often a background check may run. App start is the only trigger, so
  /// an hourly interval keeps a fresh build within reach of the next launch
  /// without hitting GitHub on every rebuild of the widget tree.
  static const Duration checkInterval = Duration(hours: 1);

  final StorageService _storage;

  PackageInfo? _info;
  File? _downloaded;
  bool _checkedThisSession = false;

  AppRelease? available;
  bool checking = false;
  bool downloading = false;
  double? downloadProgress;
  String? error;

  /// True once a check completed in this session, so the UI can tell
  /// "nothing found" apart from "not asked yet".
  bool checked = false;

  bool get isAndroid => !kIsWeb && Platform.isAndroid;
  bool get hasDownload => _downloaded?.existsSync() ?? false;
  String get currentVersion => _info?.version ?? '—';
  String get currentLabel => _info == null
      ? '—'
      : '${_info!.version} (${_info!.buildNumber})';

  /// Which rolling release this install follows. Stable by default so a
  /// viewer who never opts in is never offered a beta.
  String get channel => _storage.getUpdateChannel();
  bool get includeEarly => channel == AppConstants.updateChannelEarly;
  String get rollingTag => includeEarly ? 'beta-latest' : 'stable-latest';

  Future<void> setChannel(String next) async {
    await setChannelLocally(next);
    await check(manual: true);
  }

  /// Records the channel and drops any release belonging to the old one,
  /// without asking the feed. Used when the channel arrives from a phone:
  /// the viewer is waiting for the TV to accept a form, and a slow network
  /// must not sit between the phone and its confirmation. The next check
  /// ([channel] reads storage every time) follows the new value.
  Future<void> setChannelLocally(String next) async {
    await _storage.setUpdateChannel(next);
    _downloaded = null;
    available = null;
    _checkedThisSession = false;
    notifyListeners();
  }

  Future<void> load() async {
    if (_info != null) return;
    _info = await PackageInfo.fromPlatform();
    notifyListeners();
  }

  /// Asks GitHub for the newest published APK and stores it in [available]
  /// only when it is actually newer than this build.
  Future<AppRelease?> check({bool manual = false}) async {
    if (checking) return available;
    checking = true;
    error = null;
    if (manual) checked = false;
    notifyListeners();
    try {
      await load();
      final build = int.tryParse(_info?.buildNumber ?? '') ?? 0;
      var release = await _latestRelease();
      if (_isUnchosenEarlyInstall(release, build)) {
        // The build is ahead of the stable mirror, so it came from
        // `beta-latest`; follow the feed it came from. See [shouldAdoptEarly].
        await _storage.setUpdateChannel(AppConstants.updateChannelEarly);
        release = await _latestRelease();
      }
      available = release != null &&
              release.isNewerThan(
                  currentVersion: currentVersion, currentBuild: build)
          ? release
          : null;
      await _storage.setLastUpdateCheck(DateTime.now());
      return available;
    } on AppUpdateException catch (e) {
      error = e.message;
      return null;
    } catch (_) {
      error =
          'Could not reach the update server. Check the connection and try again.';
      return null;
    } finally {
      checking = false;
      checked = true;
      notifyListeners();
    }
  }

  /// Startup check: at most once per [checkInterval], skipped entirely for a
  /// build the viewer already said to skip. Returns the release to offer, if
  /// any.
  Future<AppRelease?> checkIfDue() async {
    if (_checkedThisSession) return available;
    _checkedThisSession = true;
    final last = _storage.getLastUpdateCheck();
    if (last != null && DateTime.now().difference(last) < checkInterval) {
      return available;
    }
    final release = await check();
    if (release == null) return null;
    if (_storage.getSkippedUpdateVersion() == release.tag) return null;
    return release;
  }

  /// The whole adoption rule, pure so a test can pin it without a feed: the
  /// running build is ahead of the stable mirror, no channel was ever chosen,
  /// and this install is still on the default.
  ///
  /// Build numbers are the only ordering (see [AppRelease.isNewerThan]) and
  /// promotion never raises the number, so stable is never older than a
  /// stable install — only a build published to `beta-latest` can be ahead of
  /// it. Without this, a tester who installed `StreamSports-early.apk` kept
  /// the default stable channel, whose newest build is the last promotion and
  /// therefore behind theirs: the startup prompt asks for something newer and
  /// never fires.
  static bool shouldAdoptEarly({
    required int currentBuild,
    required int stableBuild,
    required bool choseChannel,
    required bool followsEarly,
  }) =>
      !followsEarly &&
      !choseChannel &&
      stableBuild > 0 &&
      currentBuild > stableBuild;

  bool _isUnchosenEarlyInstall(AppRelease? stableRelease, int currentBuild) =>
      shouldAdoptEarly(
        currentBuild: currentBuild,
        stableBuild: stableRelease?.buildNumber ?? 0,
        choseChannel: _storage.hasUpdateChannelChoice(),
        followsEarly: includeEarly,
      );

  Future<Map<String, dynamic>? > _rollingRelease() async {
    final response = await http
        .get(
          Uri.parse(
              'https://api.github.com/repos/${AppConstants.updateRepository}/releases/tags/$rollingTag'),
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': AppConstants.appName,
          },
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) return null;
    if (response.statusCode == 403) {
      throw const AppUpdateException(
          'The update server is rate limiting this device. Try again later.');
    }
    if (response.statusCode != 200) {
      throw AppUpdateException(
          'The update server answered ${response.statusCode}. Try again later.');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded['draft'] == true) return null;
    return decoded;
  }

  /// `... - Build: 0.2.61 (2554) ...` -> version + build of the rolling
  /// mirror's payload. Rolling tags carry no digits on purpose, so the build
  /// has to come from the body the mirror tool writes.
  static ({String version, int build}) parseMirrorBuild(String body) {
    final match =
        RegExp(r'Build:\s*(\d+\.\d+\.\d+)\s*\((\d+)\)').firstMatch(body);
    if (match == null) return (version: '', build: 0);
    return (version: match.group(1)!, build: int.tryParse(match.group(2)!) ?? 0);
  }

  static Map<String, dynamic>? _firstApkAsset(Map<String, dynamic> entry) {
    final assets = entry['assets'];
    if (assets is! List) return null;
    for (final asset in assets) {
      if (asset is! Map<String, dynamic>) continue;
      final name = (asset['name'] as String? ?? '').toLowerCase();
      if (!name.endsWith('.apk')) continue;
      if ((asset['browser_download_url'] as String? ?? '').isEmpty) continue;
      return asset;
    }
    return null;
  }

  Future<AppRelease?> _latestRelease() async {
    final entry = await _rollingRelease();
    if (entry == null) return null;
    final apk = _firstApkAsset(entry);
    if (apk == null) return null;
    final body = (entry['body'] as String? ?? '').trim();
    final parsed = parseMirrorBuild(body);
    if (parsed.version.isEmpty || parsed.build <= 0) return null;
    var digest = parseReleaseSha256(body);
    String notes = body;
    try {
      final response = await http
          .get(
            Uri.parse(
                'https://api.github.com/repos/${AppConstants.updateRepository}/releases/tags/v${parsed.version}-${parsed.build}'),
            headers: const {
              'Accept': 'application/vnd.github+json',
              'User-Agent': AppConstants.appName,
            },
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          final versioned = (decoded['body'] as String? ?? '').trim();
          if (versioned.isNotEmpty) {
            notes = versioned;
            if (digest.isEmpty) digest = parseReleaseSha256(versioned);
          }
        }
      }
    } catch (_) {
      // Mirror body already describes the build; versioned notes are a bonus.
    }
    return AppRelease(
      tag: 'v${parsed.version}-${parsed.build}',
      version: parsed.version,
      buildNumber: parsed.build,
      apkUrl: (apk['browser_download_url'] as String?) ?? '',
      sizeBytes: (apk['size'] as num?)?.toInt() ?? 0,
      notes: notes,
      isEarly: includeEarly,
      sha256: digest,
    );
  }

  /// Downloads [available] into the cache directory. Returns null on failure,
  /// leaving [error] set for the UI. [client] and [directory] are test seams;
  /// the app passes neither.
  Future<File?> download({http.Client? client, Directory? directory}) async {
    final release = available;
    if (release == null || downloading) return _downloaded;
    downloading = true;
    downloadProgress = 0;
    error = null;
    notifyListeners();
    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    IOSink? sink;
    try {
      final dir = directory ??
          Directory('${(await getTemporaryDirectory()).path}/updates');
      await dir.create(recursive: true);
      // Cache is reclaimable by the OS anyway; never keep two installers.
      for (final stale in dir.listSync()) {
        try {
          stale.deleteSync();
        } catch (_) {
          // Another process still holds it — harmless, the new file is named
          // after this release anyway.
        }
      }
      final safeTag = release.tag.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-');
      final file = File('${dir.path}/StreamSports-$safeTag.apk');
      final request = http.Request('GET', Uri.parse(release.apkUrl))
        ..headers['User-Agent'] = AppConstants.appName;
      final response = await httpClient.send(request).timeout(
            const Duration(seconds: 30),
          );
      if (response.statusCode != 200) {
        throw AppUpdateException(
            'The update download failed (${response.statusCode}).');
      }
      sink = file.openWrite();
      final total = response.contentLength ?? release.sizeBytes;
      var received = 0;
      var reported = -1;
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total <= 0) continue;
        final percent = ((received / total) * 100).floor();
        if (percent == reported) continue;
        reported = percent;
        downloadProgress = received / total;
        notifyListeners();
      }
      await sink.flush();
      await sink.close();
      sink = null;
      final problem = await _integrityError(file, release);
      if (problem != null) {
        await file.delete();
        throw AppUpdateException(problem);
      }
      _downloaded = file;
      downloadProgress = 1;
      return file;
    } on AppUpdateException catch (e) {
      error = e.message;
      return null;
    } catch (_) {
      error = 'The update could not be downloaded. Try again.';
      return null;
    } finally {
      try {
        await sink?.close();
      } catch (_) {
        // Partial file is deleted by the next download attempt.
      }
      if (ownClient) httpClient.close();
      downloading = false;
      notifyListeners();
    }
  }

  /// Why [file] does not match [release]'s published size or digest, or null
  /// when it matches (or the release carries no digest to compare).
  static Future<String?> _integrityError(File file, AppRelease? release) async {
    if (release == null) return null;
    final length = await file.length();
    if (release.sizeBytes > 0 && length != release.sizeBytes) {
      return 'The update download was incomplete. Nothing was installed. '
          'Download it again.';
    }
    final expected = release.sha256.toLowerCase();
    if (expected.isEmpty) return null;
    final digest = await fileSha256(file);
    if (digest != expected) {
      return 'The update download did not match its published checksum. '
          'Nothing was installed. Download it again.';
    }
    return null;
  }

  /// Hands the downloaded APK to Android's package installer.
  Future<AppInstallResult> install() async {
    final file = _downloaded;
    if (file == null || !file.existsSync()) {
      return isAndroid ? AppInstallResult.missingFile : AppInstallResult.failed;
    }
    // Check the bytes against the published size and digest before opening
    // the installer, so a truncated or swapped download stops here with a
    // clear message instead of at Android's package check.
    final problem = await _integrityError(file, available);
    if (problem != null) {
      error = problem;
      return AppInstallResult.failed;
    }
    if (!isAndroid) return AppInstallResult.failed;
    try {
      final result =
          await _channel.invokeMethod<String>('installApk', {'path': file.path});
      switch (result) {
        case 'started':
          return AppInstallResult.started;
        case 'permission':
          return AppInstallResult.needsPermission;
        case 'missing':
          return AppInstallResult.missingFile;
        default:
          return AppInstallResult.failed;
      }
    } on PlatformException catch (e) {
      error = e.message;
      return AppInstallResult.failed;
    } catch (_) {
      return AppInstallResult.failed;
    }
  }

  /// Opens the system screen that grants "install unknown apps" to this app —
  /// Android requires that switch before a package installer intent may run.
  Future<void> openInstallPermissionSettings() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod('openInstallSettings');
    } catch (_) {
      // Nothing else to do: the installer will ask again next attempt.
    }
  }

  /// Remember this build so the startup prompt stops offering it.
  Future<void> skipCurrent() async {
    final tag = available?.tag;
    if (tag != null) await _storage.setSkippedUpdateVersion(tag);
  }

  /// Forget the current offer (used by a cancelled prompt).
  void dismiss() {
    available = null;
    notifyListeners();
  }
}
