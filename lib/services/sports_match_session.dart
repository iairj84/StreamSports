import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/sports.dart';
import 'epg_service.dart' show normalizeEpgId;
import 'sports_channel_matcher.dart';
import 'sports_guide_overlay.dart';
import 'sports_match_inputs.dart';

/// Presentation state for one day/catalogue. Only completed, current-input
/// results replace a completed check. A progressive batch can populate a new
/// event, but cannot erase an existing guide match while rechecking it.
class SportsMatchSession {
  SportsMatchSession({this.maxRetainedEvents = 2000})
      : assert(maxRetainedEvents >= 0);
  final int maxRetainedEvents;
  final _retained = <String, _RetainedMatch>{};
  final _evidenceVersions = <String, Object?>{};
  Object? _evidenceVersion;
  @visibleForTesting
  int get retainedEventCount => _retained.length;

  /// The minimal completed state a disk snapshot stores. Evidence revisions
  /// are deliberately omitted: a cold open must recheck them, not report them
  /// as verified.
  SportsMatchSessionDiskState exportDiskState() => SportsMatchSessionDiskState(
        identities: Map.of(identities),
        fixtures: Map.of(_fixtures),
        completed: Map.of(_completed),
        checkedAt: Map.of(_checkedAt),
        pickIds: Map.of(_pickIds),
        matches: Map.of(matches),
      );

  /// Restores a completed board for display before its background recheck.
  /// Every restored answer is marked due, so the normal pass treats it as a
  /// silent refresh and never as already verified.
  factory SportsMatchSession.fromDiskState(SportsMatchSessionDiskState state,
      {required int catalogue}) {
    final session = SportsMatchSession();
    session.identities = Map.unmodifiable(state.identities);
    session._identitiesRevision = state.identities.isEmpty ? 0 : 1;
    session._fixtures = Map.unmodifiable(state.fixtures);
    session._pickIds = Map.unmodifiable(state.pickIds);
    session.matches = Map.unmodifiable({
      for (final entry in state.matches.entries)
        entry.key: List<ChannelMatch>.unmodifiable(entry.value),
    });
    session.checked = const {};
    session._completed.addAll(state.completed);
    session._checkedAt.addAll(state.checkedAt);
    session._stale.addAll(state.completed.keys);
    session._catalogue = catalogue;
    return session;
  }

  /// Rebind a restored session to the current catalogue revision. Disk
  /// snapshots store content and day keys instead, because the runtime
  /// revision number is different after every restart.
  void bindCatalogue(int catalogue) => _catalogue = catalogue;

  /// Keep the saved game models for the first input refresh, so a fixture
  /// comparison can tell a changed event from a mere guide/listing rebind.
  void bindRestoredGames(Iterable<SportsGame> games) {
    _games = {
      for (final game in games) SportsChannelPicks.eventKey(game): game,
    };
  }
  void discardHiddenResults() => _retained.clear();
  Map<String, String> identities = const {};
  int _identitiesRevision = 0;

  /// Bumped whenever [identities] changes content. A matching signature can
  /// compare this int instead of the map, which only compared equal while the
  /// same instance was kept: a refactor that rebuilt an equal map would have
  /// silently looked like new evidence and cost a pass for nothing.
  int get identitiesRevision => _identitiesRevision;

  Map<String, String> _fixtures = const {};
  Map<String, SportsGame> _games = const {};
  Map<String, String?> _pickIds = const {};
  Map<String, List<ChannelMatch>> matches = const {};
  Set<String> checked = const {};
  final _completed = <String, String>{};
  final _checkedAt = <String, DateTime>{};
  /// Completed matches whose check has aged out. They stay published while the
  /// next pass rechecks them, and are not reported as checked meanwhile.
  final _stale = <String>{};
  int? _catalogue;
  SportsMatchPicks? _decisionSource;
  int? _decisionRevision;

