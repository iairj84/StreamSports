import 'guide_programme_cache.dart';
import '../utils/epg_timeline.dart';
import '../utils/guide_enrichment.dart';
import '../utils/thai_epg.dart';
import 'dart:async';
import '../models/custom_guide_source.dart';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/epg_program.dart';
import '../utils/constants.dart';
import '../utils/fetch_error_text.dart';
import 'epg_database.dart';
import 'xmltv_parser.dart';
import 'sports_match_inputs.dart';
import 'storage_service.dart';
import 'playlist_http_client.dart';
import '../l10n/l10n.dart';

/// One playlist's EPG URL plus the channel ids it's allowed to populate
/// programmes for — see [EpgService.refresh]'s doc comment.
class EpgSource {
  const EpgSource(
      {required this.url,
      required this.knownChannelIds,
      this.knownChannelNames = const {},
      this.headers = const {}});
  final String url;
  final Set<String> knownChannelIds;

  /// Canonical name keys of the channels this source's playlist owns. A second
  /// guide normally publishes ids that differ from the playlist's own tvg-ids,
  /// so a feed channel whose display name matches one of these is kept too —
  /// its rows are what name-based pairing attaches to those channels.
  final Set<String> knownChannelNames;
  final Map<String, String> headers;
}

/// Portal rows are fetched only during a requested or scheduled guide refresh.
typedef PortalGuideSource = ({String id, Future<List<EpgRow>> Function() load});

/// Normalize all guide identifiers before map lookup: feed ids, provider ids, manual
/// overrides and M3U tvg-id values may differ only in case.
String normalizeEpgId(String id) => id.trim().toLowerCase();

EpgProgram _toProgram(EpgRow r) => EpgProgram(
      channelId: r.channelId,
      title: r.title,
      description: r.description,
      isLive: r.isLive,
      start: DateTime.fromMillisecondsSinceEpoch(r.startMs),
      stop: DateTime.fromMillisecondsSinceEpoch(r.stopMs),
    );

Map<String, List<EpgProgram>> _toPrograms(Map<String, List<EpgRow>> rows) =>
    rows.map((id, list) => MapEntry(id, _untangle(list)));

/// One channel's rows as a clean timeline. Some providers' XMLTV lists two
/// programmes for the same time slot (RDS showed two
/// titles drawn on top of each other in the Timeline guide). By start
/// time, the earlier programme keeps its slot; a later one that starts
/// inside it is trimmed to begin when it ends, or dropped if it ends
/// inside it too.
/// What the UI and sports matching actually consume from a now/next slice:
/// each channel's current and next programme identity. Periodic cache
/// reloads compare this instead of blindly notifying, so a tick that
/// changes nothing cannot restart sports matching or rebuild the guide.
int _soonEvidence(Map<String, List<EpgProgram>> soon, DateTime now) {
  final parts = <Object?>[soon.length];
  for (final entry in soon.entries) {
    final current = programmeAt(entry.value, now);
    final next = nextProgrammeAfter(entry.value, now);
    parts.add(entry.key);
    parts.add(current == null
        ? null
        : (current.title, current.start.millisecondsSinceEpoch,
            current.stop.millisecondsSinceEpoch));
    parts.add(next == null
        ? null
        : (next.title, next.start.millisecondsSinceEpoch,
            next.stop.millisecondsSinceEpoch));
  }
  return Object.hashAll(parts);
}

List<EpgProgram> _untangle(List<EpgRow> rows) {
  final sorted = [...rows]..sort((a, b) => a.startMs.compareTo(b.startMs));
  final out = <EpgProgram>[];
  var lastStop = -1;
  for (final r in sorted) {
    if (r.stopMs <= lastStop) continue;
    final p = _toProgram(r);
    out.add(r.startMs < lastStop
        ? EpgProgram(
            channelId: p.channelId,
            title: p.title,
            description: p.description,
            isLive: p.isLive,
            start: DateTime.fromMillisecondsSinceEpoch(lastStop),
            stop: p.stop,
          )
        : p);
    lastStop = r.stopMs;
  }
  return out;
}

/// Fetches and parses XMLTV EPG data into [EpgDatabase], and serves it.
///
/// Programmes live on disk in [EpgDatabase] and are only ever *queried* —
/// the old design decoded one big JSON cache of every programme into memory
/// on each cold start (measured on a Formuler: 24.8 s for 167k programmes,
/// after the splash) and rewrote the whole file after every refresh (20 s,
/// and the step that ran Fire Sticks out of memory).
///
/// The getters stay synchronous so no caller had to change:
/// - [getCurrentProgram]/[getNextProgram] read [_soon] — every channel's
///   current and next programme, preloaded at startup in one query.
/// - [getPrograms] (the Timeline guide) returns a cached full window for a
///   channel, or queues a batched load for the channels being built and
///   returns the [_soon] slice meanwhile; [guideRowsLoaded] ticks when the
///   rows arrive.
/// - [hasPrograms] reads [_withData].
class EpgService extends ChangeNotifier implements SportsMatchGuide {
  EpgService(this._storage, {EpgDatabase? database})
      : _db = database ?? EpgDatabase();

  // Full timeline rows can load without changing matching evidence.
  int _currentGuideRevision = 0;
  int get currentGuideRevision => _currentGuideRevision;

