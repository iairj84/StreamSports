import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

import '../models/surface_style.dart';
import '../utils/constants.dart';
import 'app_preferences.dart';
import 'device_memory_service.dart';
import 'playlist_manager.dart';
import 'settings_bundle.dart'
    show TransferSection, transferBaseKey, transferSectionOf;
import 'storage_service.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_merge.dart';
import 'sync_payload.dart';

/// Keys applied the moment they arrive, while the app runs: everything that is
/// curation rather than configuration, plus the theme. Services read these
/// through hooks that re-read storage (`applyActiveViewer`,
/// `applyChannelNames`, the palette setters), so a value written underneath
/// them cannot be saved back over.
///
/// Everything else — playlists, settings, sports picks — is held for the next
/// launch, where the sync before the services load writes it first.
bool syncAppliesLive(String key) {
  final base = transferBaseKey(key);
  if (base == AppConstants.keyPaletteId ||
      base == AppConstants.keySurfaceStyle) {
    return true;
  }
  return transferSectionOf(key) == TransferSection.lists;
}

/// Household cloud sync: one pull at startup before the services load, a
/// debounced push when something changes, live keys applied at once and the
/// rest held for the next launch.
///
/// The service keeps the last agreed snapshot (`_base`, persisted as
/// `vesper_sync_cursor`) and a hash of what the preferences held after the
/// last round (`_applied`). A preference that differs from `_applied` is a
/// local edit; a preference that matches it takes the agreed value. That is
/// what keeps an unapplied merged value from being mistaken for an edit and
/// pushed back over the household — the failure the deferred keys exist to
/// avoid.
class CloudSyncService {
  CloudSyncService(this._storage);

  final StorageService _storage;

  /// A slow store never blocks the splash past this.
  static const Duration startupBudget = Duration(seconds: 4);

  /// At most one push per two minutes, with the trailing change always flushed.
  static const Duration pushDebounce = Duration(minutes: 2);

  /// Change detection is a local fingerprint, not a hook in every writer: fold
  /// the synced keys' names and value identities and compare. Nothing is
  /// encoded and nothing is sent unless it moved.
  static const Duration tickEvery = Duration(seconds: 60);

  PlaylistManager? _lists;
  AppPreferences? _prefs;

  Timer? _tick;
  Timer? _trailing;
  bool _pushing = false;
  bool _pushQueued = false;
  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  SyncSnapshot _base = const SyncSnapshot(values: <String, Object?>{});
  int _version = 0;
  Map<String, String> _applied = const {};

  /// The last named stopping state, for the Sync screen. Null while the last
  /// round converged.
  SyncFailure? lastFailure;

  bool get isLinked =>
      _storage.getSyncSecret() != null && _storage.getSyncServer().isNotEmpty;

  /// Live-apply needs the services that re-read storage. Called from bootstrap
  /// once they exist; before that, rounds write straight to preferences.
  void attachLive({
    required PlaylistManager playlistManager,
    required AppPreferences preferences,
  }) {
    _lists = playlistManager;
    _prefs = preferences;
  }

  /// Pull once at startup, before the services load, and write everything —
  /// live and deferred alike, since nothing has read the old values yet. A
  /// slow or failed store leaves local data intact and never blocks the splash
  /// past [budget].
  Future<SyncRun?> syncBeforeLoad({Duration budget = startupBudget}) async {
    final keys = await _loadKeys();
    if (keys == null) return null;
    _restoreCursor();
    final client = SyncClient(base: _storage.getSyncServer());
    try {
      final run = await _round(client, keys, writeAll: true).timeout(budget);
      lastFailure = null;
      return run;
    } on TimeoutException {
      // A slow store never blocks the splash; the tick retries later.
      return null;
    } on SyncException catch (e) {
      lastFailure = e.failure;
      return null;
    } on Exception catch (e) {
      // Startup must survive the sync, not the other way round.
      debugPrint('Cloud sync: startup round failed: ${e.runtimeType}');
      lastFailure = SyncFailure.server;
      return null;
    } finally {
      client.close();
    }
  }

  /// Start the fingerprint tick. Only while linked; the tick sends nothing when
  /// nothing changed.
  void start() {
    if (!isLinked || _tick != null) return;
    _tick = Timer.periodic(tickEvery, (_) => unawaited(_onTick()));
  }

  void stop() {
    _tick?.cancel();
    _tick = null;
    _trailing?.cancel();
    _trailing = null;
  }