  /// Copy bookkeeping without sharing mutable maps between concurrent routes.
  /// Evidence lists/models are immutable; their original check times survive.
  SportsMatchSession copy() =>
      SportsMatchSession(maxRetainedEvents: maxRetainedEvents)
        ..identities = identities
        .._identitiesRevision = _identitiesRevision
        .._fixtures = _fixtures
        .._games = _games
        .._pickIds = _pickIds
        ..matches = matches
        ..checked = checked
        .._completed.addAll(_completed)
        .._checkedAt.addAll(_checkedAt)
        .._stale.addAll(_stale)
        .._retained.addAll(_retained)
        .._evidenceVersions.addAll(_evidenceVersions)
        .._evidenceVersion = _evidenceVersion
        .._catalogue = _catalogue
        .._decisionSource = _decisionSource
        .._decisionRevision = _decisionRevision;

  /// Expire only fixtures whose known coverage boundary passed while away.
  void expireEvents(Set<String> keys) {
    if (keys.isEmpty) return;
    _completed.removeWhere((key, _) => keys.contains(key));
    _checkedAt.removeWhere((key, _) => keys.contains(key));
    _stale.removeWhere(keys.contains);
    _retained.removeWhere((key, _) => keys.contains(key));
    _evidenceVersions.removeWhere((key, _) => keys.contains(key));
    _publish({
      for (final e in matches.entries)
        if (!keys.contains(e.key)) e.key: e.value
    });
  }

  /// Publish shared or restored answers now, but keep them due for the next
  /// background pass so the device validates them against its own guide.
  void markRechecksDue() {
    if (_completed.isEmpty) return;
    _stale.addAll(_completed.keys);
    _publish(matches);
  }

  int get recheckingCount => _stale.length;

  /// True while [checked] omits results only because they aged out: the next
  /// pass refreshes known answers rather than examining anything new.
  bool get hasDueRechecks => _stale.isNotEmpty;

  /// True once this event has any completed check recorded, even one that has
  /// since aged out of [checked]. Cards use it to tell "never examined" from
  /// "examined, now being refreshed": only the first is still pending, so an
  /// aged result keeps its channels and its place in the Possible filter while
  /// the silent re-check runs. It clears when the evidence that produced the
  /// result stops being usable, which is a real reset.
  bool wasCompleted(String key) => _completed.containsKey(key);

  /// Events holding a completed check, stale ones included - what the board has
  /// an answer for, as opposed to [checked], which is the work left.
  int get completedCount => _completed.length;