  int _changeRevision = 0;
  @override
  int get changeRevision => _changeRevision;
  @override
  void notifyListeners() {
    if (_disposed) return;
    _changeRevision++;
    final version = (_changeRevision, _currentGuideRevision);
    final pending = _pendingGuideChannels;
    _recordGuideDelta(version, _pendingGuideFull ? null : pending);
    _pendingGuideFull = false;
    _pendingGuideChannels = null;
    super.notifyListeners();
  }

  // Recent evidence changes by guide version, so the Sports board can recheck
  // only cards whose channels changed. A null set means full invalidation:
  // initial load, clear, or a notify that did not come from a tracked edit.
  final Map<(int, int), Set<String>?> _guideDeltas = {};
  Set<String>? _pendingGuideChannels;
  bool _pendingGuideFull = false;

  void _queueGuideChannels(Iterable<String> channels) {
    if (_pendingGuideFull) return;
    for (final id in channels) {
      final key = normalizeEpgId(id);
      if (key.isNotEmpty) (_pendingGuideChannels ??= <String>{}).add(key);
    }
  }

  void _recordGuideDelta((int, int) version, Set<String>? channels) {
    _guideDeltas[version] =
        channels == null ? null : Set<String>.unmodifiable(channels);
    while (_guideDeltas.length > 32) {
      _guideDeltas.remove(_guideDeltas.keys.first);
    }
  }

  /// Guide channels whose evidence changed since [from]. Returns an empty set
  /// when nothing changed, null when the change cannot be narrowed (unknown
  /// version, initial load, clear, or an external notify).
  Set<String>? guideChannelsChangedSince(Object? from) {
    final to = (_changeRevision, _currentGuideRevision);
    if (from == to) return const <String>{};
    if (from is! (int, int)) return null;
    if (from.$1 > to.$1 || (from.$1 == to.$1 && from.$2 > to.$2)) {
      return null;
    }
    if (!_guideDeltas.containsKey(from)) return null;
    final changed = <String>{};
    for (final entry in _guideDeltas.entries) {
      final key = entry.key;
      if (key.$1 < from.$1 || (key.$1 == from.$1 && key.$2 <= from.$2)) {
        continue;
      }
      if (key.$1 > to.$1 || (key.$1 == to.$1 && key.$2 > to.$2)) continue;
      final channels = entry.value;
      if (channels == null) return null;
      changed.addAll(channels);
    }
    return changed;
  }

  // Starting a download or clearing its error changes status, not guide
  // evidence. Do not discard in-flight sports matches before any data arrives.
  void _notifyStatus() {
    if (!_disposed) super.notifyListeners();
  }

  final StorageService _storage;
  final EpgDatabase _db;

  /// Background sports title-dictionary build; see
  /// [EpgDatabase.warmSportsSearch]. Joins the service init so any caller
  /// can use it without racing the database open.
  Future<void> warmSportsSearch(
      {bool Function()? cancelled, bool pruneStale = false}) async {
    await init();
    await _db.warmSportsSearch(cancelled: cancelled, pruneStale: pruneStale);
  }
  bool _disposed = false;

  /// How far ahead the sports slice reads — comfortably past "next" for any
  /// channel. The all-channel [_soon] preload now keeps only current and next.
  static const _soonAhead = Duration(hours: 4);
  static const _soonReloadEvery = Duration(minutes: 15);

  static const _minFirstRefreshDelay = Duration(seconds: 30);

  Map<String, List<EpgProgram>> _soon = {};
  final _full = GuideProgrammeCache();
  Set<String> _withData = {};
  // True when [_soon] and [_withData] reflect a completed load; clearing also
  // makes the empty map authoritative. Before the first preload finishes (or
  // after it fails), a missing id still gets an on-demand read.
  bool _preloadComplete = false;

  final Set<String> _pendingLoads = {};
  final Set<String> _inFlightLoads = {};
  bool _loadScheduled = false;
  bool _loadingRows = false;
  bool _databaseReady = false;

  /// Bumped whenever the database changes under the caches, so a load that
  /// was in flight across a refresh doesn't put old rows back into [_full].
  int _cacheEpoch = 0;

  Timer? _soonTimer;
  Future<void>? _initFuture;

  /// Ticks when [getPrograms] rows finish loading — see [_loadPending].
  final ValueNotifier<int> guideRowsLoaded = ValueNotifier(0);
  Set<String>? lastLoadedGuideChannelIds;

  /// Every `<channel id>` -> its first `<display-name>` this session has
  /// seen, across every source refreshed so far — *not* scoped to any one
  /// playlist's [EpgSource.knownChannelIds] the way stored programmes are
  /// (see [refresh]'s doc comment): the whole point is letting "Assign
  /// EPG channel" browse the *feed's* full channel directory to search
  /// for a match, independent of which ids a given playlist happens to
  /// already own. Small either way (a few thousand short strings, not
  /// full program data) so keeping every source's entries around at
  /// once costs nothing worth guarding. Rebuilt fresh each app launch
  /// (not stored in [EpgDatabase]) — "Update EPG Now" is right there in
  /// the same settings screen that would use this.
  final Map<String, String> _channelCatalog = {};
  Map<String, String> get channelCatalog => Map.unmodifiable(_channelCatalog);

