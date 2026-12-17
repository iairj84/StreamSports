import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/services/app_update_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';

AppRelease _release(int build, String version) => AppRelease(
      tag: 'v$version-$build',
      version: version,
      buildNumber: build,
      apkUrl: 'https://example.invalid/iptv-app.apk',
      sizeBytes: 80 * 1024 * 1024,
      notes: '',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('published release tags', () {
    test('version and build come out of the real tag format', () {
      final parsed = parseReleaseTag('v0.1.5-2470-sports-epg');
      expect(parsed.version, '0.1.5');
      expect(parsed.build, 2470);
    });

    test('a tag without a build number is compared by version only', () {
      final parsed = parseReleaseTag('v0.2.0');
      expect(parsed.version, '0.2.0');
      expect(parsed.build, 0);
    });

    test('a tag with no version at all does not look like an update', () {
      final parsed = parseReleaseTag('nightly');
      expect(parsed.build, 0);
      expect(
          _release(parsed.build, parsed.version)
              .isNewerThan(currentVersion: '0.1.5', currentBuild: 2470),
          isFalse);
    });
  });

  group('update ordering', () {
    test('only a higher build counts as an update', () {
      expect(
          _release(2471, '0.1.5')
              .isNewerThan(currentVersion: '0.1.5', currentBuild: 2470),
          isTrue);
      expect(
          _release(2470, '0.1.5')
              .isNewerThan(currentVersion: '0.1.5', currentBuild: 2470),
          isFalse);
    });

    test('a version-only release still updates an older install', () {
      expect(
          _release(0, '0.2.0')
              .isNewerThan(currentVersion: '0.1.5', currentBuild: 0),
          isTrue);
      expect(
          _release(0, '0.1.5')
              .isNewerThan(currentVersion: '0.1.5', currentBuild: 0),
          isFalse);
    });

    test('the label and size describe the download', () {
      final release = _release(2471, '0.1.5');
      expect(release.label, '0.1.5 (2471)');
      expect(release.sizeLabel, '80.0 MB');
    });
  });

  group('rolling mirrors', () {
    test('build comes out of the mirror body, not the digit-free tag', () {
      final parsed = AppUpdateService.parseMirrorBuild(
          'Rolling download.\n\n- Build: 0.2.61 (2554)\n- Size: 1 bytes\n');
      expect(parsed.version, '0.2.61');
      expect(parsed.build, 2554);
    });

    test('a mirror body without a build line offers no update', () {
      final parsed = AppUpdateService.parseMirrorBuild('Rolling download.\n');
      expect(parsed.version, isEmpty);
      expect(parsed.build, 0);
    });
  });

  group('testers on an early build', () {
    bool adopt({required int current, required int stable,
        required bool chose, required bool early}) =>
        AppUpdateService.shouldAdoptEarly(
          currentBuild: current,
          stableBuild: stable,
          choseChannel: chose,
          followsEarly: early,
        );

    test('a build ahead of stable with no channel chosen follows early', () {
      expect(adopt(current: 2584, stable: 2583, chose: false, early: false),
          isTrue);
    });

    test('an install level with stable stays on stable', () {
      expect(adopt(current: 2583, stable: 2583, chose: false, early: false),
          isFalse);
      expect(adopt(current: 2582, stable: 2583, chose: false, early: false),
          isFalse);
    });

    test('a channel the viewer picked is never overridden', () {
      expect(adopt(current: 2584, stable: 2583, chose: true, early: false),
          isFalse);
      expect(adopt(current: 2584, stable: 2583, chose: true, early: true),
          isFalse);
    });

    test('an unreadable stable mirror marks nothing as early', () {
      expect(adopt(current: 2584, stable: 0, chose: false, early: false),
          isFalse);
    });
  });

  group('stored channel choice', () {
    test('the untouched default is not a choice, picking one is', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      expect(storage.getUpdateChannel(), AppConstants.updateChannelStable);
      expect(storage.hasUpdateChannelChoice(), isFalse);
      await storage.setUpdateChannel(AppConstants.updateChannelEarly);
      expect(storage.hasUpdateChannelChoice(), isTrue);
      await storage.setUpdateChannel(AppConstants.updateChannelStable);
      expect(storage.hasUpdateChannelChoice(), isTrue);
    });
  });

  group('published checksum', () {
    const hex =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

    test('the digest comes out of the mirror and versioned release bodies', () {
      expect(
          parseReleaseSha256('Rolling download.\n\n'
              '- Build: 0.2.61 (2554)\n- Size: 1 bytes\n- SHA-256: $hex'),
          hex);
      expect(
          parseReleaseSha256('## Checksum\n\nSHA-256  ${hex.toUpperCase()}\n'),
          hex);
      expect(parseReleaseSha256('Rolling download.\n'), isEmpty);
    });

    test('a short or non-hex value is not a digest', () {
      expect(parseReleaseSha256('SHA-256: 1234'), isEmpty);
      expect(parseReleaseSha256('SHA-256: ${'g' * 64}'), isEmpty);
    });
  });

  group('downloaded APK integrity', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp
          .createTemp('streamsports-update-test-');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    AppRelease releaseFor(List<int> bytes,
            {String? digest, int? sizeBytes}) =>
        AppRelease(
          tag: 'v0.2.99-9999',
          version: '0.2.99',
          buildNumber: 9999,
          apkUrl: 'https://example.invalid/iptv-app.apk',
          sizeBytes: sizeBytes ?? bytes.length,
          notes: '',
          sha256: digest ?? sha256.convert(bytes).toString(),
        );

    MockClient serving(List<int> bytes) =>
        MockClient((request) async => http.Response.bytes(bytes, 200));

    Future<AppUpdateService> serviceFor(AppRelease release) async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      final service = AppUpdateService(storage);
      service.available = release;
      return service;
    }

    test('a download that matches the published size and digest succeeds',
        () async {
      final bytes = List<int>.generate(1024, (i) => i % 251);
      final service = await serviceFor(releaseFor(bytes));

      final file = await service.download(
          client: serving(bytes), directory: temp);

      expect(file, isNotNull);
      expect(service.error, isNull);
      expect(await file!.readAsBytes(), bytes);
    });

    test('bytes that do not match the published digest are refused', () async {
      final bytes = List<int>.generate(1024, (i) => i % 251);
      final swapped = List<int>.of(bytes)..[0] = (bytes[0] + 1) % 256;
      final service = await serviceFor(releaseFor(bytes));

      final file = await service.download(
          client: serving(swapped), directory: temp);

      expect(file, isNull);
      expect(service.error, contains('checksum'));
      expect(temp.listSync(), isEmpty,
          reason: 'a bad download must not stay beside the installer cache');
    });

    test('a download shorter than the published size is refused', () async {
      final bytes = List<int>.generate(1024, (i) => i % 251);
      final service =
          await serviceFor(releaseFor(bytes, sizeBytes: bytes.length + 10));

      final file = await service.download(
          client: serving(bytes), directory: temp);

      expect(file, isNull);
      expect(service.error, contains('incomplete'));
      expect(temp.listSync(), isEmpty);
    });

    test('install refuses a file that changed after download', () async {
      final bytes = List<int>.generate(1024, (i) => i % 251);
      final service = await serviceFor(releaseFor(bytes));
      final file = await service.download(
          client: serving(bytes), directory: temp);
      expect(file, isNotNull);

      // Tamper with the cached file, keeping its length, and record whether
      // Android's installer channel is ever called.
      final tampered = List<int>.of(bytes)..[1] = (bytes[1] + 1) % 256;
      await file!.writeAsBytes(tampered);
      var installerCalls = 0;
      const channel = MethodChannel('com.nox.nox_iptv/updater');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        installerCalls++;
        return 'started';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final result = await service.install();

      expect(result, AppInstallResult.failed);
      expect(service.error, contains('checksum'));
      expect(installerCalls, 0);
    });
  });
}
