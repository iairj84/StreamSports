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
/// Playlists are applied at once too when nothing is playing and the playlist
/// manager is idle, so a TV that joins or checks now shows them without a
/// restart. While a stream runs they wait, like settings and sports picks, for
/// the sync before the services load at the next launch.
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
  bool Function()? _canApplyPlaylists;
  Future<void> Function()? _reloadPlaylists;

  Timer? _tick;
  Timer? _trailing;
  bool _pushing = false;
  bool _pushQueued = false;
  bool _checkQueued = false;
  bool _replacePending = false;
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
  ///
  /// [canApplyPlaylists] says whether a synced playlist list may be written and
  /// loaded now (nothing playing, no playlist operation in flight).
  /// [reloadPlaylists] rebuilds the playlist sessions from storage once a
  /// synced list has been written.
  void attachLive({
    PlaylistManager? playlistManager,
    AppPreferences? preferences,
    bool Function()? canApplyPlaylists,
    Future<void> Function()? reloadPlaylists,
  }) {
    _lists = playlistManager;
    _prefs = preferences;
    _canApplyPlaylists = canApplyPlaylists;
    _reloadPlaylists = reloadPlaylists;
  }

  bool _playlistsApplyNow() => _canApplyPlaylists?.call() ?? false;

  /// Pull once at startup, before the services load, and write everything —
  /// live and deferred alike, since nothing has read the old values yet. A
  /// slow or failed store leaves local data intact and never blocks the splash
  /// past [budget].
  Future<SyncRun?> syncBeforeLoad({Duration budget = startupBudget}) =>
      _pull(budget: budget, writeAll: true);

  /// Merge a household this TV just joined while the app is running. Live
  /// keys apply at once; playlists and settings wait for the next launch, like
  /// any mid-session pull, so running services are never written underneath.
  Future<SyncRun?> joinHousehold({Duration budget = startupBudget}) =>
      _pull(budget: budget, writeAll: false);

  Future<SyncRun?> _pull({
    required Duration budget,
    required bool writeAll,
  }) async {
    final deadline = DateTime.now().add(budget);
    final keys = await _loadKeys();
    if (keys == null) return null;
    _restoreCursor();
    final client = SyncClient(base: _storage.getSyncServer());
    try {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) return null;
      final run = await _round(
        client,
        keys,
        writeAll: writeAll,
        deadline: deadline,
      ).timeout(remaining);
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

  /// Start the fingerprint tick. Only while linked; an idle tick asks the store
  /// for changes with `If-None-Match` and a local change schedules a push.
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

  /// Manual "Check now": pull the latest household snapshot and push any local
  /// change, even when this TV's content already matches its cursor. Unlike
  /// [flush], this always asks the store, so a TV with no local edit still
  /// picks up a playlist or setting changed on another TV.
  Future<void> checkNow() async {
    if (!isLinked) return;
    if (_pushing) {
      _checkQueued = true;
      return;
    }
    _trailing?.cancel();
    _trailing = null;
    await _pullIdle();
  }

  /// After a backup restore or device transfer replaces this TV's preferences,
  /// publish that snapshot as the newest household state. Without this, a
  /// restore that matches the old agreed values is reverted by the next pull,
  /// and one that differs is merged as if it were an old local edit.
  Future<void> pushLocalReplace() async {
    if (!isLinked) return;
    _replacePending = true;
    await flush();
  }

  /// Stop syncing on this TV: free this device's slot when possible, forget
  /// the secret and cursor, and drop the in-memory cursor. The other TVs keep
  /// their household snapshot.
  Future<void> stopSyncing() async {
    final keys = await _loadKeys();
    final server = _storage.getSyncServer();
    final device = _storage.getSyncDevice() ?? '';
    // Clear this TV first so no tick can push while the slot is forgotten.
    stop();
    clearCursor();
    await _storage.setSyncSecret(null);
    await _storage.setSyncCursor('');
    if (keys != null && server.isNotEmpty && device.isNotEmpty) {
      final client = SyncClient(base: server);
      try {
        await client.forgetDevice(keys: keys, deviceId: device);
      } catch (_) {
        // Best effort: the store frees silent devices after 30 days.
      } finally {
        client.close();
      }
    }
  }

  @visibleForTesting
  Future<void> tick() => _onTick();

  Future<void> _onTick() async {
    if (_pushing) return;
    await _applyPendingPlaylistsIfAllowed();
    if (_replacePending ||
        !sameSnapshotContent(_buildOurs().values, _base.values)) {
      _schedulePush();
      return;
    }
    await _pullIdle();
  }

  /// An idle running TV checks the store conditionally. A `304` costs no body
  /// and no local work; a newer remote snapshot is merged and its live keys
  /// apply at once. Deferred keys still wait for the next launch.
  Future<void> _pullIdle() async {
    if (_pushing || !isLinked) return;
    _pushing = true;
    try {
      final keys = await _loadKeys();
      if (keys == null) return;
      final client = SyncClient(base: _storage.getSyncServer());
      try {
        final run =
            await _round(client, keys, writeAll: false, allowCreate: false);
        if (run.changed) _lastPush = DateTime.now();
        lastFailure = null;
      } on SyncException catch (e) {
        lastFailure = e.failure;
      } on Exception {
        lastFailure = SyncFailure.server;
      } finally {
        client.close();
      }
    } finally {
      _pushing = false;
      if (_checkQueued) {
        _checkQueued = false;
        unawaited(_pullIdle());
      } else if (_pushQueued) {
        _pushQueued = false;
        unawaited(_doPush());
      }
    }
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
        if (_replacePending) {
          await _replaceRound();
          if (_replacePending) return;
          continue;
        }
        // A playlist list agreed earlier but held while something played is
        // written and loaded here once nothing is playing.
        await _applyPendingPlaylistsIfAllowed();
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

  /// Publish the preferences as they are now, replacing the household snapshot
  /// instead of merging into it. Used only after a deliberate local replace
  /// (backup restore or device transfer), so the restored copy cannot be
  /// mistaken for an old edit or reverted by the next pull.
  Future<void> _replaceRound() async {
    final keys = await _loadKeys();
    if (keys == null) {
      _replacePending = false;
      return;
    }
    final prefs = _storage.rawPreferences();
    final now = DateTime.now().millisecondsSinceEpoch;
    final values = <String, Object?>{};
    final stamps = <String, int>{};
    for (final entry in prefs.entries) {
      if (!isSyncedPreference(entry.key)) continue;
      values[entry.key] = normalizeSyncedValue(entry.key, entry.value);
      stamps[entry.key] = now;
    }
    final client = SyncClient(base: _storage.getSyncServer());
    try {
      final run = await client.sync(
        keys: keys,
        deviceId: await _deviceId(),
        local: SyncSnapshot(values: values, stamps: stamps),
        base: const SyncSnapshot(values: <String, Object?>{}),
        version: _version > 0 ? _version : null,
        deviceName: await _deviceName(),
        replace: true,
      );
      _base = SyncSnapshot(values: run.merged.values, stamps: run.merged.stamps);
      _version = run.version;
      final after = _storage.rawPreferences();
      final applied = <String, String>{};
      for (final entry in after.entries) {
        if (!isSyncedPreference(entry.key)) continue;
        final fingerprint = _fingerprintOf(entry.value);
        if (fingerprint != null) applied[entry.key] = fingerprint;
      }
      _applied = applied;
      await _persistCursor();
      _replacePending = false;
      lastFailure = null;
    } on SyncException catch (e) {
      lastFailure = e.failure;
    } on Exception {
      lastFailure = SyncFailure.server;
    } finally {
      client.close();
    }
  }

  /// One pull-merge-push round against [client]. `writeAll` is startup only:
  /// mid-session, deferred keys are merged and persisted but not written, so
  /// they reach the preferences at the next launch instead of under a running
  /// service.
  Future<SyncRun> _round(SyncClient client, SyncKeys keys,
      {required bool writeAll,
      bool allowCreate = true,
      DateTime? deadline}) async {
    void checkDeadline() {
      if (deadline != null && !DateTime.now().isBefore(deadline)) {
        throw TimeoutException('sync round expired');
      }
    }

    checkDeadline();
    final ours = _buildOurs();
    final device = await _deviceId();
    checkDeadline();
    final run = await client.sync(
      keys: keys,
      deviceId: device,
      local: ours,
      base: _base,
      version: _version > 0 ? _version : null,
      deviceName: await _deviceName(),
      allowCreate: allowCreate,
    );
    checkDeadline();

    final before = _storage.rawPreferences();
    final toWrite = <String, Object?>{};
    final applyPlaylistsNow = !writeAll && _playlistsApplyNow();
    bool writableNow(String key) =>
        writeAll ||
        syncAppliesLive(key) ||
        (applyPlaylistsNow &&
            transferBaseKey(key) == AppConstants.keyPlaylists);
    for (final entry in run.merged.values.entries) {
      if (writableNow(entry.key)) {
        var value = entry.value;
        if (transferBaseKey(entry.key) == AppConstants.keyPlaylists) {
          value = restoreLocalPlaylistRuntime(value, before[entry.key]);
        }
        // A `304` merges our own values back; writing identical values would
        // make an idle minute touch preferences for nothing.
        if (_fingerprintOf(before[entry.key]) != _fingerprintOf(value)) {
          toWrite[entry.key] = value;
        }
      }
    }
    final toRemove = <String>[
      for (final key in before.keys)
        if (isSyncedPreference(key) &&
            !run.merged.values.containsKey(key) &&
            writableNow(key))
          key,
    ];
    final playlistsTouched = applyPlaylistsNow &&
        (toWrite.keys.any(
                (key) => transferBaseKey(key) == AppConstants.keyPlaylists) ||
            toRemove.any(
                (key) => transferBaseKey(key) == AppConstants.keyPlaylists));
    var touchedLive = false;
    if (toWrite.isNotEmpty || toRemove.isNotEmpty) {
      final written = await _storage.replaceRawPreferences(
        toWrite,
        remove: toRemove,
        isCancelled: deadline == null
            ? null
            : () => !DateTime.now().isBefore(deadline),
      );
      if (!written) throw TimeoutException('sync round expired');
      if (!writeAll) {
        touchedLive = toWrite.keys.any((key) =>
                _fingerprintOf(before[key]) != _fingerprintOf(toWrite[key])) ||
            toRemove.isNotEmpty;
      }
    } else {
      checkDeadline();
    }

    // `_applied` tracks what the preferences hold after this round, not what
    // was agreed: a deferred key merged from another TV keeps its old
    // preference hash until a launch writes it, while a local edit already in
    // the preferences gets its new hash at once so it is not mistaken for a
    // fresh edit on the next round.
    final after = _storage.rawPreferences();
    final applied = <String, String>{};
    for (final entry in after.entries) {
      if (!isSyncedPreference(entry.key)) continue;
      final fingerprint = _fingerprintOf(entry.value);
      if (fingerprint != null) applied[entry.key] = fingerprint;
    }
    final previousBase = _base;
    final previousVersion = _version;
    final previousApplied = _applied;
    final shouldPersist = run.changed ||
        run.uploaded ||
        previousVersion != run.version ||
        !sameSnapshotContent(previousBase.values, run.merged.values) ||
        !sameSnapshotContent(previousBase.stamps, run.merged.stamps) ||
        !sameSnapshotContent(previousApplied, applied);
    _base = SyncSnapshot(values: run.merged.values, stamps: run.merged.stamps);
    _version = run.version;
    _applied = applied;
    if (shouldPersist) await _persistCursor();

    if (playlistsTouched) await _reloadPlaylists?.call();
    if (touchedLive) await _applyLive();
    return run;
  }

  /// Write the agreed playlist list that was held while something played, now
  /// that nothing is playing, and reload the playlist manager from storage.
  /// Works offline: the list already lives in the cursor.
  Future<bool> _applyPendingPlaylistsIfAllowed() async {
    if (_replacePending || !_playlistsApplyNow()) return false;
    const key = AppConstants.keyPlaylists;
    final current = _storage.rawPreferences()[key];
    final hasMerged = _base.values.containsKey(key);
    if (!hasMerged && current == null) return false;
    final value = hasMerged
        ? restoreLocalPlaylistRuntime(_base.values[key], current)
        : null;
    if (_fingerprintOf(current) == _fingerprintOf(value)) return false;
    await _storage.replaceRawPreferences(
      value == null ? const <String, Object?>{} : {key: value},
      remove: value == null ? const <String>[key] : const <String>[],
    );
    // Only this key moved: another local edit must still look like one on the
    // next round so it is pushed instead of being overwritten by `_base`.
    final applied = Map<String, String>.from(_applied);
    final fingerprint =
        _fingerprintOf(_storage.rawPreferences()[AppConstants.keyPlaylists]);
    if (fingerprint == null) {
      applied.remove(AppConstants.keyPlaylists);
    } else {
      applied[AppConstants.keyPlaylists] = fingerprint;
    }
    _applied = applied;
    await _persistCursor();
    await _reloadPlaylists?.call();
    return true;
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
      values[key] = normalizeSyncedValue(key, current);
      // A key this device has never agreed on is age unknown too: a restored
      // or stale preference must not outrank the household just because this
      // TV has it now.
      stamps[key] = firstSync || !_base.values.containsKey(key) ? 0 : now;
    }
    return SyncSnapshot(values: values, stamps: stamps);
  }

  /// Drop this TV's in-memory cursor after the stored one was cleared or
  /// replaced, so the next round starts from what the preferences hold now.
  void clearCursor() {
    _base = const SyncSnapshot(values: <String, Object?>{});
    _version = 0;
    _applied = const {};
    _replacePending = false;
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
        values: {
          for (final entry in values.entries)
            entry.key: normalizeSyncedValue(entry.key, entry.value),
        },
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