  /// Current programmes for candidate guide ids, unfiltered by playlist membership, help
  /// distinguish similarly named entries in the manual matching picker.
  final Map<String, EpgProgram> _nowPlayingCatalog = {};
  EpgProgram? currentProgramInCatalog(String id) =>
      _nowPlayingCatalog[normalizeEpgId(id)];

  @override
  DateTime? lastUpdated;
  bool isLoading = false;
  String? error;

  Timer? _refreshTimer;

  /// Brings a guide that failed back before the next full interval. The
  /// interval can be twelve hours, and one provider hiccup must not cost the
  /// viewer half a day of listings while every other guide is current.
  Timer? _retryTimer;

  /// Guides whose last download failed, with when it failed. A success clears
  /// the entry; the timer reschedules itself only while something is failed.
  final Map<String, DateTime> _failedSources = {};
  Map<String, DateTime> get failedSources => Map.unmodifiable(_failedSources);

  /// How long a failed guide waits before its own next attempt.
  static const failedSourceRetryDelay = Duration(minutes: 45);

  /// The status a refresh opens with; [guideRefreshLabel] names the generic
  /// line rather than repeating this one on the guide itself.
  static const _refreshStatusStart = 'Updating playlist guides…';

  /// Evaluated fresh on every auto-refresh tick (not a frozen snapshot
  /// taken once at `startAutoRefresh` time) — playlists can be
  /// added/removed/enabled/disabled while the timer is running, and the
  /// next tick should reflect whichever playlists are enabled *then*, not
  /// whatever was true when the timer was first started.
  List<EpgSource> Function()? _sourcesProvider;

  /// Opens the database and preloads each channel's current and next
  /// programme. Idempotent: `main.dart` starts it during the splash and awaits
  /// the same future after the splash. SQLite reads and large conversions run
  /// off the UI isolate.
  Future<void> init() => _initFuture ??= _init();

  /// Join an initial cache load already started by app startup. This never
  /// opens a database or starts a download on behalf of a metadata reader.
  Future<void> get initialCacheReady => _initFuture ?? Future<void>.value();

  Future<void>? _openFuture;

  /// Opens the store without joining the all-channel now/next preload.
  /// Used by [sportsGuideSlice]'s fallback when no preload has run (or it
  /// failed).
  Future<void> _openDatabase() => _openFuture ??= _openDatabaseOnce();

  Future<void> _openDatabaseOnce() async {
    try {
      await _db.open();
      _databaseReady = true;
      _schedulePending();
    } catch (e) {
      _openFuture = null;
      rethrow;
    }
  }