  void updateInputs(List<SportsGame> games, SportsMatchPicks picks,
      int catalogue, DateTime now,
      {Object? evidenceVersion, Set<String>? changedGuideChannels}) {
    final previousEvidenceVersion = _evidenceVersion;
    final evidenceChanged = previousEvidenceVersion != evidenceVersion;
    final changedGuide = changedGuideChannels == null
        ? null
        : {for (final id in changedGuideChannels) normalizeEpgId(id)};
    final decisionRevision = picks is SportsMatchRejections
        ? (picks as SportsMatchRejections).decisionsRevision
        : 0;
    final sameDecisions = identical(picks, _decisionSource) &&
        decisionRevision == _decisionRevision;
    final current = {for (final g in games) SportsChannelPicks.eventKey(g): g};
    // Hiding an event is not an evidence change. Keep a bounded working set
    // outside the displayed maps, and validate it again before publication.
    if (_catalogue != catalogue) {
      _retained.clear();
    } else if (evidenceChanged && changedGuide != null) {
      final kept = <String, _RetainedMatch>{};
      for (final entry in _retained.entries) {
        final retained = entry.value;
        if (!retained.isFresh(now)) continue;
        if (retained.evidenceVersion == evidenceVersion) {
          kept[entry.key] = retained;
        } else if (!_guideChangeAffects(
            retained.game, retained.matches, changedGuide)) {
          kept[entry.key] = retained.withEvidenceVersion(evidenceVersion);
        }
      }
      _retained
        ..clear()
        ..addAll(kept);
    } else {
      _retained.removeWhere((_, entry) =>
          entry.evidenceVersion != evidenceVersion || !entry.isFresh(now));
    }
    if (_catalogue == catalogue) {
      for (final entry in matches.entries) {
        if (current.containsKey(entry.key)) continue;
        final game = _games[entry.key];
        if (game == null) continue;
        if (evidenceChanged) {
          if (changedGuide == null ||
              _guideChangeAffects(game, entry.value, changedGuide)) {
            continue;
          }
        } else if (_evidenceVersions[entry.key] != evidenceVersion) {
          continue;
        }
        final at = _checkedAt[entry.key];
        if (at == null) continue;
        // Retention uses the same sticky horizon as the recheck below.
        final until = sportsMatchMemoryUntil(game, at,
            sticky: _isStickyMatch(entry.value));
        final retained = _RetainedMatch(
            game: game,
            fixture: _fixtures[entry.key]!,
            pickId: _pickIds[entry.key],
            matches: entry.value,
            completed: _completed[entry.key],
            checkedAt: at,
            expiresAt: until,
            evidenceVersion: evidenceVersion);
        if (retained.isFresh(now)) {
          _retained.remove(entry.key);
          _retained[entry.key] = retained;
        }
      }
    }
    final restored = <String, _RetainedMatch>{};
    for (final key in current.keys) {
      final entry = _retained.remove(key);
      if (entry == null) continue;
      restored[key] = entry;
      _checkedAt[key] = entry.checkedAt;
      _evidenceVersions[key] = entry.evidenceVersion;
      if (entry.completed case final completed?) _completed[key] = completed;
    }
    final retainedLimit =
        (maxRetainedEvents - current.length).clamp(0, maxRetainedEvents);
    while (_retained.length > retainedLimit) {
      _retained.remove(_retained.keys.first);
    }
    final previousMatches = restored.isEmpty
        ? matches
        : {
            ...matches,
            for (final entry in restored.entries)
              entry.key: entry.value.matches,
          };
    final ids = <String, String>{}, fixtures = <String, String>{};
    final pickIds = <String, String?>{};
    for (final e in current.entries) {
      final pick = pickIds[e.key] = picks.channelIdFor(e.value);
      // Models are replaced on score/fixture/enrichment updates. Reuse their
      // encoded inputs across repeated queue checks, but always read mutable
      // manual picks and always run the time-based evidence expiry below.
      if (sameDecisions &&
          !restored.containsKey(e.key) &&
          identical(_games[e.key], e.value) &&
          _pickIds[e.key] == pick) {
        ids[e.key] = identities[e.key]!;
        fixtures[e.key] = _fixtures[e.key]!;
      } else {
        ids[e.key] = SportsChannelMatcher.matchingIdentity(e.value, picks);
        fixtures[e.key] = SportsChannelMatcher.matchingIdentity(e.value, picks,
            includeBroadcasts: false, includePick: false);
      }
    }
    final kept = <String, List<ChannelMatch>>{};
    for (final e in previousMatches.entries) {
      // A new catalogue is a different board: nothing carries over. A hidden
      // event's rows were already archived above, and an archive is only
      // restored against the exact fixture it was checked with.
      if (_catalogue != catalogue || !current.containsKey(e.key)) continue;
      final game = current[e.key]!;
      final archived = restored[e.key];
      final fixtureChanged =
          fixtures[e.key] != (archived?.fixture ?? _fixtures[e.key]);
      if (fixtureChanged &&
          (archived != null || _coreFixtureChanged(game, e.key, picks))) {
        // A different core event (teams, timing, phase) wearing this key
        // invalidates the old rows outright. But a mere rebinding of the
        // same event's guide slots must not yank its channels off the card:
        // it keeps showing them while the recheck it now owes runs, the
        // same as an evidence-version change.
        continue;
      }
      final at = _checkedAt[e.key];
      // Recheck when the fixture's own memory horizon ends: five minutes
      // while it is live or about to start, half an hour later today, six
      // hours once over, and never past a known transition (kick-off, end,
      // programme or listing change). A blanket five minutes rechecked
      // tomorrow's fixtures all afternoon; no horizon at all would leave a
      // live match unchecked after its channels rotated. High-confidence
      // matches use the sticky six-hour horizon instead, so a live game with
      // event-specific evidence is not rechecked while its programme runs.
      // Changed inputs always owe a recheck now, whatever the horizon says.
      final due = fixtureChanged ||
          at == null ||
          !now.isBefore(sportsMatchMemoryUntil(game, at,
              sticky: _isStickyMatch(e.value)));
      if (due && _completed.containsKey(e.key)) _stale.add(e.key);
      bool isUsable(ChannelMatch m) {
        if (picks is SportsMatchRejections &&
            sportsChannelRejected(
                (picks as SportsMatchRejections)
                    .rejectedKeysFor(current[e.key]!),
                m.channel.id,
                m.programme)) {
          return false;
        }
        if (m.reason == MatchReason.pick) {
          return m.channel.id == pickIds[e.key];
        }
        return _programmeIsFresh(m, current[e.key]!, now);
      }

      if (e.value.every(isUsable)) {
        kept[e.key] = e.value;
      } else {
        kept[e.key] = e.value.where(isUsable).toList();
        if (e.value.any((m) => m.reason != MatchReason.pick && !isUsable(m))) {
          _completed.remove(e.key);
        }
      }
      // Trying a different feed changes the preference, not the fixture or
      // its guide evidence. Keep alternatives usable while the check runs.
      // An old saved pick must not remain falsely confirmed after switching.
      final pick = pickIds[e.key];
      final previousPick = restored.containsKey(e.key)
          ? restored[e.key]!.pickId
          : _pickIds[e.key];
      if (pick != previousPick && pick != null) {
        final candidate =
            kept[e.key]!.where((m) => m.channel.id == pick).firstOrNull;
        if (candidate != null) {
          kept[e.key] = [
            ChannelMatch(candidate.channel, MatchReason.pick, 1000,
                programme: candidate.programme),
            for (final m in kept[e.key]!)
              if (m.channel.id != pick) m,
          ];
        }
      }
    }
    // A guide refresh that names its changed channels rechecks only cards
    // those channels could affect. Every other completed card carries its
    // answer forward to the new evidence version and stays checked, but only
    // when it was checked against the immediately previous evidence.
    if (evidenceChanged) {
      if (changedGuide == null) {
        _stale.addAll(_completed.keys);
      } else {
        for (final key in _completed.keys) {
          if (!current.containsKey(key)) continue;
          final game = current[key]!;
          final rows = kept[key] ?? const <ChannelMatch>[];
          final affected = _guideChangeAffects(game, rows, changedGuide);
          if (affected) {
            _stale.add(key);
          } else if (!_stale.contains(key)) {
            final version = _evidenceVersions[key];
            if (version == previousEvidenceVersion ||
                version == evidenceVersion) {
              _evidenceVersions[key] = evidenceVersion;
            } else {
              _stale.add(key);
            }
          }
        }
      }
    }
    _completed.removeWhere((key, _) => !kept.containsKey(key));
    _checkedAt.removeWhere((key, _) => !kept.containsKey(key));
    _evidenceVersions.removeWhere((key, _) => !kept.containsKey(key));
    _stale.removeWhere(
        (key) => !kept.containsKey(key) || !_completed.containsKey(key));
    if (!mapEquals(identities, ids)) {
      identities = ids;
      _identitiesRevision++;
    }
    if (!mapEquals(_fixtures, fixtures)) _fixtures = fixtures;
    _games = current;
    _pickIds = pickIds;
    _catalogue = catalogue;
    _evidenceVersion = evidenceVersion;
    _decisionSource = picks;
    _decisionRevision = decisionRevision;
    _publish(kept);
  }

