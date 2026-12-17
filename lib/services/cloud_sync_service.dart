import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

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
/// curation rather than configuration, plus the theme and the sports picks.
/// Services read these through hooks that re-read storage (`applyActiveViewer`,
/// `applyChannelNames`, the palette setters, `SportsService.preferencesRevision`),
/// so a value written underneath them cannot be saved back over.
///
/// Sports picks and followed teams apply even while a stream plays: they never
/// touch playback, and the Sports views and scores panel re-read them from
/// storage. Playlists and settings apply at once when nothing is playing and
/// the playlist manager is idle, so a TV that joins, checks now or resumes
/// matches the household without a restart. While a stream runs they wait for
/// the next tick, resume, flush or launch that finds the TV idle.
bool syncAppliesLive(String key) {
  final base = transferBaseKey(key);
  if (base == AppConstants.keyPaletteId ||
      base == AppConstants.keySurfaceStyle) {
    return true;
  }
  final section = transferSectionOf(key);
  return section == TransferSection.lists ||
      section == TransferSection.sports;
}

/// Keys that are merged and held while a stream runs, then written as soon as
/// the TV is idle: playlists and settings.
bool syncAppliesWhenIdle(String key) => !syncAppliesLive(key);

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

  /// At most one push per ten seconds, with the trailing change always flushed.
  /// Short enough that an edit reaches the store within one tick plus one push.
  static const Duration pushDebounce = Duration(seconds: 10);

  /// Change detection is a local fingerprint, not a hook in every writer: fold
  /// the synced keys' names and value identities and compare. Nothing is
  /// encoded and nothing is sent unless it moved.
  static const Duration tickEvery = Duration(seconds: 20);

  /// A failed startup pull is retried this soon after the services attach,
  /// instead of waiting a full tick for the first check.
  static const Duration startupRetry = Duration(seconds: 5);

  PlaylistManager? _lists;
  AppPreferences? _prefs;
  bool Function()? _canApplyIdle;
  Future<void> Function()? _reloadPlaylists;
  Future<void> Function()? _reloadSettings;
  Future<void> Function()? _reloadSports;

  Timer? _tick;
  Timer? _startupRetry;
  Timer? _trailing;
  bool _pushing = false;
  bool _pushQueued = false;
  bool _checkQueued = false;
  bool _replacePending = false;
  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  SyncSnapshot _base = const SyncSnapshot(values: <String, Object?>{});
  int _version = 0;
  Map<String, String> _applied = const {};

  /// Synced preference keys that held a value at the start of the last round,
  /// or at startup when no round has completed yet. A key that appears after
  /// that snapshot is a fresh local edit, not a stale value from before this
  /// TV joined the household.
  Set<String>? _prefsAtLastRound;

  /// Set when the startup pull failed or timed out. [start] arms a quick retry
  /// for it so a TV that opened before the network was ready catches up fast.
  bool _startupFailed = false;

  /// The last named stopping state, for the Sync screen. Null while the last
  /// round converged.
  SyncFailure? lastFailure;

  bool get isLinked =>
      _storage.getSyncSecret() != null && _storage.getSyncServer().isNotEmpty;

  /// Live-apply needs the services that re-read storage. Called from bootstrap
  /// once they exist; before that, rounds write straight to preferences.
  ///
  /// [canApplyIdle] says whether playlists, settings and sports picks may be
  /// written and loaded now (nothing playing, no playlist operation in flight).
  /// [reloadPlaylists] rebuilds the playlist sessions from storage once a
  /// synced list has been written.
  /// [reloadSettings] re-reads settings after one is written; when omitted,
  /// an attached [preferences] reloads itself.
  /// [reloadSports] refreshes open Sports views after a sports pick is written.
  void attachLive({
    PlaylistManager? playlistManager,
    AppPreferences? preferences,
    bool Function()? canApplyIdle,
    Future<void> Function()? reloadPlaylists,
    Future<void> Function()? reloadSettings,
    Future<void> Function()? reloadSports,
  }) {
    _lists = playlistManager;
    _prefs = preferences;
    _canApplyIdle = canApplyIdle;
    _reloadPlaylists = reloadPlaylists;
    _reloadSettings = reloadSettings;
    _reloadSports = reloadSports;
  }

  bool _idleApplyNow() => _canApplyIdle?.call() ?? false;

  /// Pull once at startup, before the services load, and write everything —
  /// live and deferred alike, since nothing has read the old values yet. A
  /// slow or failed store leaves local data intact and never blocks the splash
  /// past [budget].
  Future<SyncRun?> syncBeforeLoad({Duration budget = startupBudget}) =>
      _pull(budget: budget, writeAll: true);

  /// Merge a household this TV just joined while the app is running. Live
  /// keys apply at once; playlists, settings and sports picks apply as soon as
  /// the TV is idle, like any mid-session pull, so a playing stream is never
  /// disturbed.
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
    // Capture the fresh-edit baseline before the first request, so an edit
    // made after a failed startup round still counts as new on the next try.
    _prefsAtLastRound ??= {
      for (final key in _storage.rawPreferences().keys)
        if (isSyncedPreference(key)) key,
    };
    final client = SyncClient(base: _storage.getSyncServer());
    try {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        if (writeAll) _startupFailed = true;
        return null;
      }
      final run = await _round(
        client,
        keys,
        writeAll: writeAll,
        deadline: deadline,
      ).timeout(remaining);
      if (writeAll) _startupFailed = false;
      lastFailure = null;
      return run;
    } on TimeoutException {
      // A slow store never blocks the splash; the quick retry or tick follows.
      if (writeAll) _startupFailed = true;
      return null;
    } on SyncException catch (e) {
      if (writeAll) _startupFailed = true;
      lastFailure = e.failure;
      return null;
    } on Exception catch (e) {
      // Startup must survive the sync, not the other way round.
      debugPrint('Cloud sync: startup round failed: ${e.runtimeType}');
      if (writeAll) _startupFailed = true;
      lastFailure = SyncFailure.server;
      return null;
    } finally {
      client.close();
    }
  }

  /// Start the fingerprint tick. Only while linked; an idle tick asks the store
  /// for changes with `If-None-Match` and a local change schedules a push.
  /// [retryDelay] is when a failed startup pull is retried while the app is
  /// running; tests pass a short delay.
  void start({Duration retryDelay = startupRetry}) {
    if (!isLinked || _tick != null) return;
    _tick = Timer.periodic(tickEvery, (_) => unawaited(_onTick()));
    if (_startupFailed) _scheduleStartupRetry(retryDelay);
  }

  void stop() {
    _tick?.cancel();
    _tick = null;
    _startupRetry?.cancel();
    _startupRetry = null;
    _trailing?.cancel();
    _trailing = null;
  }

  void _scheduleStartupRetry(Duration delay) {
    _startupRetry?.cancel();
    _startupRetry = Timer(delay, () {
      _startupRetry = null;
      unawaited(_retryStartup(delay));
    });
  }

  Future<void> _retryStartup(Duration delay) async {
    if (!isLinked || _tick == null) return;
    await _onTick();
    if (_startupFailed && isLinked && _tick != null) {
      _scheduleStartupRetry(delay);
    }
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
    await _applyPendingIfAllowed();
    await _pullIdle();
  }

  /// The app returned to the foreground: write any agreed live keys and ask
  /// the store now, so a TV that sat in the background catches up without
  /// waiting for the next tick.
  Future<void> onResume() async {
    if (!isLinked) return;
    await _applyPendingIfAllowed();
    await checkNow();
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
    await _applyPendingIfAllowed();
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
        _startupFailed = false;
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
        // Playlists, settings and sports picks agreed earlier but held while
        // something played are written and loaded here once nothing is.
        await _applyPendingIfAllowed();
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
          _startupFailed = false;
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
      _prefsAtLastRound = {
        for (final key in after.keys)
          if (isSyncedPreference(key)) key,
      };
      await _persistCursor();
      _replacePending = false;
      _startupFailed = false;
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
  /// mid-session, live keys (lists, theme, sports picks and teams) are written
  /// at once; playlists and settings only when the TV is idle, so they stay in
  /// the cursor until a later tick, resume, flush or launch writes them.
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
    // Preferences as this round found them. A local edit that lands while the
    // network call is in flight must not be swallowed by the round's bookkeeping
    // nor overwritten by the merged value this round computed without it.
    final prefsAtStart = _storage.rawPreferences();
    _prefsAtLastRound ??= {
      for (final key in prefsAtStart.keys)
        if (isSyncedPreference(key)) key,
    };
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
    bool untouchedDuringRound(String key) =>
        _fingerprintOf(before[key]) == _fingerprintOf(prefsAtStart[key]);
    final toWrite = <String, Object?>{};
    final applyIdleNow = !writeAll && _idleApplyNow();
    bool writableNow(String key) =>
        writeAll || syncAppliesLive(key) || applyIdleNow;
    for (final entry in run.merged.values.entries) {
      if (writableNow(entry.key) && untouchedDuringRound(entry.key)) {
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
            writableNow(key) &&
            untouchedDuringRound(key))
          key,
    ];
    final changedKeys = <String>[
      for (final key in toWrite.keys)
        if (_fingerprintOf(before[key]) != _fingerprintOf(toWrite[key])) key,
      ...toRemove,
    ];
    if (toWrite.isNotEmpty || toRemove.isNotEmpty) {
      final written = await _storage.replaceRawPreferences(
        toWrite,
        remove: toRemove,
        isCancelled: deadline == null
            ? null
            : () => !DateTime.now().isBefore(deadline),
      );
      if (!written) throw TimeoutException('sync round expired');
    } else {
      checkDeadline();
    }

    // `_applied` tracks what the preferences hold after this round, not what
    // was agreed: a deferred key merged from another TV keeps its old
    // preference hash until a launch writes it, while a local edit already in
    // the preferences gets its new hash at once so it is not mistaken for a
    // fresh edit on the next round. A preference edited during the round keeps
    // its previous hash, so the next round still sees it as a local edit.
    final after = _storage.rawPreferences();
    final applied = <String, String>{};
    for (final entry in after.entries) {
      if (!isSyncedPreference(entry.key)) continue;
      final fingerprint = _fingerprintOf(entry.value);
      if (fingerprint == null) continue;
      final writtenByRound =
          toWrite.containsKey(entry.key) || toRemove.contains(entry.key);
      if (writtenByRound || untouchedDuringRound(entry.key)) {
        applied[entry.key] = fingerprint;
      } else if (_applied[entry.key] case final previous?) {
        applied[entry.key] = previous;
      }
    }
    _prefsAtLastRound = {
      for (final key in prefsAtStart.keys)
        if (isSyncedPreference(key)) key,
    };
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

    if (!writeAll) await _reloadTouched(changedKeys);
    return run;
  }

  /// Reload the services that own [keys] after a live write. Lists refresh the
  /// guide hooks; settings reload preferences and their side effects; sports
  /// picks notify open Sports views; playlists reload their sessions.
  Future<void> _reloadTouched(Iterable<String> keys) async {
    final changed = keys.toSet();
    if (changed.isEmpty) return;
    if (changed.any(
        (key) => transferBaseKey(key) == AppConstants.keyPlaylists)) {
      await _reloadPlaylists?.call();
    }
    if (changed.any(
        (key) => transferSectionOf(key) == TransferSection.settings)) {
      if (_reloadSettings != null) {
        await _reloadSettings!();
      } else {
        await _prefs?.reloadFromStorage();
      }
    }
    if (changed
        .any((key) => transferSectionOf(key) == TransferSection.sports)) {
      await _reloadSports?.call();
    }
    if (changed.any((key) =>
        transferSectionOf(key) == TransferSection.lists ||
        transferBaseKey(key) == AppConstants.keyPaletteId ||
        transferBaseKey(key) == AppConstants.keySurfaceStyle)) {
      await _applyLive();
    }
  }

  /// Write the agreed values that were held because the TV was busy: live keys
  /// (sports picks and teams) apply at any time, while playlists and settings
  /// wait until nothing plays and the playlist manager is idle. Reloads the
  /// services that own them. Works offline: the agreed values already live in
  /// the cursor.
  Future<bool> _applyPendingIfAllowed() async {
    if (_replacePending) return false;
    final idle = _idleApplyNow();
    final raw = _storage.rawPreferences();
    final keys = <String>{
      for (final key in _base.values.keys)
        if (isSyncedPreference(key)) key,
      for (final key in raw.keys)
        if (isSyncedPreference(key)) key,
    };
    final toWrite = <String, Object?>{};
    final toRemove = <String>[];
    final changed = <String>[];
    for (final key in keys) {
      if (!syncAppliesLive(key) && !idle) continue;
      final current = raw[key];
      // A local edit made while the key was held must still look like one on
      // the next round, so it is not overwritten by the agreed value.
      if (_fingerprintOf(current) != _applied[key]) continue;
      final hasMerged = _base.values.containsKey(key);
      var value = hasMerged ? _base.values[key] : null;
      if (hasMerged && transferBaseKey(key) == AppConstants.keyPlaylists) {
        value = restoreLocalPlaylistRuntime(value, current);
      }
      if (_fingerprintOf(current) == _fingerprintOf(value)) continue;
      changed.add(key);
      if (value == null) {
        toRemove.add(key);
      } else {
        toWrite[key] = value;
      }
    }
    if (changed.isEmpty) return false;
    await _storage.replaceRawPreferences(toWrite, remove: toRemove);
    // Only these keys moved: another local edit must still look like one on
    // the next round so it is pushed instead of being overwritten by `_base`.
    final after = _storage.rawPreferences();
    final applied = Map<String, String>.from(_applied);
    for (final key in changed) {
      final fingerprint = _fingerprintOf(after[key]);
      if (fingerprint == null) {
        applied.remove(key);
      } else {
        applied[key] = fingerprint;
      }
    }
    _applied = applied;
    await _persistCursor();
    await _reloadTouched(changed);
    return true;
  }

  /// Our side of the merge: the agreed value everywhere the viewer has not
  /// touched, the preference with a fresh stamp everywhere they have — except
  /// for keys already present at the startup snapshot or the last completed
  /// round that have never been agreed on: those keep stamp 0 ("age unknown"),
  /// so a TV joining with factory defaults adopts the household's values
  /// instead of outranking them. A key that appears after that snapshot is a
  /// fresh edit made on this TV, even across a failed startup round, and
  /// carries the current stamp.
  SyncSnapshot _buildOurs() {
    final now = DateTime.now().millisecondsSinceEpoch;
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
      // TV has it now. But a key that appeared after the baseline snapshot is
      // a fresh edit made on this TV, so it carries the current stamp even if
      // the first round never completed.
      final freshEdit = _prefsAtLastRound != null &&
          !_prefsAtLastRound!.contains(key);
      stamps[key] = !_base.values.containsKey(key) && !freshEdit ? 0 : now;
    }
    return SyncSnapshot(values: values, stamps: stamps);
  }

  /// Drop this TV's in-memory cursor after the stored one was cleared or
  /// replaced, so the next round starts from what the preferences hold now.
  void clearCursor() {
    _base = const SyncSnapshot(values: <String, Object?>{});
    _version = 0;
    _applied = const {};
    _prefsAtLastRound = null;
    _replacePending = false;
  }

  /// Re-read what the stored overrides changed and rebuild the guide with the
  /// new lists, without touching the catalogue underneath a playing stream.
  Future<void> _applyLive() async {
    final manager = _lists;
    manager?.applyActiveViewer();
    manager?.applyChannelNames();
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