  /// Current+next programmes for [channelIds].
  ///
  /// When the startup/periodic now+next preload has run, this is served from
  /// that in-memory map: it already holds every channel's current and next
  /// programme, so a second all-channel scan for the Sports Hub was pure
  /// duplicate work (measured ~10 s on a 16k-channel guide, long enough to hit
  /// the hub's slice timeout). If a preload is in flight, join it. Only when
  /// no preload has been started (or it failed) does this read the store
  /// directly for the requested channels.
  Future<Map<String, List<EpgProgram>>> sportsGuideSlice(
      Iterable<String> channelIds) async {
    try {
      await _openDatabase();
      final ids = <String>{
        for (final id in channelIds)
          if (id.trim().isNotEmpty) normalizeEpgId(id)
      }.toList(growable: false);
      if (ids.isEmpty) return const {};
      final init = _initFuture;
      if (!_preloadComplete && init != null) await init;
      if (_preloadComplete) {
        final result = <String, List<EpgProgram>>{};
        for (final id in ids) {
          final rows = _soon[id];
          if (rows != null) result[id] = rows;
        }
        return result;
      }
      final now = DateTime.now();
      final result = <String, List<EpgProgram>>{};
      const chunk = 400;
      final slice = Stopwatch()..start();
      for (var i = 0; i < ids.length; i += chunk) {
        final rows = await _db.programmesForWindow(
            ids.sublist(i, (i + chunk).clamp(0, ids.length)),
            now.millisecondsSinceEpoch,
            now.add(_soonAhead).millisecondsSinceEpoch);
        result.addAll(_toPrograms(rows));
        if (slice.elapsedMilliseconds >= 2) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      return result;
    } catch (e) {
      debugPrint('EpgService.sportsGuideSlice: ${e.runtimeType}');
      return const {};
    }
  }

  Future<void> _init() async {
    lastUpdated = _storage.getEpgLastUpdated();
    // Leftover from the pre-database JSON cache — tens of MB on a big feed.
    unawaited(_storage
        .deleteCacheFile(AppConstants.cacheFileEpgPrograms)
        .catchError((_) {}));
    try {
      await _openDatabase();
      await _reloadCaches(initial: true);
    } catch (e) {
      debugPrint('EpgService.init: ${e.runtimeType}');
    }
    if (_disposed) return;
    _soonTimer = Timer.periodic(_soonReloadEvery, (_) async {
      // Most ticks change nothing the UI or matching consumes — a blind
      // notify here used to restart sports matching every 15 minutes.
      if (await _reloadCaches()) notifyListeners();
    });
    notifyListeners();
  }

  /// Reloads [_soon]/[_withData] from one current+next query. Later reloads
  /// invalidate [_full]; startup retains visible rows already read from the
  /// same database. Returns whether any now/next evidence actually changed —
  /// callers only notify (and so restart matching) when it did.
  Future<bool> _reloadCaches({bool initial = false}) async {
    final epoch = _cacheEpoch;
    final now = DateTime.now();
    final soon = await _db.programmesNowNext(now.millisecondsSinceEpoch);
    final withData = soon.keys.toSet();
    final converted = soon.length < 128
        ? _toPrograms(soon)
        : await compute(_toPrograms, soon);
    if (_disposed || (initial && epoch != _cacheEpoch)) return false;
    _preloadComplete = true;
    if (!initial &&
        setEquals(_withData, withData) &&
        _soonEvidence(_soon, now) == _soonEvidence(converted, now)) {
      // Same channels, same current/next programmes: leave the caches —
      // and every listener's matching work — alone.
      return false;
    }
    if (initial) {
      _pendingGuideFull = true;
      _pendingGuideChannels = null;
    } else {
      final changed = _changedSoonChannels(_soon, converted, now);
      if (changed.isNotEmpty) _queueGuideChannels(changed);
    }
    _soon = converted;
    _withData = withData;
    // Early visible rows came from this same database. Retain them and their
    // in-flight reads; ordinary refreshes still invalidate the full window.
    if (!initial) {
      _full.clear();
      _cacheEpoch++;
    }
    return true;
  }

  /// Normalized channel ids whose current or next programme evidence differs
  /// between two now/next snapshots.
  Set<String> _changedSoonChannels(Map<String, List<EpgProgram>> before,
      Map<String, List<EpgProgram>> after, DateTime now) {
    Object? evidence(EpgProgram? p) => p == null
        ? null
        : (p.title, p.start.millisecondsSinceEpoch, p.stop.millisecondsSinceEpoch);
    final changed = <String>{};
    for (final id in {...before.keys, ...after.keys}) {
      final a = before[id] ?? const <EpgProgram>[];
      final b = after[id] ?? const <EpgProgram>[];
      if (evidence(programmeAt(a, now)) != evidence(programmeAt(b, now)) ||
          evidence(nextProgrammeAfter(a, now)) !=
              evidence(nextProgrammeAfter(b, now))) {
        changed.add(normalizeEpgId(id));
      }
    }
    return changed;
  }

  /// (Re)starts auto-refresh every [minutes], refreshing every source
  /// [sourcesProvider] returns (one per enabled playlist with a non-empty
  /// EPG URL — see [EpgSource]). The first tick is due when the stored data
  /// reaches [minutes] old — immediately if it already is, or if the
  /// database is empty (first launch after upgrading from the JSON cache) —
  /// so a box that was off for a day refreshes at launch instead of waiting
  /// a full interval. Call again whenever the interval changes.
  ///
  /// Never sooner than [_minFirstRefreshDelay]: a refresh parses on the UI
  /// isolate for ~30 s on a Formuler, and the first seconds after the
  /// splash are when weak boxes used to crash under load (see main.dart's
  /// splash comments). The stored guide is already on screen meanwhile.
  void startAutoRefresh(
      int minutes, List<EpgSource> Function() sourcesProvider) {
    _refreshTimer?.cancel();
    _sourcesProvider = sourcesProvider;
    final interval = Duration(minutes: minutes);
    final age = lastUpdated == null
        ? interval
        : DateTime.now().difference(lastUpdated!);
    var firstDelay = _withData.isEmpty ? Duration.zero : interval - age;
    if (firstDelay < _minFirstRefreshDelay) {
      firstDelay = _minFirstRefreshDelay;
    }
    _refreshTimer = Timer(firstDelay, () {
      refreshAll();
      _refreshTimer = Timer.periodic(interval, (_) => refreshAll());
    });
  }

  void stopAutoRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  /// What the guide's own status pill says while a refresh runs, or null when
  /// nothing is running. The "Filling guide gaps · 2/3" phase is more useful
  /// than a generic line, so it wins whenever it is the current status.
  String? get guideRefreshLabel {
    if (!isLoading) return null;
    final status = refreshStatus;
    if (status == null || status == _refreshStatusStart) {
      return 'Updating TV guide…';
    }
    return status;
  }

  /// Only playlist guides are recorded. A supplement or a portal guide that
  /// fails keeps its own schedule, so putting it in this queue would leave the
  /// retry timer with a URL [retryFailedSources] can never fetch — and, worse,
  /// a retry that matched nothing used to clear the queue and leave the timer
  /// to revisit a healthy guide.
  void _recordSourceOutcome(String url, {required bool ok}) {
    if (ok) {
      _failedSources.remove(url);
    } else {
      _failedSources[url] = DateTime.now();
    }
  }

  /// Retries only the playlist guides that failed while their neighbours
  /// updated, so a working guide is never downloaded twice to rescue a broken
  /// one. Supplementary and portal guides keep their own schedules.
  Future<void> retryFailedSources() async {
    if (_disposed) return;
    final configured = _sourcesProvider?.call() ?? const <EpgSource>[];
    final retry = [
      for (final source in configured)
        if (_failedSources.containsKey(source.url)) source,
    ];
    if (retry.isEmpty) {
      // Nothing that failed is configured any more: drop the stale entries so
      // the timer does not keep waking for guides this device no longer has.
      _failedSources.clear();
      return;
    }
    if (isLoading) {
      // A refresh of its own is already running; try again after it.
      _scheduleFailedRetry();
      return;
    }
    await _serialRefresh(retry, supplements: false);
  }

  void _scheduleFailedRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_disposed || _failedSources.isEmpty || _sourcesProvider == null) return;
    _retryTimer = Timer(failedSourceRetryDelay, () {
      retryFailedSources();
    });
  }

  /// Last completed attempt for each playlist guide URL: how many programmes
  /// it stored (null when it failed) and when it finished. TV guide settings
  /// lists them so a configured guide that is not appearing is still visible.
  final Map<String, ({int? stored, DateTime finishedAt})> _sourceStatuses = {};
  Map<String, ({int? stored, DateTime finishedAt})> get sourceStatuses =>
      Map.unmodifiable(_sourceStatuses);

  /// Runs after every playlist guide refresh (never for a single portal
  /// refresh). Returns how many channels were newly paired by name; a
  /// non-zero result reloads the guide caches so their listings show up.
  Future<int> Function()? onGuidesRefreshed;

  Future<List<EpgSource>> Function()? supplementarySources;
  List<PortalGuideSource> Function()? portalSources;
  Future<void> Function()? onSupplementaryGuidesUpdated;
  Future<void>? _activeRefresh;
  Timer? _searchWarmupTimer;
  String? refreshStatus;

  Future<void> _serialRefresh(List<EpgSource> sources,
      {String? portalId, bool supplements = true}) async {
    while (_activeRefresh != null) {
      await _activeRefresh;
    }
    if (_disposed) return;
    // Reserve the slot before notifying listeners inside the update. A
    // reentrant single-source request must queue behind this one as well.
    final completion = Completer<void>();
    _activeRefresh = completion.future;
    try {
      await _runRefresh(sources, portalId: portalId, supplements: supplements);
    } finally {
      _activeRefresh = null;
      completion.complete();
    }
  }

  /// Refreshes every source [_sourcesProvider] currently returns, one at a
  /// time — each source only ever replaces its own rows (see
  /// [EpgDatabase.deleteStaleFromSource]), and running them sequentially
  /// keeps `isLoading`/`error` meaningful for whichever one is in flight.
  /// Skipped while another refresh is already running.
  Future<void> refreshAll() async {
    if (isLoading) return;
    final sources = _sourcesProvider?.call() ?? const [];
    if (sources.isEmpty &&
        supplementarySources == null &&
        portalSources == null) {
      return;
    }
    await _serialRefresh(sources);
  }

  /// Refreshes one EPG source — the entry point for every *single*-playlist
  /// caller (adding a playlist).
  Future<void> refresh(String url,
      {required Set<String> knownChannelIds,
      Set<String> knownChannelNames = const {},
      Map<String, String> headers = const {}}) async {
    await _serialRefresh([
      EpgSource(
          url: url,
          knownChannelIds: knownChannelIds,
          knownChannelNames: knownChannelNames,
          headers: headers)
    ]);
  }

  Future<void> refreshPortal(String id) => _serialRefresh([], portalId: id);

  Future<void> _runRefresh(List<EpgSource> sources,
      {String? portalId, bool supplements = true}) async {
    isLoading = true;
    refreshStatus = _refreshStatusStart;
    var evidenceChanged = false;
    final changedGuideChannels = <String>{};
    _notifyStatus();
    var anySucceeded = false;
    try {
      await init();
      final failures = <String>[];
      for (final source in sources) {
        final count = await _refreshOne(source.url,
            knownChannelIds: source.knownChannelIds,
            knownChannelNames: source.knownChannelNames,
            headers: source.headers,
            changedChannels: changedGuideChannels);
        if (count != null) anySucceeded = true;
        _recordSourceOutcome(source.url, ok: count != null);
        if (error != null) failures.add(error!);
      }
      for (final source
          in portalSources?.call() ?? const <PortalGuideSource>[]) {
        if (portalId != null && source.id != portalId) continue;
        try {
          final rows = await source.load();
          if (_disposed) return;
          // Empty/unsupported portal responses never erase a usable guide.
          if (rows.isEmpty) continue;
          final gen = DateTime.now().microsecondsSinceEpoch;
          final sourceId = 'stalker:${source.id}';
          for (var start = 0; start < rows.length; start += 512) {
            changedGuideChannels.addAll(await _db.insertBatchTrackingChanges(
                rows.sublist(start, (start + 512).clamp(0, rows.length)),
                sourceId,
                gen));
            if (_disposed) return;
            await Future<void>.delayed(Duration.zero);
          }
          changedGuideChannels.addAll(
              await _db.deleteStaleFromSourceTrackingChanges(sourceId, gen));
          anySucceeded = true;
        } catch (_) {
          failures.add(
              'A portal guide could not be updated. Existing listings have been kept.');
        }
      }
      // Only evidence changes restart matching — a refresh whose data is
      // identical still reports status/errors, but must not churn the hub.
      evidenceChanged = await _reloadCaches();
      // A retry re-downloads the guides that failed and nothing else: the
      // supplements are their own schedule, and fetching them again to rescue
      // one primary guide would cost the provider a second copy of every one.
      final extras = portalId == null && supplements
          ? await supplementarySources?.call() ?? const <EpgSource>[]
          : const <EpgSource>[];
      for (var i = 0; i < extras.length; i++) {
        final source = extras[i];
        refreshStatus = 'Filling guide gaps · ${i + 1}/${extras.length}';
        // Status text only: a source starting must not look like changed
        // guide evidence, or every Sports match is rechecked per source.
        _notifyStatus();
        final count = await _refreshOne(source.url,
            knownChannelIds: source.knownChannelIds,
            knownChannelNames: source.knownChannelNames,
            headers: source.headers,
            changedChannels: changedGuideChannels);
        if (count != null) anySucceeded = true;
        if (error != null) failures.add(error!);
      }
      if (extras.isNotEmpty) evidenceChanged |= await _reloadCaches();
      if (portalId == null && onGuidesRefreshed != null) {
        final paired = await onGuidesRefreshed!();
        if (paired > 0) evidenceChanged |= await _reloadCaches();
      }
      if (portalId == null) await onSupplementaryGuidesUpdated?.call();
      error = failures.isEmpty ? null : failures.first;
      if (anySucceeded) {
        await _db.deleteEndedBefore(DateTime.now()
            .subtract(AppConstants.epgPastRetention)
            .millisecondsSinceEpoch);
        if (portalId == null) {
          lastUpdated = DateTime.now();
          await _storage.setEpgLastUpdated(lastUpdated!);
        }
      }
    } catch (_) {
      error =
          'The guide update could not finish. Existing listings have been kept.';
    } finally {
      refreshStatus = null;
      isLoading = false;
      if (portalId == null) _scheduleFailedRetry();
      // New titles arrive un-encoded and stay on the exact path until the
      // dictionary absorbs them; schedule that pass once the post-refresh
      // reload and UI rebuild have settled. Also prune stale titles then, not
      // on every cold launch.
      if (anySucceeded) warmSportsSearchSoon(pruneStale: true);
      if (changedGuideChannels.isNotEmpty) {
        _queueGuideChannels(changedGuideChannels);
        if (!evidenceChanged) {
          // Later-only row changes leave now/next caches alone, so drop the
          // full-row cache directly; mounted timeline rows reload it.
          _full.clear();
          _cacheEpoch++;
        }
        evidenceChanged = true;
      }
      if (evidenceChanged) {
        notifyListeners();
      } else {
        // Status and errors still reach the UI; matching keeps its work.
        _notifyStatus();
      }
    }
  }

  /// Sports title-dictionary build after [delay]. Overlapping calls
  /// reschedule rather than pile up, and overlapping builds coalesce
  /// inside the index. Used after the first painted frame (delay zero) and
  /// after guide refreshes (once the reload and UI rebuild have settled).
  bool _warmPruneStale = false;
  void warmSportsSearchSoon(
      {Duration delay = const Duration(seconds: 30), bool pruneStale = false}) {
    _warmPruneStale |= pruneStale;
    _searchWarmupTimer?.cancel();
    _searchWarmupTimer = Timer(delay, () async {
      if (_disposed) return;
      final prune = _warmPruneStale;
      _warmPruneStale = false;
      try {
        await warmSportsSearch(pruneStale: prune);
      } catch (_) {
        // Optional acceleration; searches stay exact without it.
      }
    });
  }

  /// Wipes every stored programme ("Clear Cache" in EPG settings).
  Future<void> clearAll() async {
    await _db.clearAll();
    await _storage.clearGuideEnrichmentRefreshes();
    _sourceStatuses.clear();
    _failedSources.clear();
    _retryTimer?.cancel();
    _retryTimer = null;
    lastUpdated = null;
    _soon = {};
    _withData = {};
    _full.clear();
    _preloadComplete = true;
    _pendingLoads.clear();
    _cacheEpoch++;
    _pendingGuideFull = true;
    _pendingGuideChannels = null;
    notifyListeners();
  }

  /// Downloads and parses one EPG source, writing its programmes into
  /// [EpgDatabase] in small batches *while* parsing — the full feed is
  /// never held in memory. Returns how many programmes were stored, or null
  /// on failure. A failed/aborted refresh leaves that source's previous
  /// rows alone (stale-removal only runs after a complete parse), so a
  /// network error never empties the guide.
  ///
  /// [knownChannelIds] scopes the stored programmes — a shared
  /// multi-provider EPG source can cover vastly more channels than one
  /// playlist actually has. Empty [knownChannelIds] disables filtering
  /// entirely rather than risking an empty guide if this ever races ahead
  /// of the playlist's own channels finishing their load.
  Future<int?> _refreshOne(String url,
      {required Set<String> knownChannelIds,
      Set<String> knownChannelNames = const {},
      Map<String, String> headers = const {},
      Set<String>? changedChannels}) async {
    if (url.isEmpty) return null;
    final customNamespace = customGuideNamespace(url);
    final supplemental =
        guideEnrichmentNamespace(url).isNotEmpty || url == thaiEpgSourceUrl;
    error = null;
    final refreshed =
        supplemental ? _storage.getGuideEnrichmentRefresh(url) : null;
    if (supplemental &&
        refreshed != null &&
        DateTime.now().difference(refreshed) < const Duration(hours: 12) &&
        knownChannelIds.isNotEmpty &&
        (knownChannelIds.every(hasPrograms) ||
            _storage
                .getGuideEnrichmentRequestedIds(url)
                .containsAll(knownChannelIds))) {
      return 0;
    }
    error = null;
    _notifyStatus();

    final client = playlistHttpClient(headers['User-Agent']);
    try {
      final request = http.Request('GET', Uri.parse(url).replace(fragment: ''));
      request.headers.addAll(headers);
      final streamedResponse =
          await client.send(request).timeout(const Duration(seconds: 30));
      if (streamedResponse.statusCode != 200) {
        throw Exception(tr('Failed to load EPG (HTTP {code})',
            {'code': streamedResponse.statusCode}));
      }

      // Normalized the same way the parser normalizes the feed's own ids
      // (see [normalizeEpgId]) — these are Channel.epgId values (rawId or
      // a manual override), compared against the feed's <channel>/
      // <programme channel="..."> ids below, and a caller's casing
      // convention won't generally match the feed's own.
      final effectiveFilter = knownChannelIds.isEmpty
          ? null
          : knownChannelIds.map(normalizeEpgId).toSet();
      // Unique per refresh across app restarts — see
      // [EpgDatabase.deleteStaleFromSource].
      final gen = DateTime.now().millisecondsSinceEpoch;
      final result = await parseXmltvInBackground(
        streamedResponse.stream,
        noTitle: tr('No Title'),
        knownChannelIds: effectiveFilter,
        knownChannelNames: knownChannelNames,
        namespace: url == thaiEpgSourceUrl
            ? thaiEpgPrefix
            : customNamespace.isNotEmpty
                ? customNamespace
                : guideEnrichmentNamespace(url),
        onRows: (rows) async {
          changedChannels?.addAll(
              await _db.insertBatchTrackingChanges(rows, url, gen));
        },
      );
      // First-seen wins on a duplicate id across sources — an arbitrary
      // but harmless tie-break; these are just display labels for a
      // picker, not something correctness depends on.
      for (final entry in result.channelNames.entries) {
        _channelCatalog.putIfAbsent(entry.key, () => entry.value);
      }
      // Overwrite (not putIfAbsent) — unlike a channel's name, "what's on
      // right now" for a given id goes stale, so a fresh refresh's answer
      // should replace whatever an earlier one found.
      _nowPlayingCatalog.addAll(result.nowPlaying);

      // Only this URL's own rows from earlier refreshes that it didn't
      // re-send (channel dropped, programme rescheduled) — never another
      // source's, which used to wrongly wipe a manual override pointing at
      // a different playlist's feed.
      changedChannels?.addAll(
          await _db.deleteStaleFromSourceTrackingChanges(url, gen));
      if (supplemental) {
        await _storage.setGuideEnrichmentRequestedIds(url, knownChannelIds);
        await _storage.setGuideEnrichmentRefresh(url);
      }
      _sourceStatuses[url] =
          (stored: result.stored, finishedAt: DateTime.now());
      return result.stored;
    } catch (e) {
      _sourceStatuses[url] = (stored: null, finishedAt: DateTime.now());
      // Never the raw text: an Xtream guide URL carries the login in its query.
      error = safeFetchError(e, url: url);
      debugPrint('EpgService error: ${e.runtimeType}');
      return null;
    } finally {
      client.close();
    }
  }

  List<EpgProgram>? _cached(String id) => _full[id] ?? _soon[id];

  /// A read-only walk over the already loaded guide. No database loads or
  /// provider requests; used by replay discovery once per refresh, not build.
  Iterable<EpgProgram> cachedCurrentProgrammes(DateTime now) sync* {
    // Replay scanning yields between batches. Snapshot the small full-row
    // cache so background guide loads cannot mutate its iterator mid-scan.
    final soon = _soon;
    final full = _full.snapshot();
    for (final entry in soon.entries) {
      final current = programmeAt(full[entry.key] ?? entry.value, now);
      if (current != null) yield current;
    }
    for (final entry in full.entries) {
      if (soon.containsKey(entry.key)) continue;
      final current = programmeAt(entry.value, now);
      if (current != null) yield current;
    }
  }

  /// Next starts in the loaded guide, including channels currently in a gap.
  /// No SQL: consumers use these boundaries to expire their current listings.
  Iterable<EpgProgram> cachedUpcomingProgrammes(DateTime now) sync* {
    final soon = _soon;
    final full = _full.snapshot();
    for (final entry in soon.entries) {
      final next = nextProgrammeAfter(full[entry.key] ?? entry.value, now);
      if (next != null) yield next;
    }
    for (final entry in full.entries) {
      if (soon.containsKey(entry.key)) continue;
      final next = nextProgrammeAfter(entry.value, now);
      if (next != null) yield next;
    }
  }

  @override
  EpgProgram? getCurrentProgram(String channelId) {
    final list = _cached(normalizeEpgId(channelId));
    if (list == null) return null;
    return programmeAt(list, DateTime.now());
  }

  @override
  EpgProgram? getNextProgram(String channelId) {
    final list = _cached(normalizeEpgId(channelId));
    if (list == null) return null;
    return nextProgrammeAfter(list, DateTime.now());
  }

  /// Programmes overlapping [from] and [to] whose title contains any
  /// of [terms] — see [EpgDatabase.programmesStartingWithTitle]. Channel ids
  /// come back normalized (see [normalizeEpgId]).
  @override
  Future<List<EpgProgram>> findProgrammesByTitle(
      DateTime from, DateTime to, List<String> terms,
      {List<String>? channelIds}) async {
    try {
      final rows = await _db.programmesStartingWithTitle(
          from.millisecondsSinceEpoch, to.millisecondsSinceEpoch, terms,
          channelIds: channelIds);
      final programmes = <EpgProgram>[];
      final slice = Stopwatch()..start();
      for (final row in rows) {
        programmes.add(_toProgram(row));
        if (slice.elapsedMilliseconds >= 2) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      return programmes;
    } catch (e) {
      debugPrint('EpgService: title search failed: ${e.runtimeType}');
      rethrow; // A failed lookup is not evidence that a channel disappeared.
    }
  }

  /// Whether [channelId] has any programme that hasn't ended — without
  /// loading its rows.
  bool hasPrograms(String channelId) =>
      _withData.contains(normalizeEpgId(channelId));

  @override
  Future<List<EpgProgram>> findSportsProgrammesForChannels(
      List<String> ids, DateTime from, DateTime to) async {
    if (ids.isEmpty) return const [];
    final rows = await _db.programmesForSportsChannels(
        ids, from.millisecondsSinceEpoch, to.millisecondsSinceEpoch);
    return rows.map(_toProgram).toList();
  }

  /// Every stored programme for [channelId], ordered by start. Served from
  /// memory when loaded; otherwise queues a batched database load (every
  /// channel requested in the same frame shares one query) and returns the
  /// preloaded next-few-hours slice meanwhile — [guideRowsLoaded] ticks when
  /// the full rows arrive. Safe to call from `build`: the load and its
  /// notification always happen after the current frame.
  /// Fast browsing can read existing data without queuing disk work for rows
  /// the viewer will pass before a database load completes.
  List<EpgProgram> peekPrograms(String channelId) {
    final id = normalizeEpgId(channelId);
    return _full[id] ?? _soon[id] ?? const [];
  }

  List<EpgProgram> getPrograms(String channelId) {
    final id = normalizeEpgId(channelId);
    final full = _full[id];
    if (full != null) return full;
    // Once the preload knows the whole guide, absence needs no disk read.
    // Earlier, only requested rows get an indexed lookup; empty results use the
    // same bounded row cache.
    if (_preloadComplete && !_withData.contains(id)) {
      return _soon[id] ?? const [];
    }
    if (!_inFlightLoads.contains(id)) {
      _pendingLoads.add(id);
      _schedulePending();
    }
    return _soon[id] ?? const [];
  }

  void _schedulePending() {
    if (!_disposed &&
        _databaseReady &&
        !_loadScheduled &&
        _pendingLoads.isNotEmpty) {
      _loadScheduled = true;
      Timer.run(_loadPending);
    }
  }

  Future<void> _loadPending() async {
    _loadScheduled = false;
    if (_disposed || _loadingRows || _pendingLoads.isEmpty) return;
    _loadingRows = true;
    final ids = _pendingLoads.take(32).toList(growable: false);
    _pendingLoads.removeAll(ids);
    _inFlightLoads.addAll(ids);
    final epoch = _cacheEpoch;
    try {
      final rows = await _db.programmesFor(
          ids,
          DateTime.now()
              .subtract(AppConstants.epgPastRetention)
              .millisecondsSinceEpoch);
      if (_disposed) return;
      final count = rows.values.fold<int>(0, (sum, list) => sum + list.length);
      final programmes =
          count < 512 ? _toPrograms(rows) : await compute(_toPrograms, rows);
      if (_disposed) return;
      if (epoch != _cacheEpoch) {
        // The refresh notified while these IDs were still in flight. Let
        // mounted rows request the replacement data after they are released.
        _inFlightLoads.removeAll(ids);
        lastLoadedGuideChannelIds = ids.toSet();
        guideRowsLoaded.value++;
        return;
      }
      final now = DateTime.now();
      Object? evidence(EpgProgram? p) => p == null
          ? null
          : (p.title, p.description, p.start, p.stop, p.isLive);
      final changed = <String>{};
      for (final id in ids) {
        final before = _cached(id) ?? const <EpgProgram>[];
        final after = programmes[id] ?? const <EpgProgram>[];
        if (evidence(programmeAt(before, now)) !=
                evidence(programmeAt(after, now)) ||
            evidence(nextProgrammeAfter(before, now)) !=
                evidence(nextProgrammeAfter(after, now))) {
          changed.add(normalizeEpgId(id));
        }
        _full[id] = after;
      }
      if (changed.isNotEmpty) {
        _currentGuideRevision++;
        _recordGuideDelta((_changeRevision, _currentGuideRevision), changed);
      }
      // Mounted rows inspect these IDs; unrelated channels keep their elements.
      lastLoadedGuideChannelIds = ids.toSet();
      guideRowsLoaded.value++;
    } catch (e) {
      debugPrint('EpgService: guide load failed: ${e.runtimeType}');
    } finally {
      _inFlightLoads.removeAll(ids);
      _loadingRows = false;
      _schedulePending();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingLoads.clear();
    _refreshTimer?.cancel();
    _retryTimer?.cancel();
    _soonTimer?.cancel();
    _searchWarmupTimer?.cancel();
    guideRowsLoaded.dispose();
    super.dispose();
  }
}