  /// Push now when something changed: the backgrounding flush and the
  /// player-exit flush, so a session ends with the store up to date instead of
  /// waiting on a timer that will never fire again.
  Future<void> flush() async {
    if (!isLinked || _pushing) {
      if (isLinked) _pushQueued = true;
      return;
    }
    _trailing?.cancel();
    _trailing = null;
    await _doPush();
  }

  Future<void> _onTick() async {
    if (_pushing) return;
    if (sameSnapshotContent(_buildOurs().values, _base.values)) return;
    _schedulePush();
  }

  void _schedulePush() {
    if (_pushing) {
      _pushQueued = true;
      return;
    }
    final elapsed = DateTime.now().difference(_lastPush);
    if (elapsed >= pushDebounce) {
      unawaited(_doPush());
      return;
    }
    // The trailing change is always flushed: the timer covers the wait, not
    // the change.
    _trailing ??= Timer(pushDebounce - elapsed, () {
      _trailing = null;
      unawaited(_doPush());
    });
  }

  Future<void> _doPush() async {
    if (_pushing) {
      _pushQueued = true;
      return;
    }
    _pushing = true;
    try {
      do {
        _pushQueued = false;
        // Nothing moved locally since the last agreement: skip the request
        // entirely, including the 304. A round that only adopts the store's
        // newer snapshot still resets the debounce, so a burst of remote-only
        // changes cannot starve a local edit behind a full two minutes.
        if (sameSnapshotContent(_buildOurs().values, _base.values)) return;
        final keys = await _loadKeys();
        if (keys == null) return;
        final client = SyncClient(base: _storage.getSyncServer());
        try {
          final run = await _round(client, keys, writeAll: false);
          if (run.uploaded || run.changed) _lastPush = DateTime.now();
          lastFailure = null;
        } on SyncException catch (e) {
          lastFailure = e.failure;
        } finally {
          client.close();
        }
      } while (_pushQueued);
    } finally {
      _pushing = false;
    }
  }

  /// One pull-merge-push round against [client]. `writeAll` is startup only:
  /// mid-session, deferred keys are merged and persisted but not written, so
  /// they reach the preferences at the next launch instead of under a running
  /// service.
  Future<SyncRun> _round(SyncClient client, SyncKeys keys,
      {required bool writeAll}) async {
    final ours = _buildOurs();
    final device = await _deviceId();
    final run = await client.sync(
      keys: keys,
      deviceId: device,
      local: ours,
      base: _base,
      version: _version > 0 ? _version : null,
      deviceName: await _deviceName(),
    );
    _base = SyncSnapshot(values: run.merged.values, stamps: run.merged.stamps);
    _version = run.version;

    final before = _storage.rawPreferences();
    final toWrite = <String, Object?>{};
    for (final entry in run.merged.values.entries) {
      if (writeAll || syncAppliesLive(entry.key)) {
        toWrite[entry.key] = entry.value;
      }
    }
    final toRemove = <String>[
      for (final key in before.keys)
        if (isSyncedPreference(key) &&
            !run.merged.values.containsKey(key) &&
            (writeAll || syncAppliesLive(key)))
          key,
    ];
    var touchedLive = false;
    if (toWrite.isNotEmpty || toRemove.isNotEmpty) {
      await _storage.replaceRawPreferences(toWrite, remove: toRemove);
      if (!writeAll) {
        touchedLive = toWrite.keys.any((key) =>
                _fingerprintOf(before[key]) != _fingerprintOf(toWrite[key])) ||
            toRemove.isNotEmpty;
      }
    }

    // `_applied` tracks what the preferences hold, not what was agreed: a
    // deferred key keeps its preferences hash until a launch writes it.
    final applied = Map<String, String>.from(_applied);
    for (final key in toWrite.keys) {
      applied[key] = _fingerprintOf(toWrite[key]!)!;
    }
    for (final key in toRemove) {
      applied.remove(key);
    }
    _applied = applied;
    await _persistCursor();

    if (touchedLive) await _applyLive();
    return run;
  }

