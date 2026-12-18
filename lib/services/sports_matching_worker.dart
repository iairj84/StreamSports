part of 'sports_channel_matcher.dart';

/// A reusable worker owns the expensive index and scoring caches. A bounded
/// guide-only worker can publish exact programmes while that index builds. The UI
/// keeps original channel objects; only metadata crosses the isolate boundary.
/// Guide queries remain on the platform side, never stream/provider requests.
class _BackgroundSportsMatcher extends SportsChannelMatcher
    with WidgetsBindingObserver {
  _BackgroundSportsMatcher(this._source,
      {super.clock,
      String? cachePath,
      bool guideOnly = false,
      bool allowDiscoveryWorker = true})
      : _diskCachePath = cachePath,
        _guideOnly = guideOnly,
        _allowDiscoveryWorker = allowDiscoveryWorker,
        _cachePathChecked = guideOnly || cachePath != null,
        super(_source) {
    WidgetsBinding.instance.addObserver(this);
  }
  final EpgService _source;
  final bool _guideOnly;
  _BackgroundSportsMatcher? _discoveryWorker;
  bool _allowDiscoveryWorker;
  Object? _discoveryCatalogueKey;
  DateTime? _discoveryCatalogueAt;
  List<Channel>? _discoveryChannels;
  // First-open overlap: prepare starts discovery without awaiting it, and the
  // first match batches share that flight instead of rescanning. Completed
  // results are version-keyed so later batches skip the scan entirely.
  Future<List<SportsGame>?>? _discoveryInFlight;
  final _lightGuideListeners = <void Function(SportsGuideDiscovery)>[];
  Object? _discoveryCompletedKey;
  List<SportsGame>? _discoveryCompletedGames;
  Object? _discoveryCompletedEvidence;
  DateTime? _discoveryCompletedUntil;

  Isolate? _worker;
  ReceivePort? _messages, _faults;
  SendPort? _send;
  Completer<SendPort>? _ready;
  final _pending = <int, Completer<Object?>>{};
  final _progress = <int, void Function(Map<String, List<ChannelMatch>>)>{};
  final _statuses = <int, void Function(SportsWorkProgress)>{};
  final _discoveries = <int, void Function(List<SportsGame>)>{};
  final _guideProgress = <int, void Function(SportsGuideDiscovery)>{};
  final _alternativeChunks = <int, List<ChannelMatch>>{};
  final _jobs = SportsWorkQueue();
  Timer? _idle;
  int _nextRequest = 0;
  bool _closed = false, _workerPrepared = false, _trimAfterJob = false;

  @override
  bool get guideSliceDeferred => _sliceDeferred;
  bool _running = false;
  String? _diskCachePath;
  bool _cachePathChecked;
  Object? _snapshotKey;
  /// Now/next rows for this matcher's own guide ids, read straight from the
  /// store so a large guide elsewhere cannot delay the sports hub.
  Map<String, List<EpgProgram>>? _guideSlice;
  Object? _guideSliceKey;
  DateTime? _sliceTimeoutAt;
  /// The guide revisions the timeout above belongs to, so the cooldown only
  /// suppresses retries for evidence that has not moved since.
  Object? _sliceTimeoutKey;
  /// Set by [_readGuideSlice] when a pass matched without reading the store.
  bool _sliceDeferred = false;
  DateTime? _snapshotUntil;
  List<String> _guideIds = const [];
  int _snapshotGeneration = 0;
  List<Channel> _sky = const [];
  final _guideStatuses = <String, String?>{};

  Future<T> _run<T>(Future<T> Function() job,
      {bool interactive = false, bool barrier = false}) {
    _idle?.cancel();
    return _jobs.run(() async {
      if (_closed) throw StateError('Sports matcher disposed');
      _idle?.cancel();
      _running = true;
      try {
        return await job();
      } finally {
        _running = false;
        if (!_closed) {
          if (_trimAfterJob) {
            // Keep the prepared index for queued work (the guide warm-up and
            // Live Sports follow the first pass). Stopping between them would
            // make the very next job rebuild the index in the middle of a low
            // memory trim. Wait one turn and trim only when the queue stays
            // empty, so a caller queuing its next step right after an await
            // keeps the worker.
            if (!_jobs.hasPending) _scheduleTrim();
          } else {
            // Keep the channel index, guide snapshot and cached matches
            // alive between hub visits: returning from a game must not
            // rebuild them. Low-memory devices keep the short leash;
            // memory pressure still trims the worker immediately through
            // didHaveMemoryPressure.
            _idle = Timer(
                Duration(
                    minutes: SportsChannelMatcher.lowMemoryDevice ? 2 : 20),
                _stop);
          }
        }
      }
    }, interactive: interactive, barrier: barrier);
  }

  void _scheduleTrim() {
    _idle?.cancel();
    _idle = Timer(Duration.zero, () {
      _idle = null;
      if (!_closed && !_running && !_jobs.hasPending) _stop();
    });
  }

  Future<void> _start() async {
    if (_send != null) return;
    _ready = Completer<SendPort>();
    unawaited(_ready!.future
        .then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    _messages = ReceivePort();
    _faults = ReceivePort();
    _faults!
        .listen((error) => _stop(StateError('Sports worker stopped: $error')));
    _messages!.listen((dynamic message) {
      if (message is SendPort) {
        _ready?.complete(message);
      } else if (message is (int, String, Object?)) {
        final (id, kind, value) = message;
        if (kind == 'guide') {
          unawaited(_queryGuide(id, value));
        } else if (kind == 'progress') {
          _progress[id]?.call(_restoreMatches(value));
        } else if (kind == 'alternativesChunk') {
          _alternativeChunks[id]
              ?.addAll((value as List<ChannelMatch>).map(_restore));
        } else if (kind == 'guideProgress') {
          final update = value as SportsGuideDiscovery;
          _guideProgress[id]?.call(SportsGuideDiscovery(
              update.games, _restoreMatches(update.matches),
              complete: update.complete, validUntil: update.validUntil));
        } else if (kind == 'guideEvents') {
          _discoveries[id]?.call(value as List<SportsGame>);
        } else if (kind == 'status') {
          _statuses[id]?.call(value as SportsWorkProgress);
        } else if (kind == 'error') {
          _pending.remove(id)?.completeError(StateError(value.toString()));
        } else {
          _pending.remove(id)?.complete(_alternativeChunks.remove(id) ?? value);
        }
      }
    });
    try {
      _worker = await Isolate.spawn(_sportsWorkerMain, _messages!.sendPort,
          onError: _faults!.sendPort,
          onExit: _faults!.sendPort,
          debugName: _guideOnly ? 'Guide event discovery' : 'Sports matching');
      _send = await _ready!.future.timeout(const Duration(seconds: 15));
    } catch (error) {
      _stop(error);
      rethrow;
    }
  }

  Future<Object?> _request(String kind, Object? value,
      {void Function(Map<String, List<ChannelMatch>>)? progress,
      void Function(SportsWorkProgress)? onStatus,
      void Function(List<SportsGame>)? onGuideEvents,
      void Function(SportsGuideDiscovery)? onGuideProgress}) async {
    final id = ++_nextRequest;
    final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    final done = Completer<Object?>();
    _pending[id] = done;
    if (kind == 'alternatives') _alternativeChunks[id] = [];
    if (progress != null) _progress[id] = progress;
    if (onStatus != null) _statuses[id] = onStatus;
    if (onGuideEvents != null) _discoveries[id] = onGuideEvents;
    if (onGuideProgress != null) _guideProgress[id] = onGuideProgress;
    _send!.send((id, kind, value));
    try {
      return await done.future.timeout(const Duration(minutes: 2),
          onTimeout: () {
        final error = TimeoutException('Sports matching timed out');
        _stop(error, Isolate.immediate);
        throw error;
      });
    } finally {
      if (audit != null && audit.elapsedMilliseconds > 100) {
        debugPrint('IPTV_SPORTS worker=$kind ms=${audit.elapsedMilliseconds}');
      }
      _progress.remove(id);
      _statuses.remove(id);
      _discoveries.remove(id);
      _guideProgress.remove(id);
      _alternativeChunks.remove(id);
    }
  }

  Future<void> _queryGuide(int id, Object? request) async {
    final reply = _send;
    if (reply == null) return;
    try {
      final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
          ? (Stopwatch()..start())
          : null;
      final (kind, from, to, terms, scope) = request
          as (String, DateTime, DateTime, List<String>, List<String>?);
      final rows = kind == 'titles'
          ? await _source.findProgrammesByTitle(from, to, terms,
              channelIds: scope)
          : await _source.findSportsProgrammesForChannels(terms, from, to);
      if (audit != null) {
        debugPrint(
            'IPTV_SPORTS guide=$kind terms=${terms.length} rows=${rows.length} hours=${to.difference(from).inHours} ms=${audit.elapsedMilliseconds}');
      }
      for (var i = 0; i < rows.length && identical(reply, _send); i += 512) {
        reply.send((id, 'guideChunk', rows.skip(i).take(512).toList()));
        await Future<void>.delayed(Duration.zero);
      }
      if (identical(reply, _send)) {
        reply.send((id, 'guideResult', const <EpgProgram>[]));
      }
    } catch (error) {
      if (identical(reply, _send)) {
        reply.send((id, 'guideError', error.toString()));
      }
    }
  }

  void _stop([Object? error, int priority = Isolate.beforeNextEvent]) {
    _idle?.cancel();
    _idle = null;
    // Stopping between events, not mid-event, lets a cache write finish and
    // close its file. Killing immediately leaves that write abandoned with its
    // handle open, and Windows will not delete the resulting temp file. Only an
    // unresponsive job is worth interrupting.
    _worker?.kill(priority: priority);
    _worker = null;
    _messages?.close();
    _faults?.close();
    _messages = _faults = null;
    _send = null;
    _workerPrepared = false;
    _snapshotKey = null;
    _trimAfterJob = false;
    final failure = error ?? StateError('Sports worker released');
    if (_ready != null && !_ready!.isCompleted) _ready!.completeError(failure);
    _ready = null;
    for (final pending in _pending.values) {
      pending.completeError(failure);
    }
    _pending.clear();
    _progress.clear();
    _statuses.clear();
    _discoveries.clear();
    _guideProgress.clear();
    _alternativeChunks.clear();
  }

  @override
  void didHaveMemoryPressure() {
    _allowDiscoveryWorker = false;
    _discoveryCatalogueKey = null;
    _discoveryChannels = null;
    _discoveryWorker?.didHaveMemoryPressure();
    _trimAfterJob = true;
    if (!_running && !_jobs.hasPending) _scheduleTrim();
  }

  @override
  void dispose() {
    super.dispose();
    _closed = true;
    _discoveryWorker?.dispose();
    _discoveryWorker = null;
    WidgetsBinding.instance.removeObserver(this);
    _stop();
  }

  @override
  Iterable<Channel> get skyTennisChannels => _sky;
  @override
  String? guideStatusFor(SportsGame game) =>
      _guideStatuses[SportsChannelPicks.eventKey(game)];

  @override
  Future<void> prepare(List<Channel> channels,
          {void Function(SportsWorkProgress)? onStatus,
          void Function(SportsGuideDiscovery)? onGuideProgress,
          bool discover = false}) =>
      _run(() async {
        var hash = channels.length;
        final slice = Stopwatch()..start();
        for (var i = 0; i < channels.length; i++) {
          final c = channels[i];
          // Content, not object identity: a background warmup must be
          // reusable once the UI passes freshly loaded equivalents.
          hash = Object.hash(hash, c.id, c.epgId, c.name, c.group, c.url);
          if (i % 256 == 0 && slice.elapsedMilliseconds >= 2) {
            await Future<void>.delayed(Duration.zero);
            slice.reset();
          }
        }
        final signature = '$hash|${channels.length}';
        if (signature != _preparedFor) {
          _channels = List.of(channels);
          _byId = {};
          final guideIds = <String>{};
          for (var i = 0; i < channels.length; i++) {
            _byId[channels[i].id] = i;
            guideIds.add(normalizeEpgId(channels[i].epgId));
            if (i % 256 == 0 && slice.elapsedMilliseconds >= 2) {
              await Future<void>.delayed(Duration.zero);
              slice.reset();
            }
          }
          _guideIds = guideIds.toList();
          _preparedFor = signature;
          _workerPrepared = false;
          _snapshotKey = null;
          _guideSlice = null;
          _guideSliceKey = null;
          _guideStatuses.clear();
          _searchCache.clear();
        }
        // Start discovery alongside the index so it overlaps instead of
        // extending first paint, but do not await it: the first match batches
        // share the flight (or its cached result) through _sharedLightGuide.
        // [discover] is the startup warm-up's way of asking for this work when
        // there is no screen to report progress to.
        final discovery = !_guideOnly &&
                (discover || onGuideProgress != null)
            ? _sharedLightGuide(onProgress: onGuideProgress)
            : null;
        await _ensureIndex(onStatus);
        if (discovery != null) {
          unawaited(discovery.then<void>((_) {},
              onError: (Object error, StackTrace stack) {
            // Optional early coverage cannot prevent ordinary matching.
            debugPrint('Sports early guide: ${error.runtimeType}');
          }));
        }
      }, barrier: true);

  Future<void> _ensureIndex(
      [void Function(SportsWorkProgress)? onStatus]) async {
    final progress = SportsProgressReporter(onStatus);
    await _start();
    if (_workerPrepared) return;
    progress.report(SportsWorkStage.channels, total: _channels.length);
    if (!_cachePathChecked) {
      _cachePathChecked = true;
      try {
        final dir = await getApplicationCacheDirectory();
        _diskCachePath = '${dir.path}/sports-matches-v1.json';
      } catch (_) {
        /* Optional cache; matching works without filesystem access. */
      }
    }
    await _request('beginIndex', _diskCachePath);
    // Bounded record batches avoid a single giant send pausing the UI
    // isolate. Only the fields the worker-side index reads cross over; the
    // UI keeps the original channel objects and swaps them back on restore.
    for (var i = 0; i < _channels.length; i += 1024) {
      progress.report(SportsWorkStage.channels,
          completed: i, total: _channels.length);
      await _request('indexChunk', [
        for (final c in _channels.skip(i).take(1024))
          (c.id, c.rawId, c.name, c.group, c.epgId)
      ]);
      await Future<void>.delayed(Duration.zero);
    }
    final ids = (await _request(
            _guideOnly ? 'finishGuideIndex' : 'finishIndex', onStatus != null,
            onStatus: onStatus) as List)
        .cast<String>();
    _sky = [
      for (final id in ids)
        if (channelById(id) case final channel?) channel
    ];
    _workerPrepared = true;
  }

  @override
  Future<void> primeGuide({void Function(SportsWorkProgress)? onStatus}) =>
      _run(() async {
        await _ensureIndex(onStatus);
        await _syncGuide(onStatus);
      });

  Future<void> _syncGuide(
      [void Function(SportsWorkProgress)? onStatus]) async {
    final progress = SportsProgressReporter(onStatus);
    progress.report(SportsWorkStage.guideSnapshot, total: _guideIds.length);
    final now = _clock();
    final key = (
      _source.changeRevision,
      _source.currentGuideRevision,
      _source.lastUpdated,
      _source.isLoading,
      _source.error == null,
    );
    final allowDiskCache = !_source.isLoading &&
        _source.error == null &&
        _source.lastUpdated != null;
    if (key == _snapshotKey &&
        _snapshotUntil != null &&
        now.isBefore(_snapshotUntil!)) {
      // The worker already holds this evidence, so nothing is rebuilt or
      // copied. Only a pass that builds the snapshot can persist it.
      return;
    }
    // Read this matcher's own window rather than joining the all-channel
    // startup preload: that preload grows with every provider's guide, and
    // waiting for it was what made a big secondary provider slow here.
    final sliceRead = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    final guideSlice = await _readGuideSlice();
    // A deferred read builds the snapshot from memory only. That is not
    // evidence that the guide is empty, so it must not be cached or persisted
    // as one: the next pass has to rebuild it from the store.
    final deferred = _sliceDeferred;
    if (sliceRead != null && sliceRead.elapsedMilliseconds > 100) {
      debugPrint('IPTV_SPORTS guide_slice_ms=${sliceRead.elapsedMilliseconds}');
    }
    var until = now.add(const Duration(minutes: 5));
    void boundary(DateTime at) {
      if (at.isAfter(now) && at.isBefore(until)) until = at;
    }

    final current = <String, EpgProgram>{}, next = <String, EpgProgram>{};
    final slice = Stopwatch()..start();
    progress.report(SportsWorkStage.guideSnapshot, total: _guideIds.length);
    var read = 0;
    for (final id in _guideIds) {
      if (++read % 256 == 0) {
        progress.report(SportsWorkStage.guideSnapshot,
            completed: read, total: _guideIds.length);
      }
      final a = _sliceCurrent(guideSlice, id, now);
      final b = _sliceNext(guideSlice, id, now);
      if (a != null) {
        current[id] = _snapshotProgramme(a);
        boundary(a.stop);
      }
      if (b != null) {
        next[id] = _snapshotProgramme(b);
        boundary(b.start);
      }
      if (slice.elapsedMilliseconds >= 2) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
    }
    await _request('beginGuideSnapshot',
        (++_snapshotGeneration, _source.changeRevision, _source.lastUpdated));
    for (final (isCurrent, rows) in [(true, current), (false, next)]) {
      final entries = rows.entries.toList();
      for (var i = 0; i < entries.length; i += 256) {
        await _request('guideSnapshotChunk', (
          isCurrent,
          Map<String, EpgProgram>.fromEntries(entries.skip(i).take(256))
        ));
        await Future<void>.delayed(Duration.zero);
      }
    }
    // Refreshes can start while snapshot chunks yield to the UI. Only persist
    // a snapshot whose source stayed unchanged throughout the copy.
    final completeSnapshot = !deferred &&
        allowDiskCache &&
        key ==
            (
              _source.changeRevision,
              _source.currentGuideRevision,
              _source.lastUpdated,
              _source.isLoading,
              _source.error == null,
            );
    await _request(
        _guideOnly ? 'endGuideDiscoverySnapshot' : 'endGuideSnapshot',
        completeSnapshot);
    if (deferred) {
      _snapshotKey = null;
      _snapshotUntil = null;
    } else {
      _snapshotKey = key;
      _snapshotUntil = until;
    }
  }

  // The scorer already reads at most 640 synopsis characters. Avoid copying
  // longer provider descriptions into its private cache; UI details stay intact.
  EpgProgram _snapshotProgramme(
          EpgProgram p) =>
      (p.description?.length ?? 0) <= 640
          ? p
          : EpgProgram(
              channelId: p.channelId,
              title: p.title,
              start: p.start,
              stop: p.stop,
              isLive: p.isLive,
              description: _guideDescription(p));

  /// One channel's current programme from the slice read above, falling back
  /// to the service's memory when the slice holds no rows for it — a channel
  /// with nothing in the window has nothing to prefer either way.
  EpgProgram? _sliceCurrent(
      Map<String, List<EpgProgram>> slice, String id, DateTime at) {
    final rows = slice[id];
    return rows == null ? _source.getCurrentProgram(id) : programmeAt(rows, at);
  }

  EpgProgram? _sliceNext(
      Map<String, List<EpgProgram>> slice, String id, DateTime at) {
    final rows = slice[id];
    return rows == null
        ? _source.getNextProgram(id)
        : nextProgrammeAfter(rows, at);
  }

  /// How long the hub waits for its own guide slice before matching on
  /// what is already in memory. A heavy EPG refresh holds the database
  /// with programme inserts; without a bound the hub stalls behind it.
  static const _guideSliceTimeout = Duration(seconds: 10);

  /// How long to trust the in-memory guide after a slice timeout before
  /// retrying the store. Retrying every pass turns one busy refresh into a
  /// 10s stall per pass; the cooldown bounds it to one stall per window.
  static const _guideSliceCooldown = Duration(seconds: 30);

  /// The now/next rows for this matcher's guide ids, cached until the guide's
  /// own revisions change. Never waits for the all-channel preload.
  Future<Map<String, List<EpgProgram>>> _readGuideSlice() async {
    // A refresh in progress must not discard a usable slice. Programme
    // inserts hold the database while sports is matching, so rereading here
    // would serialize behind them. Committed guide changes still invalidate
    // this cache through their revisions.
    final key = (
      _source.changeRevision,
      _source.currentGuideRevision,
      _source.lastUpdated,
      _source.error == null,
    );
    final cached = _guideSlice;
    if (cached != null && key == _guideSliceKey) {
      _sliceDeferred = false;
      return cached;
    }
    // A stalled store stays stalled for the whole refresh: weak hardware can
    // spend minutes inserting a guide while every match pass burns the full
    // 10s slice timeout behind it. Back off after a timeout and match on the
    // in-memory guide until the cooldown lapses; the unset key still lets a
    // later pass retry the read once the database is free. The cooldown is
    // keyed on the revisions it was measured under, so new guide evidence
    // reads the store immediately instead of waiting it out.
    final lastTimeout = _sliceTimeoutAt;
    if (lastTimeout != null &&
        key == _sliceTimeoutKey &&
        _clock().difference(lastTimeout) < _guideSliceCooldown) {
      _sliceDeferred = true;
      return const {};
    }
    Map<String, List<EpgProgram>> slice;
    try {
      slice = await _source.sportsGuideSlice(_guideIds).timeout(
            _guideSliceTimeout);
    } on TimeoutException {
      // The store is busy with a refresh. Match on the in-memory guide
      // instead of stalling, and leave the key unset so the next pass
      // retries the read once the database is free.
      debugPrint('Sports guide slice timed out; matching on memory');
      _sliceTimeoutAt = _clock();
      _sliceTimeoutKey = key;
      _sliceDeferred = true;
      return const {};
    }
    _guideSlice = slice;
    _guideSliceKey = key;
    _sliceDeferred = false;
    return slice;
  }

  ChannelMatch _restore(ChannelMatch match) => ChannelMatch(
      channelById(match.channel.id) ?? match.channel, match.reason, match.score,
      detail: match.detail,
      programme: match.programme,
      supportingBroadcasts: match.supportingBroadcasts);
  Map<String, List<ChannelMatch>> _restoreMatches(Object? value) =>
      (value as Map<String, List<ChannelMatch>>)
          .map((key, matches) => MapEntry(key, matches.map(_restore).toList()));

  /// Collapse every concurrent discovery scan onto one flight: prepare,
  /// match batches and the discovery fallback all share the in-flight scan
  /// (or its version-keyed result) instead of each rescanning the guide.
  /// Callers only waiting for the outcome still get the final games; every
  /// caller's progress callback streams the intermediate updates, including
  /// one attached after the warm-up already started the scan.
  Future<List<SportsGame>?> _sharedLightGuide(
      {void Function(SportsGuideDiscovery)? onProgress}) {
    if (onProgress != null && !_lightGuideListeners.contains(onProgress)) {
      _lightGuideListeners.add(onProgress);
    }
    final inFlight = _discoveryInFlight;
    if (inFlight != null) {
      Object currentKey() => (
            _preparedFor,
            _source.changeRevision,
            _source.currentGuideRevision,
            _source.lastUpdated,
          );
      final version = currentKey();
      return inFlight.then((games) => version == currentKey() ? games : null);
    }
    final future = _discoverLightGuide(onProgress: (update) {
      for (final listener in List.of(_lightGuideListeners)) {
        listener(update);
      }
    });
    _discoveryInFlight = future;
    void clear() {
      if (identical(_discoveryInFlight, future)) {
        _discoveryInFlight = null;
        _lightGuideListeners.clear();
      }
    }
    return future.whenComplete(clear);
  }

  Future<List<SportsGame>?> _discoverLightGuide(
      {void Function(SportsGuideDiscovery)? onProgress}) async {
    // Small catalogues finish their normal index quickly; a second isolate
    // would add startup and memory overhead without useful overlap.
    if (_guideOnly || !_allowDiscoveryWorker || _channels.length < 4096) {
      return null;
    }
    final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    if (_closed) throw StateError('Sports matcher disposed');
    Object sourceKey() => (
          _preparedFor,
          _source.changeRevision,
          _source.currentGuideRevision,
          _source.lastUpdated,
        );
    final version = sourceKey();
    if (_discoveryCompletedKey == version) {
      final evidence = version is (String, int, int, DateTime?)
          ? (version.$2, version.$3, version.$4)
          : null;
      onProgress?.call(SportsGuideDiscovery(
          _discoveryCompletedGames ?? const [], const {}, complete: true,
          evidenceVersion: _discoveryCompletedEvidence ?? evidence,
          validUntil: _discoveryCompletedUntil));
      return _discoveryCompletedGames;
    }
    final guideSlice = await _readGuideSlice();
    // Current/next eligibility can only shrink as time advances over the same
    // rows. Keep this bounded superset until rows/catalogue change; snapshots
    // still expire at programme boundaries. A clock correction must rebuild it.
    final at = _clock();
    final key = version;
    if (key != _discoveryCatalogueKey ||
        at.isBefore(_discoveryCatalogueAt ?? at)) {
      final available = <String>{};
      final slice = Stopwatch()..start();
      for (final id in _guideIds) {
        if (_sliceCurrent(guideSlice, id, at) != null ||
            _sliceNext(guideSlice, id, at) != null) {
          available.add(id);
        }
        if (slice.elapsedMilliseconds >= 2) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      final eligible = <Channel>[];
      for (final channel in _channels) {
        if (available.contains(normalizeEpgId(channel.epgId))) {
          eligible.add(channel);
          if (eligible.length > 24000) break;
        }
        if (slice.elapsedMilliseconds >= 2) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      // Bound the extra metadata on small TVs. Larger catalogues use the
      // existing full worker with identical progressive discovery instead.
      if (version != sourceKey()) return null;
      _discoveryChannels = eligible.length <= 24000 ? eligible : null;
      _discoveryCatalogueKey = key;
      _discoveryCatalogueAt = at;
    }
    final channels = _discoveryChannels;
    if (audit != null) {
      debugPrint(
          'IPTV_SPORTS guide_catalogue channels=${channels?.length ?? 0} ms=${audit.elapsedMilliseconds}');
    }
    if (channels == null) return null;
    final worker = _discoveryWorker ??=
        _BackgroundSportsMatcher(_source, clock: _clock, guideOnly: true);
    await worker.prepare(channels);
    if (audit != null) {
      debugPrint('IPTV_SPORTS guide_prepared ms=${audit.elapsedMilliseconds}');
    }
    if (version != sourceKey()) return null;
    Object? completedEvidence;
    DateTime? completedUntil;
    final games = await worker.discoverGuideEvents(onProgress: (update) {
      if (version != sourceKey()) return;
      if (update.complete) {
        completedEvidence = update.evidenceVersion;
        completedUntil = update.validUntil;
      }
      onProgress?.call(update);
    });
    if (version != sourceKey()) return null;
    _discoveryCompletedKey = version;
    _discoveryCompletedGames = games;
    _discoveryCompletedEvidence = completedEvidence;
    _discoveryCompletedUntil = completedUntil;
    return games;
  }

  @override
  Future<List<SportsGame>> discoverGuideEvents(
          {void Function(SportsWorkProgress)? onStatus,
          void Function(SportsGuideDiscovery)? onProgress}) =>
      _run(() async {
        try {
          final early = await _sharedLightGuide(onProgress: onProgress);
          if (early != null) return early;
        } catch (error) {
          if (_closed) rethrow;
          // Optional acceleration must not prevent the established scan.
          debugPrint('Sports early guide: ${error.runtimeType}');
        }
        await _ensureIndex(onStatus);
        await _syncGuide(onStatus);
        final key = _snapshotKey;
        final evidence = key is (int, int, DateTime?, bool, bool)
            ? (key.$1, key.$2, key.$3)
            : null;
        return (await _request('guideEvents', (_clock(), onProgress != null),
            onGuideProgress: onProgress == null
                ? null
                : (update) => onProgress(SportsGuideDiscovery(
                    update.games, update.matches,
                    complete: update.complete,
                    evidenceVersion: evidence,
                    validUntil: update.validUntil)))) as List<SportsGame>;
      });

  @override
  Future<bool> rememberMatchContext(List<SportsGame> games) => _run(() async {
        await _ensureIndex(null);
        return await _request('matchContext', (games, _clock())) as bool;
      });

  @override
  Future<Map<String, List<ChannelMatch>>> matchDay(
          List<SportsGame> games, SportsMatchPicks picks,
          {int limit = 8,
          bool includeGuide = true,
          bool includePossible = false,
          bool interactive = false,
          void Function(Map<String, List<ChannelMatch>>)? onProgress,
          void Function(SportsWorkProgress)? onStatus,
          void Function(List<SportsGame>)? onGuideEvents,
          void Function(SportsGuideDiscovery)? onGuideProgress}) =>
      _run(() async {
        dayPasses++;
        await _ensureIndex(onStatus);
        // A name-only pass reads no guide rows, so the now/next snapshot this
        // would build and transfer is pure cost in front of the live rows the
        // hub is waiting for. The full pass that follows builds it, and every
        // pass after that reuses it.
        if (includeGuide) await _syncGuide(onStatus);
        var discoverInMatcher =
            includeGuide && (onGuideEvents != null || onGuideProgress != null);
        if (discoverInMatcher) {
          try {
            final games =
                await _sharedLightGuide(onProgress: onGuideProgress);
            if (games != null) {
              onGuideEvents?.call(games);
              discoverInMatcher = false;
            }
          } catch (error) {
            if (_closed) rethrow;
            debugPrint('Sports early guide: ${error.runtimeType}');
          }
        }
        final choices = {
          for (final game in games)
            if (picks.channelIdFor(game) case final id?)
              SportsChannelPicks.eventKey(game): id
        };
        final response = await _request(
            'match',
            (
              games,
              choices,
              {
                for (final g in games)
                  SportsChannelPicks.eventKey(g): picks is SportsMatchRejections
                      ? (picks as SportsMatchRejections).rejectedKeysFor(g)
                      : <String>{}
              },
              limit,
              includeGuide,
              includePossible,
              _clock(),
              onStatus != null,
              discoverInMatcher && onGuideEvents != null,
              discoverInMatcher && onGuideProgress != null,
            ),
            progress: onProgress,
            onStatus: onStatus,
            onGuideEvents: onGuideEvents,
            onGuideProgress: onGuideProgress);
        final (matches, statuses) =
            response as (Map<String, List<ChannelMatch>>, Map<String, String?>);
        _guideStatuses.addAll(statuses);
        if (_guideStatuses.length > 2048) {
          _guideStatuses.removeWhere((key, _) => !statuses.containsKey(key));
        }
        return _restoreMatches(matches);
      }, interactive: interactive);

  @override
  List<Channel> search(String query, {int limit = 200}) {
    if (limit <= 0) return const [];
    final key = '${sportsNormalize(query)}|$limit';
    return _searchCache.putIfAbsent(key, () {
      if (_searchCache.length >= 24) {
        _searchCache.remove(_searchCache.keys.first);
      }
      final words = sportsNormalize(query)
          .trim()
          .split(' ')
          .where((w) => w.isNotEmpty)
          .toList();
      return _channels
          .where((c) =>
              !c.name.trimLeft().startsWith('###') &&
              Channel.isLiveId(c.rawId) &&
              words.every(sportsNormalize(c.name).contains))
          .take(limit)
          .toList();
    });
  }

  @override
  Future<List<ChannelMatch>> alternativesFor(SportsGame game,
          {List<ChannelMatch> matches = const [],
          bool Function()? isCancelled}) =>
      _run(() async {
        if (isCancelled?.call() == true) return const [];
        await _ensureIndex();
        await _syncGuide();
        if (isCancelled?.call() == true) return const [];
        final rows = await _request('alternatives', (game, matches, _clock()));
        return isCancelled?.call() == true
            ? const []
            : rows as List<ChannelMatch>;
      }, interactive: true);

  @override
  Future<List<ChannelSearchResult>> searchWithGuide(String query,
          {List<ChannelMatch> matches = const [],
          int limit = 200,
          bool Function()? isCancelled}) =>
      _run(() async {
        if (isCancelled?.call() == true) return const [];
        await _ensureIndex();
        await _syncGuide();
        if (isCancelled?.call() == true) return const [];
        final rows = (await _request('search', (query, matches, limit)) as List)
            .cast<ChannelSearchResult>();
        if (isCancelled?.call() == true) return const [];
        return [
          for (final row in rows)
            ChannelSearchResult(channelById(row.channel.id) ?? row.channel,
                match: row.match == null ? null : _restore(row.match!),
                programme: row.programme,
                programmeSearchHit: row.programmeSearchHit)
        ];
      }, interactive: true);
}

class _WorkerPicks implements SportsMatchPicks, SportsMatchRejections {
  _WorkerPicks(this.choices, [this.rejected = const {}]);
  final Map<String, Set<String>> rejected;
  @override
  int get decisionsRevision => 0;
  @override
  Set<String> rejectedKeysFor(SportsGame game) =>
      rejected[SportsChannelPicks.eventKey(game)] ?? const {};
  final Map<String, String> choices;
  @override
  String? channelIdFor(SportsGame game) =>
      choices[SportsChannelPicks.eventKey(game)];
}

class _WorkerGuide implements SportsMatchGuide {
  _WorkerGuide(this.host);

  /// Catalogue channel ids a title search may return rows for, in every
  /// stored form (raw, trimmed, lowercased — the programme table keeps the
  /// provider's own casing while matching itself is case-insensitive).
  /// Lets the host answer title searches from its title dictionary instead
  /// of scanning and transferring the whole day window. Set once per
  /// catalogue in the matcher's prepare step; null disables scoping.
  List<String>? titleChannelScope;
  final SendPort host;
  final pending = <int, Completer<List<EpgProgram>>>{};
  final chunks = <int, List<EpgProgram>>{};
  int sequence = 0;
  @override
  int changeRevision = 0;
  // Snapshot turnover changes current-programme evidence, not the stored
  // schedule. SQL result caches can survive that turnover within their window.
  int queryRevision = 0;
  int? fingerprint;
  int? fingerprintRevision;
  bool diskCacheAllowed = false;
  @override
  DateTime? lastUpdated;
  Map<String, EpgProgram> current = {}, next = {};
  final reads = GuideReadTracker();
  @override
  EpgProgram? getCurrentProgram(String id) {
    final key = normalizeEpgId(id);
    reads.record(key);
    return current[key];
  }

  @override
  EpgProgram? getNextProgram(String id) {
    final key = normalizeEpgId(id);
    reads.record(key);
    return next[key];
  }

  Future<List<EpgProgram>> query(String kind, DateTime from, DateTime to,
      List<String> terms, [List<String>? scope]) {
    final id = ++sequence;
    final done = Completer<List<EpgProgram>>();
    pending[id] = done;
    chunks[id] = [];
    host.send((id, 'guide', (kind, from, to, terms, scope)));
    return done.future;
  }

  @override
  Future<List<EpgProgram>> findProgrammesByTitle(
          DateTime from, DateTime to, List<String> terms) =>
      query('titles', from, to, terms, titleChannelScope);
  @override
  Future<List<EpgProgram>> findSportsProgrammesForChannels(
          List<String> ids, DateTime from, DateTime to) =>
      query('channels', from, to, ids);
}

void _sportsWorkerMain(SendPort host) {
  final port = ReceivePort();
  final guide = _WorkerGuide(host);
  var now = DateTime.now();
  final matcher = SportsChannelMatcher(guide, clock: () => now);
  var channels = <Channel>[];
  Map<String, EpgProgram> previousCurrent = {}, previousNext = {};
  var resetEvidence = true;
  Future<void> chain = Future.value();
  host.send(port.sendPort);
  port.listen((dynamic message) {
    final (id, kind, value) = message as (int, String, Object?);
    if (kind == 'guideChunk') {
      guide.chunks[id]?.addAll(value as List<EpgProgram>);
      return;
    }
    if (kind == 'guideResult' || kind == 'guideError') {
      final pending = guide.pending.remove(id);
      final chunks = guide.chunks.remove(id) ?? <EpgProgram>[];
      if (kind == 'guideError') {
        pending?.completeError(StateError(value.toString()));
      } else {
        pending?.complete(chunks..addAll(value as List<EpgProgram>));
      }
      return;
    }
    chain = chain.then((_) async {
      Object? result;
      try {
        switch (kind) {
          case 'beginIndex':
            channels = [];
            if (value is String) {
              matcher._diskCache ??= SportsMatchDiskCache(File(value));
              matcher._channelTextCache ??=
                  SportsChannelTextCache(File('$value.channel-text-v1'));
            }
          case 'indexChunk':
            // Compact records: only the fields the worker-side index reads.
            // Reconstruction matches the previous full-object transfer field
            // for field (playlist/url already arrived stripped).
            for (final record in value as List) {
              final (id, rawId, name, group, epgId) =
                  record as (String, String, String, String, String);
              channels.add(Channel(
                  id: id,
                  rawId: rawId,
                  playlistId: '',
                  name: name,
                  group: group,
                  url: '',
                  epgIdOverride: epgId));
            }
          case 'finishGuideIndex':
            await _prepareGuideCatalogue(matcher, channels);
            channels = [];
            result = <String>[];
          case 'finishIndex':
            await matcher.prepare(channels,
                onStatus: value == true
                    ? (status) => host.send((id, 'status', status))
                    : null);
            result = matcher.skyTennisChannels.map((c) => c.id).toList();
            channels = [];
          case 'beginGuideSnapshot':
            final (_, queryRevision, updated) = value as (int, int, DateTime?);
            // Revision changes only after comparing the completed snapshot.
            // A timer refresh of identical evidence is not a new match input.
            resetEvidence = guide.fingerprint == null ||
                guide.queryRevision != queryRevision ||
                guide.lastUpdated != updated;
            previousCurrent = guide.current;
            previousNext = guide.next;
            guide.queryRevision = queryRevision;
            guide.lastUpdated = updated;
            guide.current = {};
            guide.next = {};
          case 'guideSnapshotChunk':
            final (current, rows) = value as (bool, Map<String, EpgProgram>);
            (current ? guide.current : guide.next).addAll(rows);
          case 'endGuideDiscoverySnapshot':
            // This worker has no scoring or disk cache. Source revisions and
            // programme boundaries already invalidate its snapshot; hashing
            // every synopsis again would only delay exact guide discovery.
            guide.changeRevision++;
            matcher._discoveryKey = null;
            previousCurrent = const {};
            previousNext = const {};
          case 'endGuideSnapshot':
            guide.diskCacheAllowed = value == true;
            // Rolling hash over the same evidence the old SHA-256 digest
            // covered, without a JSON encode per programme row. StableHash, not
            // Object.hash: stored match keys include this fingerprint, so it
            // has to come out the same in the next process.
            final fingerprint = StableHash(StableHash.of(
                [guide.lastUpdated?.millisecondsSinceEpoch, guide.queryRevision]));
            final changed = <String>{};
            var synopsisChanged = false;
            bool synopsis(EpgProgram? p) {
              if (p == null || p.description?.isNotEmpty != true) return false;
              final title = _fixtureText(p.title);
              return _guideIdentity(p, title) != title;
            }
            void changedRow(String id, EpgProgram? old, EpgProgram? row) {
              changed.add(id);
              // A previously unrelated channel can acquire opponents in its
              // synopsis. Conservatively recheck every team-sport batch then.
              if (!resetEvidence && !synopsisChanged) {
                synopsisChanged = synopsis(old) || synopsis(row);
              }
            }
            for (final (rows, previous) in [
              (guide.current, previousCurrent),
              (guide.next, previousNext)
            ]) {
              for (final entry in rows.entries) {
                final p = entry.value;
                if (!resetEvidence) {
                  final old = previous[entry.key];
                  if (old == null ||
                      old.channelId != p.channelId ||
                      old.title != p.title ||
                      old.description != p.description ||
                      old.start != p.start ||
                      old.stop != p.stop ||
                      old.isLive != p.isLive) {
                    changedRow(entry.key, old, p);
                  }
                }
                fingerprint
                  ..add(entry.key)
                  ..add(p.channelId)
                  ..add(p.title)
                  ..add(p.description)
                  ..add(p.start.millisecondsSinceEpoch)
                  ..add(p.stop.millisecondsSinceEpoch)
                  ..add(p.isLive);
              }
              if (!resetEvidence) {
                for (final entry in previous.entries) {
                  if (!rows.containsKey(entry.key)) {
                    changedRow(entry.key, entry.value, null);
                  }
                }
              }
              fingerprint.add(0);
            }
            if (guide.fingerprint != fingerprint.value ||
                guide.fingerprintRevision != guide.queryRevision) {
              guide.changeRevision++;
              matcher._guideSnapshotChanged(
                  resetEvidence ? null : guide.reads.changes(changed),
                  reset: resetEvidence,
                  synopsisChanged: synopsisChanged);
              // Future guide rows can change without affecting the now/next
              // slice. Their fingerprint is part of every stored key, so these
              // entries can no longer be read; drop them rather than let them
              // sit in the file until it fills.
              if (guide.fingerprintRevision != null) {
                matcher._diskCache?.clear();
              }
            }
            guide.fingerprintRevision = guide.queryRevision;
            guide.fingerprint = fingerprint.value;
            previousCurrent = const {};
            previousNext = const {};
          case 'guideEvents':
            final (at, report) = value as (DateTime, bool);
            now = at;
            result = await matcher.discoverGuideEvents(
                onProgress: report
                    ? (update) => host.send((id, 'guideProgress', update))
                    : null);
          case 'matchContext':
            final (games, at) = value as (List<SportsGame>, DateTime);
            now = at;
            result = await matcher.rememberMatchContext(games);
          case 'match':
            final (
              games,
              choices,
              rejected,
              limit,
              full,
              possible,
              at,
              reportStatus,
              reportDiscovery,
              reportGuideProgress,
            ) = value as (
              List<SportsGame>,
              Map<String, String>,
              Map<String, Set<String>>,
              int,
              bool,
              bool,
              DateTime,
              bool,
              bool,
              bool,
            );
            now = at;
            final sent = <String, List<ChannelMatch>>{};
            bool changed(String key, List<ChannelMatch> rows) {
              final previous = sent[key];
              if (previous != null && previous.length == rows.length) {
                var equal = true;
                for (var i = 0; i < rows.length; i++) {
                  final a = previous[i], b = rows[i];
                  if (a.channel.id != b.channel.id ||
                      a.reason != b.reason ||
                      a.score != b.score ||
                      a.detail != b.detail ||
                      !identical(a.programme, b.programme)) {
                    equal = false;
                    break;
                  }
                }
                if (equal) return false;
              }
              sent[key] = rows;
              return true;
            }
            final matches = await matcher.matchDay(
                games, _WorkerPicks(choices, rejected),
                limit: limit,
                includeGuide: full,
                includePossible: possible,
                onGuideProgress: reportGuideProgress
                    ? (update) => host.send((id, 'guideProgress', update))
                    : null,
                onGuideEvents: reportDiscovery
                    ? (events) => host.send((id, 'guideEvents', events))
                    : null,
                onStatus: reportStatus
                    ? (status) => host.send((id, 'status', status))
                    : null, onProgress: (partial) {
              final delta = {
                for (final entry in partial.entries)
                  if (changed(entry.key, entry.value)) entry.key: entry.value
              };
              if (delta.isNotEmpty) host.send((id, 'progress', delta));
            });
            result = (
              matches,
              {
                for (final g in games)
                  SportsChannelPicks.eventKey(g): matcher.guideStatusFor(g)
              }
            );
          case 'alternatives':
            final (game, matches, at) =
                value as (SportsGame, List<ChannelMatch>, DateTime);
            now = at;
            final rows = await matcher.alternativesFor(game, matches: matches);
            // Bound host-side decoding/restoration work, even for unusually
            // large sport categories. The list itself remains lazily rendered.
            for (var i = 0; i < rows.length; i += 128) {
              host.send(
                  (id, 'alternativesChunk', rows.skip(i).take(128).toList()));
              await Future<void>.delayed(Duration.zero);
            }
            result = null;
          case 'search':
            final (query, matches, limit) =
                value as (String, List<ChannelMatch>, int);
            result = await matcher.searchWithGuide(query,
                matches: matches, limit: limit);
          default:
            throw StateError('Unknown sports task');
        }
        host.send((id, 'result', result));
      } catch (error) {
        guide.reads.cancel();
        host.send((id, 'error', error.toString()));
      }
    });
  });
}