  /// A batch is compared with the inputs captured when its job started, not
  /// with a newer scoreboard's request token. Score-only polls remain valid.
  bool apply(Map<String, List<ChannelMatch>> batch,
      Map<String, String> expected, int catalogue, DateTime now,
      {required bool complete}) {
    if (_catalogue != catalogue) return false;
    Map<String, List<ChannelMatch>>? next;
    var accepted = false;
    for (final e in batch.entries) {
      if (expected[e.key] != identities[e.key] || !_games.containsKey(e.key)) {
        continue;
      }
      if (!complete && _completed.containsKey(e.key)) continue;
      accepted = true;
      // A reply may contain a historical slot or arrive after that slot ends.
      // Apply the same programme-expiry rule used by updateInputs before
      // publishing it. Otherwise every cached reply restores expired evidence
      // and the next batch immediately invalidates this completed check again.
      final game = _games[e.key]!;
      final incoming = e.value.every((m) => _programmeIsFresh(m, game, now))
          ? e.value
          : e.value.where((m) => _programmeIsFresh(m, game, now)).toList();
      final old = matches[e.key];
      if (old == null || !_sameMatches(old, incoming)) {
        (next ??= Map<String, List<ChannelMatch>>.of(matches))[e.key] =
            incoming;
      }
      _checkedAt[e.key] = now;
      _evidenceVersions[e.key] = _evidenceVersion;
      if (complete) {
        _completed[e.key] = expected[e.key]!;
        _stale.remove(e.key);
      }
    }
    return accepted && _publish(next ?? matches);
  }