  /// Our side of the merge: the agreed value everywhere the viewer has not
  /// touched, the preference with a fresh stamp everywhere they have — except
  /// on a first sync, where every local value is stamped 0 ("age unknown").
  /// A TV joining with factory defaults must adopt the household's theme, not
  /// outrank it with a newer stamp on a value nobody chose.
  SyncSnapshot _buildOurs() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final firstSync = _version == 0 && _base.isEmpty;
    final prefs = _storage.rawPreferences();
    final values = <String, Object?>{};
    final stamps = <String, int>{};
    final keys = <String>{
      for (final key in prefs.keys)
        if (isSyncedPreference(key)) key,
      ..._base.values.keys,
    };
    for (final key in keys) {
      final current = prefs[key];
      final changed = _fingerprintOf(current) != _applied[key];
      if (!changed) {
        // Untouched since the last round: ours is the agreed value, even where
        // the preferences still hold an older deferred one.
        if (_base.values.containsKey(key)) {
          values[key] = _base.values[key];
          stamps[key] = _base.stamps[key] ?? 0;
        }
        continue;
      }
      if (current == null) continue; // removed on this TV
      values[key] = current;
      stamps[key] = _base.stamps[key] ?? (firstSync ? 0 : now);
    }
    return SyncSnapshot(values: values, stamps: stamps);
  }

  /// Re-read what the stored overrides changed and rebuild the guide with the
  /// new lists, without touching the catalogue underneath a playing stream.
  Future<void> _applyLive() async {
    final manager = _lists;
    final preferences = _prefs;
    manager?.applyActiveViewer();
    manager?.applyChannelNames();
    if (preferences != null) {
      final paletteId = _storage.getPaletteId();
      if (preferences.palette.id != paletteId) {
        for (final palette in AppConstants.cyberpunkPalettes) {
          if (palette.id == paletteId) {
            await preferences.setPalette(palette);
            break;
          }
        }
      }
      final surfaceId = _storage.getSurfaceStyleId();
      if (preferences.surfaceStyle.name != surfaceId) {
        await preferences.setSurfaceStyle(SurfaceTokens.fromId(surfaceId));
      }
    }
  }

  Future<SyncKeys?> _loadKeys() async {
    final server = _storage.getSyncServer();
    final encoded = _storage.getSyncSecret();
    if (server.isEmpty || encoded == null) return null;
    try {
      return await SyncKeys.fromSecret(base64Decode(encoded));
    } catch (_) {
      return null;
    }
  }

  /// What this device calls itself. Published with every round, so the other
  /// devices see a name without this one ever opening the Sync screen. Android's
  /// own name is the fallback, kept here once so a rejoin reuses it.
  Future<String> _deviceName() async {
    final stored = _storage.getSyncDeviceName();
    if (stored != null && stored.isNotEmpty) return stored;
    final name = await DeviceTypeService.transferName();
    await _storage.setSyncDeviceName(name);
    return name;
  }

  Future<String> _deviceId() async {
    final existing = _storage.getSyncDevice();
    if (existing != null && existing.isNotEmpty) return existing;
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final random = Random.secure();
    final id = List.generate(16, (_) => alphabet[random.nextInt(alphabet.length)]).join();
    await _storage.setSyncDevice(id);
    return id;
  }

  void _restoreCursor() {
    _base = const SyncSnapshot(values: <String, Object?>{});
    _version = 0;
    _applied = const {};
    final raw = _storage.getSyncCursor();
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final values = _stringKeyed(decoded['values']);
      if (values == null) return;
      final stamps = _stringKeyed(decoded['stamps']) ?? const {};
      final applied = _stringKeyed(decoded['applied']) ?? const {};
      _base = SyncSnapshot(
        values: values,
        stamps: {
          for (final entry in stamps.entries)
            if (entry.value is int) entry.key: entry.value as int,
        },
      );
      _applied = {
        for (final entry in applied.entries)
          if (entry.value is String) entry.key: entry.value as String,
      };
      final version = decoded['version'];
      _version = version is int ? version : 0;
    } catch (_) {
      // A cursor this build cannot read is a first sync, not a startup error.
      _base = const SyncSnapshot(values: <String, Object?>{});
      _version = 0;
      _applied = const {};
    }
  }

  Future<void> _persistCursor() => _storage.setSyncCursor(jsonEncode({
        'version': _version,
        'values': _base.values,
        'stamps': _base.stamps,
        'applied': _applied,
      }));

  /// A JSON object with string keys, or null when [value] is not one. The
  /// cursor is this device's own write, but a hand-edited preference file
  /// must still read as a first sync rather than a startup error.
  static Map<String, Object?>? _stringKeyed(Object? value) {
    if (value is! Map) return null;
    return {
      for (final entry in value.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  /// Value identity for change detection: the JSON text hashed, so a replaced
  /// but identical value costs nothing. Null for a missing preference.
  static String? _fingerprintOf(Object? value) {
    if (value == null) return null;
    try {
      return crypto.sha256.convert(utf8.encode(jsonEncode(value))).toString();
    } catch (_) {
      return null;
    }
  }
}