  /// A game sticks when its top match carries sticky evidence (see
  /// [ChannelMatch.isStickyEvidence]). Rows are ranked best-first, so the
  /// first row decides. Empty rows are never sticky, so a game with no
  /// channels is still rechecked for new coverage.
  static bool _isStickyMatch(List<ChannelMatch> rows) =>
      rows.isNotEmpty && rows.first.isStickyEvidence;

  /// Whether a change to [changed] guide channels can alter this completed
  /// card's answer. Guide-derived cards and empty checks are always due; a
  /// card checked only by saved picks is untouched; any other card is due
  /// when one of its candidate channels or programmes uses a changed channel.
  static bool _guideChangeAffects(
      SportsGame game, List<ChannelMatch> rows, Set<String> changed) {
    if (changed.isEmpty) return false;
    if (game.isGuideEvent) return true;
    if (rows.isEmpty) return true;
    final evidenceRows = rows.where((m) => m.reason != MatchReason.pick);
    if (evidenceRows.isEmpty) return false;
    if (game.guideProgrammes.any((p) =>
        p.channelId.isNotEmpty && changed.contains(normalizeEpgId(p.channelId)))) {
      return true;
    }
    for (final row in evidenceRows) {
      final programmeId = row.programme?.channelId ?? '';
      if ((programmeId.isNotEmpty &&
              changed.contains(normalizeEpgId(programmeId))) ||
          (row.channel.epgId.isNotEmpty &&
              changed.contains(normalizeEpgId(row.channel.epgId)))) {
        return true;
      }
    }
    return false;
  }

  /// True when the event itself changed (teams, timing, phase), as opposed
  /// to a mere rebinding of its guide slots. Only computed after the full
  /// fixture already mismatched, so quiet polls never pay for it.
  bool _coreFixtureChanged(
      SportsGame game, String key, SportsMatchPicks picks) {
    final old = _games[key];
    if (old == null) return true;
    String core(SportsGame g) => SportsChannelMatcher.matchingIdentity(g, picks,
        includeBroadcasts: false,
        includePick: false,
        includeGuideProgrammes: false);
    return core(game) != core(old);
  }

  static bool _programmeIsFresh(
      ChannelMatch match, SportsGame game, DateTime now) {
    final programme = match.programme;
    return match.reason == MatchReason.pick ||
        programme == null ||
        programme.stop.isAfter(now) ||
        game.state == GameState.post;
  }

  /// Retitles the Live TV guide for channels this session has matched.
  ///
  /// Display only: the overlay is never read back as matching evidence, so a
  /// title shown in the guide cannot confirm the channel that produced it.
  void publishGuideOverlay() => SportsGuideOverlay.instance.publishMatches(
      _games.values, matches,
      key: SportsChannelPicks.eventKey, scope: _catalogue);

  bool _publish(Map<String, List<ChannelMatch>> next) {
    // Completion is tied to the evidence it was checked against: a guide
    // revision change leaves the published match on screen (see updateInputs)
    // but requests another check, so the next pass batches it again.
    final resolved = next.isEmpty
        ? next
        : SportsChannelMatcher.resolveSharedFeedConflicts(
            next, _games.values);
    final done = {
      for (final id in identities.keys)
        if (_completed[id] == identities[id] &&
            _evidenceVersions[id] == _evidenceVersion &&
            !_stale.contains(id))
          id
    };
    final changed = !identical(matches, resolved) &&
        (matches.length != resolved.length ||
            resolved.entries
                .any((e) => !identical(matches[e.key], e.value)));
    final checksChanged =
        checked.length != done.length || !checked.containsAll(done);
    if (changed) {
      matches = resolved;
      publishGuideOverlay();
    }
    if (checksChanged) checked = done;
    return changed || checksChanged;
  }

  static bool _sameMatches(List<ChannelMatch> a, List<ChannelMatch> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i], p = x.programme, q = y.programme;
      if (x.channel.id != y.channel.id ||
          x.reason != y.reason ||
          x.score != y.score ||
          x.detail != y.detail ||
          p?.title != q?.title ||
          p?.description != q?.description ||
          p?.start != q?.start ||
          p?.stop != q?.stop ||
          p?.isLive != q?.isLive ||
          !listEquals(x.supportingBroadcasts, y.supportingBroadcasts)) {
        return false;
      }
    }
    return true;
  }
}

/// Serializable completed-session state for the disk board cache.
class SportsMatchSessionDiskState {
  const SportsMatchSessionDiskState({
    required this.identities,
    required this.fixtures,
    required this.completed,
    required this.checkedAt,
    required this.pickIds,
    required this.matches,
  });
  final Map<String, String> identities;
  final Map<String, String> fixtures;

  /// Event key -> the identity that produced its completed answer.
  final Map<String, String> completed;
  final Map<String, DateTime> checkedAt;
  final Map<String, String?> pickIds;
  final Map<String, List<ChannelMatch>> matches;
}

class _RetainedMatch {
  const _RetainedMatch(
      {required this.game,
      required this.fixture,
      required this.pickId,
      required this.matches,
      required this.completed,
      required this.checkedAt,
      required this.expiresAt,
      required this.evidenceVersion});
  final SportsGame game;
  final String fixture;
  final String? pickId, completed;
  final List<ChannelMatch> matches;
  final DateTime checkedAt, expiresAt;
  final Object? evidenceVersion;
  bool isFresh(DateTime now) =>
      !now.isBefore(checkedAt) && now.isBefore(expiresAt);
  _RetainedMatch withEvidenceVersion(Object? version) => _RetainedMatch(
      game: game,
      fixture: fixture,
      pickId: pickId,
      matches: matches,
      completed: completed,
      checkedAt: checkedAt,
      expiresAt: expiresAt,
      evidenceVersion: version);
}

/// At most one running job plus one replaceable follow-up. Bursts of score,
/// guide and listing updates never build an unbounded chain of obsolete jobs.
class SportsMatchWork {
  Future<void> Function()? _latest;
  Completer<void>? _idle;
  Future<void> request(Future<void> Function() job) {
    _latest = job;
    if (_idle != null) return _idle!.future;
    final idle = _idle = Completer<void>();
    scheduleMicrotask(() async {
      Object? failure;
      StackTrace? trace;
      while (_latest != null) {
        final next = _latest!;
        _latest = null;
        try {
          await next();
        } catch (error, stack) {
          failure = error;
          trace = stack;
        }
      }
      _idle = null;
      if (failure == null) {
        idle.complete();
      } else {
        idle.completeError(failure, trace);
      }
    });
    return idle.future;
  }
}
