import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/sports_match_session.dart';
import 'package:nox_iptv/utils/sports_scroll_anchor.dart';

class _Picks implements SportsMatchPicks {
  String? picked;
  @override
  String? channelIdFor(SportsGame g) => picked;
}

class _Decisions extends _Picks implements SportsMatchRejections {
  @override
  int decisionsRevision = 0;
  final rejected = <String>{};
  @override
  Set<String> rejectedKeysFor(SportsGame game) => rejected;
}

class _EventPicks implements SportsMatchPicks {
  _EventPicks(this.picks);
  final Map<String, String> picks;
  @override
  String? channelIdFor(SportsGame game) =>
      picks[SportsChannelPicks.eventKey(game)];
}

void main() {
  final now = DateTime.utc(2026, 10, 24, 10);
  final channel = Channel(
      id: 'one',
      rawId: 'one',
      playlistId: 'p',
      name: 'Event feed',
      group: 'Sport',
      url: 'https://example.invalid');
  SportsGame game(
          {String id = 'one',
          String away = 'Leeds',
          String score = '0',
          List<SportsBroadcast> online = const [],
          List<EpgProgram> guide = const []}) =>
      SportsGame(
          id: id,
          league: sportsLeagueById('eng.1')!,
          start: now,
          state: GameState.live,
          statusText: 'Live',
          onlineBroadcasts: online,
          guideProgrammes: guide,
          home: SportsTeam(
              id: 'home',
              name: 'Everton',
              shortName: 'Everton',
              abbreviation: 'EVE',
              score: score),
          away: SportsTeam(
              id: 'away', name: away, shortName: away, abbreviation: 'LEE'));
  final strong = ChannelMatch(channel, MatchReason.guide, 500,
      programme: EpgProgram(
          channelId: 'one',
          title: 'Everton vs Leeds',
          start: now,
          stop: now.add(const Duration(hours: 2))));
  final weak = ChannelMatch(channel, MatchReason.sport, 80);
  late SportsMatchSession session;
  setUp(() {
    session = SportsMatchSession();
    session.updateInputs([game()], _Picks(), 1, now);
  });
  Map<String, List<ChannelMatch>> batch(List<ChannelMatch> matches) =>
      {'eng.1:one': matches};
  void complete(List<ChannelMatch> matches) =>
      session.apply(batch(matches), session.identities, 1, now, complete: true);

  test('a corrected live marker replaces the program shown in suggestions',
      () {
    complete([strong]);
    final p = strong.programme!;
    final corrected = ChannelMatch(channel, strong.reason, strong.score,
        programme: EpgProgram(
            channelId: p.channelId,
            title: p.title,
            start: p.start,
            stop: p.stop,
            isLive: true));
    expect(
        session.apply(batch([corrected]), session.identities, 1, now,
            complete: true),
        isTrue);
    expect(session.matches.values.single.single.programme!.isLive, isTrue);
  });

  test('partial refresh cannot downgrade a completed match; final evidence can',
      () {
    complete([strong]);
    final original = session.matches;
    session.apply(batch([weak]), session.identities, 1, now, complete: false);
    expect(session.matches, same(original));
    session.apply(batch([]), session.identities, 1, now, complete: false);
    expect(session.matches, same(original));
    complete([weak]);
    expect(session.matches.values.single.single.isConfident, false);
  });
  test('score updates preserve identity and result list objects', () {
    complete([strong]);
    final original = session.matches, identities = session.identities;
    session.updateInputs([game(score: '1')], _Picks(), 1, now);
    expect(session.identities, same(identities));
    expect(session.matches, same(original));
    expect(session.checked, {'eng.1:one'});
    expect(session.apply(batch([strong]), identities, 1, now, complete: true),
        false);
  });
  test('a later guide match downgrades a completed name match on its feed',
      () {
    final other = game(id: 'two');
    session.updateInputs([game(), other], _Picks(), 1, now);
    final nameMatch = ChannelMatch(channel, MatchReason.name, 420);
    final guideMatch = ChannelMatch(channel, MatchReason.guide, 500);
    session.apply({'eng.1:one': [nameMatch]}, session.identities, 1, now,
        complete: true);
    expect(session.checked, {'eng.1:one'});
    session.apply({'eng.1:two': [guideMatch]}, session.identities, 1, now,
        complete: true);
    for (final key in ['eng.1:one', 'eng.1:two']) {
      final row = session.matches[key]!.single;
      expect(row.isConfident, isFalse, reason: key);
      expect(row.detail, 'Shared feed · match uncertain', reason: key);
    }
    expect(session.checked, {'eng.1:one', 'eng.1:two'});
  });

  test('a rebound fixture keeps published channels while the recheck runs',
      () {
    final slotA = EpgProgram(
        channelId: 'one',
        title: 'Everton vs Leeds',
        start: now,
        stop: now.add(const Duration(hours: 2)));
    session.updateInputs([game(guide: [slotA])], _Picks(), 1, now);
    final row = ChannelMatch(channel, MatchReason.guide, 500, programme: slotA);
    complete([row]);
    expect(session.checked, {'eng.1:one'});
    // The guide rebinds the same game to a retitled slot mid-match. The
    // card must keep its channels (still completed, queued for recheck),
    // not flash back to pending with nothing on screen.
    final slotB = EpgProgram(
        channelId: 'one',
        title: 'Everton v Leeds',
        start: now,
        stop: now.add(const Duration(hours: 2)));
    session.updateInputs([game(guide: [slotB])], _Picks(), 1, now);
    expect(session.matches['eng.1:one'], [row]);
    expect(session.wasCompleted('eng.1:one'), isTrue);
    expect(session.checked, isEmpty);
    expect(session.hasDueRechecks, isTrue);
    // The recheck lands the rebound row; the card never went pending.
    final rebound =
        ChannelMatch(channel, MatchReason.guide, 500, programme: slotB);
    expect(
        session.apply(batch([rebound]), session.identities, 1, now,
            complete: true),
        isTrue);
    expect(session.checked, {'eng.1:one'});
    expect(session.matches['eng.1:one'], [rebound]);
  });
  test('filtering an event out and back keeps its completed evidence', () {
    complete([strong]);
    final original = session.matches['eng.1:one'];
    session.updateInputs([], _Picks(), 1, now);
    expect(session.matches, isEmpty);
    expect(session.checked, isEmpty);
    session.updateInputs([game()], _Picks(), 1, now);
    expect(session.matches['eng.1:one'], same(original));
    expect(session.checked, {'eng.1:one'});
  });
  test('hidden empty checks and partial matches preserve completion status',
      () {
    for (final completed in [true, false]) {
      session = SportsMatchSession()..updateInputs([game()], _Picks(), 1, now);
      session.apply(batch(completed ? [] : [weak]), session.identities, 1, now,
          complete: completed);
      session.updateInputs([], _Picks(), 1, now);
      session.updateInputs([game()], _Picks(), 1, now);
      expect(session.matches['eng.1:one'], completed ? isEmpty : [weak]);
      expect(session.checked, completed ? {'eng.1:one'} : isEmpty);
    }
  });
  test('hidden evidence never crosses catalogue, guide, fixture or age changes',
      () {
    for (final change in ['catalogue', 'guide', 'fixture', 'age', 'rollback']) {
      session = SportsMatchSession()
        ..updateInputs([game()], _Picks(), 1, now, evidenceVersion: 1);
      complete([strong]);
      session.updateInputs([], _Picks(), 1, now, evidenceVersion: 1);
      session.updateInputs(
          [game(away: change == 'fixture' ? 'Fulham' : 'Leeds')],
          _Picks(),
          change == 'catalogue' ? 2 : 1,
          change == 'age'
              // High-confidence matches stick past the old five-minute
              // horizon; the hidden entry only expires past six hours.
              ? now.add(const Duration(hours: 7))
              : change == 'rollback'
                  ? now.subtract(const Duration(seconds: 1))
                  : now,
          evidenceVersion: change == 'guide' ? 2 : 1);
      expect(session.matches, isEmpty, reason: change);
      expect(session.checked, isEmpty, reason: change);
    }
  });
  test('an unchecked guide revision cannot be archived as new evidence', () {
    session.updateInputs([game()], _Picks(), 1, now, evidenceVersion: 1);
    complete([strong]);
    session.updateInputs([game()], _Picks(), 1, now, evidenceVersion: 2);
    session.updateInputs([], _Picks(), 1, now, evidenceVersion: 2);
    session.updateInputs([game()], _Picks(), 1, now, evidenceVersion: 2);
    expect(session.matches, isEmpty);
    expect(session.checked, isEmpty);
  });
  test('hidden picks and rejected programmes are revalidated before display',
      () {
    final fixture = game(), decisions = _Decisions()..picked = channel.id;
    session.updateInputs([fixture], decisions, 1, now);
    complete([ChannelMatch(channel, MatchReason.pick, 1000), strong]);
    session.updateInputs([], decisions, 1, now);
    decisions.picked = null;
    decisions.rejected.add(sportsRejectionKey(channel.id, strong.programme));
    decisions.decisionsRevision++;
    // A poll while hidden must not make the restored identity look current.
    session.updateInputs([], decisions, 1, now);
    session.updateInputs([fixture], decisions, 1, now);
    expect(session.matches['eng.1:one'], isEmpty);
    expect(session.checked, isEmpty);
  });
  test('hidden programme and online listing expiry are respected', () {
    for (final online in [false, true]) {
      final fixture = game(
          online: online
              ? [
                  SportsBroadcast('Sky',
                      source: 'test',
                      expiresAt: now.add(const Duration(seconds: 10)))
                ]
              : []);
      session.updateInputs([fixture], _Picks(), 1, now);
      complete([
        ChannelMatch(channel, MatchReason.guide, 500,
            programme: EpgProgram(
                channelId: 'one',
                title: 'Everton vs Leeds',
                start: now,
                stop: now.add(Duration(seconds: online ? 300 : 10))))
      ]);
      session.updateInputs([], _Picks(), 1, now);
      session.updateInputs(
          [fixture], _Picks(), 1, now.add(const Duration(seconds: 10)));
      expect(session.matches.values.expand((m) => m), isEmpty);
      expect(session.checked, isEmpty);
    }
  });
  test('retention is bounded and session copies own their hidden results', () {
    session = SportsMatchSession(maxRetainedEvents: 2);
    for (var i = 0; i < 4; i++) {
      final fixture = game(id: '$i');
      session.updateInputs([fixture], _Picks(), 1, now);
      session.apply({
        'eng.1:$i': [strong]
      }, session.identities, 1, now, complete: true);
      session.updateInputs([], _Picks(), 1, now);
      expect(session.retainedEventCount, lessThanOrEqualTo(2));
    }
    final copy = session.copy();
    copy.updateInputs([game(id: '0')], _Picks(), 1, now);
    expect(copy.matches, isEmpty);
    session.updateInputs([game(id: '3')], _Picks(), 1, now);
    expect(session.matches['eng.1:3'], [strong]);
    final restored = session.copy();
    restored.expireEvents({'eng.1:2'});
    restored.updateInputs([game(id: '2')], _Picks(), 1, now);
    expect(restored.matches, isEmpty);
    session.updateInputs([game(id: '2')], _Picks(), 1, now);
    expect(session.matches['eng.1:2'], [strong]);
  });
  test('enrichment keeps guide evidence while old-input replies are rejected',
      () {
    complete([strong]);
    final old = session.identities;
    session.updateInputs([
      game(online: [const SportsBroadcast('Sky Sports', source: 'test')])
    ], _Picks(), 1, now);
    expect(session.matches.values.single.single, same(strong));
    expect(session.checked, isEmpty);
    expect(session.apply(batch([]), old, 1, now, complete: true), false);
    expect(session.matches.values.single.single, same(strong));
  });
  test('fixture and catalogue changes invalidate old evidence', () {
    complete([strong]);
    final old = session.identities;
    session.updateInputs([game(away: 'Fulham')], _Picks(), 1, now);
    expect(session.matches, isEmpty);
    expect(session.apply(batch([strong]), old, 1, now, complete: true), false);
    complete([strong]);
    session.updateInputs([game(away: 'Fulham')], _Picks(), 2, now);
    expect(session.matches, isEmpty);
    expect(
        session.apply(batch([strong]), session.identities, 1, now,
            complete: true),
        false);
  });
  test('completed replies exclude ended programmes without recheck churn', () {
    final ended = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton vs Leeds',
            start: now.subtract(const Duration(hours: 2)),
            stop: now));
    // A worker can return a historical listing or finish after its slot ends.
    // Repeating that reply must not briefly restore stale evidence, then lose
    // completion again when the next fixture batch updates session inputs.
    for (var round = 0; round < 3; round++) {
      complete([ended, weak]);
      expect(session.matches.values.single, [weak]);
      session.updateInputs([game()], _Picks(), 1, now);
      expect(session.matches.values.single, [weak]);
      expect(session.checked, {'eng.1:one'});
    }
    complete([ended]);
    session.updateInputs([game()], _Picks(), 1, now);
    expect(session.matches.values.single, isEmpty);
    expect(session.checked, {'eng.1:one'});
  });

  test('partial ended replies never publish expired programme evidence', () {
    final ended = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton vs Leeds',
            start: now.subtract(const Duration(hours: 2)),
            stop: now.subtract(const Duration(microseconds: 1))));
    session.apply(batch([ended, strong]), session.identities, 1, now,
        complete: false);
    expect(session.matches.values.single, [strong]);
    expect(session.checked, isEmpty);
  });

  test('ended programme filtering preserves manual picks and finished games',
      () {
    final ended = EpgProgram(
        channelId: 'one',
        title: 'Everton vs Leeds',
        start: now.subtract(const Duration(hours: 2)),
        stop: now);
    final picks = _Picks()..picked = channel.id;
    session.updateInputs([game()], picks, 1, now);
    final manual =
        ChannelMatch(channel, MatchReason.pick, 1000, programme: ended);
    complete([manual]);
    session.updateInputs([game()], picks, 1, now);
    expect(session.matches.values.single, [manual]);
    final current = game();
    final finished = SportsGame(
        id: current.id,
        league: current.league,
        start: current.start,
        state: GameState.post,
        statusText: 'Final',
        home: current.home,
        away: current.away);
    session.updateInputs([finished], _Picks(), 1, now);
    final recorded =
        ChannelMatch(channel, MatchReason.guide, 500, programme: ended);
    complete([recorded]);
    session.updateInputs([finished], _Picks(), 1, now);
    expect(session.matches.values.single, [recorded]);
    expect(session.checked, {'eng.1:one'});
  });

  test('retention is bounded by programme end, not by check age', () {
    final short = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton vs Leeds',
            start: now,
            stop: now.add(const Duration(seconds: 30))));
    complete([short]);
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(seconds: 31)));
    expect(session.matches.values.single, isEmpty);
    expect(session.checked, isEmpty);
    complete([strong]);
    // A high-confidence guide match sticks past the old five-minute horizon.
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 6)));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, {'eng.1:one'});
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 7)));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, {'eng.1:one'});
    expect(session.recheckingCount, 0);
  });
  test('reused model inputs still detect pick changes and evidence expiry', () {
    final fixture = game(), picks = _Picks();
    session.updateInputs([fixture], picks, 1, now);
    complete([strong]);
    final original = session.identities;
    session.updateInputs([fixture], picks, 1, now);
    expect(session.identities, same(original));
    picks.picked = 'another-channel';
    session.updateInputs([fixture], picks, 1, now);
    expect(session.identities, isNot(original));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, isEmpty);
    picks.picked = null;
    session.updateInputs([fixture], picks, 1, now);
    complete([strong]);
    session
        .updateInputs([fixture], picks, 1, now.add(const Duration(minutes: 6)));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, {'eng.1:one'});
    session
        .updateInputs([fixture], picks, 1, now.add(const Duration(minutes: 7)));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, {'eng.1:one'});
    expect(session.recheckingCount, 0);
  });
  test(
      'trying and replacing a pick retains alternatives and rejects stale work',
      () {
    final picks = _Picks();
    final other = Channel(
        id: 'two',
        rawId: 'two',
        playlistId: 'p',
        name: 'Other feed',
        group: 'Sport',
        url: 'https://example.invalid');
    final alternative = ChannelMatch(other, MatchReason.tournament, 300);
    complete([strong, alternative]);
    final old = session.identities;
    picks.picked = 'two';
    session.updateInputs([game()], picks, 1, now);
    expect(
        session.matches.values.single.map((m) => m.channel.id), ['two', 'one']);
    expect(session.matches.values.single.first.reason, MatchReason.pick);
    expect(session.checked, isEmpty);
    expect(session.apply(batch([]), old, 1, now, complete: true), false);
    session.apply(batch([]), session.identities, 1, now, complete: false);
    expect(session.matches.values.single.length, 2);
    complete([ChannelMatch(other, MatchReason.pick, 1000), strong]);
    picks.picked = 'one';
    session.updateInputs([game()], picks, 1, now);
    expect(session.matches.values.single.first.channel.id, 'one');
    expect(
        session.matches.values.single.every(
            (m) => m.reason != MatchReason.pick || m.channel.id == 'one'),
        true);
    session.apply(batch([]), session.identities, 1, now, complete: false);
    expect(session.matches.values.single.first.channel.id, 'one');
    complete([ChannelMatch(channel, MatchReason.pick, 1000), alternative]);
    picks.picked = null;
    session.updateInputs([game()], picks, 1, now);
    expect(session.matches.values.single, [alternative]);
    complete([strong, alternative]);
    expect(session.matches.values.single, [strong, alternative]);
  });
  test('a stale check rejects partial downgrades and accepts a recheck',
      () {
    // Possible-only rows still age out on the short horizon; high-confidence
    // rows stick (see the sticky tests below), so exercise the stale path
    // with a possible match.
    complete([weak]);
    final resumed = now.add(const Duration(minutes: 6));
    session.updateInputs([game()], _Picks(), 1, resumed);
    expect(session.recheckingCount, 1);
    session.apply(batch([weak]), session.identities, 1, resumed,
        complete: false);
    expect(session.matches.values.single, [weak]);
    session.apply(batch([weak]), session.identities, 1, resumed,
        complete: true);
    expect(session.checked, {'eng.1:one'});
    expect(session.recheckingCount, 0);
    session.updateInputs(
        [game()], _Picks(), 1, resumed.add(const Duration(seconds: 40)));
    expect(session.matches.values.single, [weak]);
    session.apply(batch([]), session.identities, 1, resumed, complete: true);
    expect(session.matches.values.single, isEmpty);
  });
  test('programme end still withdraws evidence; a stale check does not', () {
    final ending = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton vs Leeds',
            start: now,
            stop: now.add(const Duration(minutes: 6, seconds: 20))));
    complete([ending]);
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 6)));
    expect(session.matches.values.single, [ending]);
    session.updateInputs([game()], _Picks(), 1,
        now.add(const Duration(minutes: 6, seconds: 21)));
    expect(session.matches.values.single, isEmpty);
    complete([strong]);
    for (final seconds in [360, 380, 400, 420, 440]) {
      session.updateInputs(
          [game()], _Picks(), 1, now.add(Duration(seconds: seconds)));
    }
    expect(session.matches.values.single, [strong]);
    // High-confidence evidence sticks: still checked, no recheck due.
    expect(session.checked, {'eng.1:one'});
    expect(session.recheckingCount, 0);
  });
  test('bursts coalesce to one running job and only the latest follow-up',
      () async {
    final work = SportsMatchWork(), gate = Completer<void>();
    final calls = <int>[];
    final first = work.request(() async {
      calls.add(0);
      await gate.future;
    });
    await Future<void>.delayed(Duration.zero);
    final futures = [first];
    for (var i = 1; i <= 1000; i++) {
      final value = i;
      futures.add(work.request(() async => calls.add(value)));
    }
    gate.complete();
    await Future.wait(futures);
    expect(calls, [0, 1000]);
    await work.request(() async => calls.add(1001));
    expect(calls.last, 1001);
  });
  test('a failed job does not poison later retries', () async {
    final work = SportsMatchWork();
    await expectLater(
        work.request(() async => throw StateError('failed')), throwsStateError);
    var completed = false;
    await work.request(() async {
      completed = true;
    });
    expect(completed, true);
  });
  test('repeated input checks keep a large completed session stable', () {
    final games = [
      for (var i = 0; i < 300; i++)
        SportsGame(
            id: 'fixture-$i',
            league: sportsLeagueById('eng.1')!,
            start: now,
            state: GameState.live,
            statusText: 'Live',
            home: game().home,
            away: game().away)
    ];
    final picks = _Picks();
    session.updateInputs(games, picks, 1, now);
    final results = {
      for (final g in games) SportsChannelPicks.eventKey(g): [strong]
    };
    session.apply(results, session.identities, 1, now, complete: true);
    final original = session.matches;
    final clock = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      session.updateInputs(games, picks, 1, now);
      session.apply(results, session.identities, 1, now, complete: false);
    }
    clock.stop();
    expect(session.matches, same(original));
    expect(session.checked, hasLength(300));
    debugPrint('300 events / 100 unchanged input + progress updates: '
        '${clock.elapsedMicroseconds}us');
  });
  test('anchors compensate removals above and leave appends alone', () {
    expect(
        sportsAnchorDelta(
            {'a': 0, 'b': 100, 'c': 200}, {'b': 0, 'c': 100}, 125, 100),
        -100);
    expect(
        sportsAnchorDelta(
            {'a': 0, 'b': 100}, {'a': 0, 'b': 100, 'c': 200}, 125, 100),
        0);
    expect(
        sportsAnchorDelta(
            {'a': 0, 'b': 100, 'c': 200}, {'a': 0, 'c': 100}, 125, 100),
        -100);
    expect(sportsAnchorDelta({'a': 0, 'b': 100}, {}, 125, 100), 0);
  });
  test('the identities revision tracks content, not the map instance', () {
    // Same evidence on a new model: the encoded identities are equal, so the
    // revision a matching signature carries must not move.
    final revision = session.identitiesRevision;
    final identities = session.identities;
    session.updateInputs([game()], _Picks(), 1, now);
    expect(session.identitiesRevision, revision,
        reason: 'Equal evidence is not a new pass');
    expect(session.identities, same(identities),
        reason: 'The map is reused for equal content');

    // New evidence has to move the revision; the map instance alone used to be
    // the whole signal, which is what a refactor could have broken quietly.
    session.updateInputs([game(away: 'Leeds United')], _Picks(), 1, now);
    expect(session.identitiesRevision, greaterThan(revision));
    expect(session.identities, isNot(same(identities)));
  });
  test('a copy keeps the identities revision its signature was saved with',
      () {
    complete([strong]);
    final copy = session.copy();
    expect(copy.identitiesRevision, session.identitiesRevision);
    expect(copy.identities, session.identities);
  });
  test('a guide delta rechecks only cards its changed channels affect', () {
    final second = Channel(
        id: 'two',
        rawId: 'two',
        playlistId: 'p',
        name: 'Second feed',
        group: 'Sport',
        url: 'https://example.invalid');
    final picked = Channel(
        id: 'pick',
        rawId: 'changed-pick',
        playlistId: 'p',
        name: 'Picked feed',
        group: 'Sport',
        url: 'https://example.invalid');
    final guideFeed = Channel(
        id: 'guide-feed',
        rawId: 'four',
        playlistId: 'p',
        name: 'Guide feed',
        group: 'Sport',
        url: 'https://example.invalid');
    final slotOne = EpgProgram(
        channelId: 'one',
        title: 'Everton vs Leeds',
        start: now,
        stop: now.add(const Duration(hours: 2)));
    final slotGuide = EpgProgram(
        channelId: 'four',
        title: 'Guide fixture',
        start: now,
        stop: now.add(const Duration(hours: 2)));
    final guideGame = SportsGame(
      id: 'guide',
      league: sportsLeagueById('eng.1')!.withGuideCard(),
      start: now,
      end: now.add(const Duration(hours: 2)),
      state: GameState.live,
      statusText: 'Live · guide',
      source: 'Channel guide',
      event: const SportsEventInfo(title: 'Guide fixture'),
      guideProgrammes: [slotGuide],
      home: const SportsTeam(
          id: '', name: 'Guide', shortName: 'Guide', abbreviation: ''),
      away: const SportsTeam(
          id: '', name: 'Guide', shortName: 'Guide', abbreviation: ''),
    );
    final games = [
      game(id: 'one', guide: [slotOne]),
      game(id: 'two'),
      game(id: 'pick'),
      guideGame,
      game(id: 'empty'),
    ];
    final picks = _EventPicks({'eng.1:pick': 'pick'});
    final s = SportsMatchSession()
      ..updateInputs(games, picks, 1, now, evidenceVersion: 1);
    final results = <String, List<ChannelMatch>>{
      'eng.1:one': [strong],
      'eng.1:two': [ChannelMatch(second, MatchReason.name, 420)],
      'eng.1:pick': [ChannelMatch(picked, MatchReason.pick, 1000)],
      'eng.1:guide': [
        ChannelMatch(guideFeed, MatchReason.guide, 500, programme: slotGuide),
      ],
      'eng.1:empty': const [],
    };
    expect(s.apply(results, s.identities, 1, now, complete: true), isTrue);
    expect(s.checked, hasLength(5));
    final secondBefore = s.matches['eng.1:two'];

    // A changed guide channel affects the card checked on it, guide-derived
    // cards and empty checks. The pick-only card and the card on an untouched
    // channel keep their completed answers and published rows.
    s.updateInputs(games, picks, 1, now,
        evidenceVersion: 2,
        changedGuideChannels: {'ONE', 'changed-pick'});
    expect(s.checked, {'eng.1:two', 'eng.1:pick'});
    expect(s.recheckingCount, 3);
    expect(s.wasCompleted('eng.1:one'), isTrue);
    expect(s.wasCompleted('eng.1:empty'), isTrue);
    expect(s.matches['eng.1:one'], [strong]);
    expect(s.matches['eng.1:two'], same(secondBefore));
    expect(s.matches['eng.1:pick']!.single.reason, MatchReason.pick);
  });
  test('a guide change without channel detail still invalidates every card',
      () {
    final other = game(id: 'two');
    final games = [game(), other];
    session.updateInputs(games, _Picks(), 1, now, evidenceVersion: 1);
    expect(
        session.apply({
          'eng.1:one': [strong],
          'eng.1:two': [ChannelMatch(channel, MatchReason.name, 420)],
        }, session.identities, 1, now, complete: true),
        isTrue);
    expect(session.checked, hasLength(2));
    session.updateInputs(games, _Picks(), 1, now, evidenceVersion: 2);
    expect(session.checked, isEmpty);
    expect(session.recheckingCount, 2);
    expect(session.wasCompleted('eng.1:one'), isTrue);
    expect(session.wasCompleted('eng.1:two'), isTrue);
    expect(session.matches, hasLength(2));

    // A later targeted delta must not promote cards that were not rechecked
    // after the full invalidation.
    session.updateInputs(games, _Picks(), 1, now,
        evidenceVersion: 3, changedGuideChannels: {'unrelated'});
    expect(session.checked, isEmpty);
    expect(session.recheckingCount, 2);
  });
  test('a targeted guide delta keeps unaffected hidden retained cards', () {
    final other = game(id: 'two');
    final games = [game(), other];
    final picks = _Picks();
    final s = SportsMatchSession()
      ..updateInputs(games, picks, 1, now, evidenceVersion: 1);
    final otherChannel = Channel(
        id: 'two',
        rawId: 'two',
        playlistId: 'p',
        name: 'Second feed',
        group: 'Sport',
        url: 'https://example.invalid');
    expect(
        s.apply({
          'eng.1:one': [strong],
          'eng.1:two': [ChannelMatch(otherChannel, MatchReason.name, 420)],
        }, s.identities, 1, now, complete: true),
        isTrue);
    // Hide the second event: its answer lives only in the retained set.
    s.updateInputs([game()], picks, 1, now, evidenceVersion: 1);
    expect(s.matches.keys, ['eng.1:one']);
    s.updateInputs(games, picks, 1, now,
        evidenceVersion: 2, changedGuideChannels: {'one'});
    expect(s.checked, {'eng.1:two'});
    expect(s.recheckingCount, 1);
    expect(s.matches.keys, containsAll(['eng.1:one', 'eng.1:two']));
    expect(s.matches['eng.1:two']!.single.reason, MatchReason.name);
  });
  test('a targeted guide delta drops an affected hidden retained card', () {
    final one = game(id: 'one'), two = game(id: 'two');
    final games = [one, two];
    final picks = _Picks();
    final s = SportsMatchSession()
      ..updateInputs(games, picks, 1, now, evidenceVersion: 1);
    final otherChannel = Channel(
        id: 'two',
        rawId: 'two',
        playlistId: 'p',
        name: 'Second feed',
        group: 'Sport',
        url: 'https://example.invalid');
    expect(
        s.apply({
          'eng.1:one': [strong],
          'eng.1:two': [ChannelMatch(otherChannel, MatchReason.name, 420)],
        }, s.identities, 1, now, complete: true),
        isTrue);
    // Hide the second event, then change its guide channel while hidden.
    s.updateInputs([one], picks, 1, now, evidenceVersion: 1);
    s.updateInputs([one], picks, 1, now,
        evidenceVersion: 2, changedGuideChannels: {'two'});
    expect(s.retainedEventCount, 0);
    expect(s.checked, {'eng.1:one'});
    // Showing it again leaves it without an answer to check.
    s.updateInputs(games, picks, 1, now, evidenceVersion: 2);
    expect(s.wasCompleted('eng.1:two'), isFalse);
    expect(s.checked, {'eng.1:one'});
  });
  test('a changed programme channel id affects its match independently of epgId',
      () {
    final programme = EpgProgram(
        channelId: 'feed-x',
        title: 'Everton vs Leeds',
        start: now,
        stop: now.add(const Duration(hours: 2)));
    final row = ChannelMatch(channel, MatchReason.guide, 500,
        programme: programme);
    final games = [game()];
    final s = SportsMatchSession()
      ..updateInputs(games, _Picks(), 1, now, evidenceVersion: 1);
    expect(
        s.apply({'eng.1:one': [row]}, s.identities, 1, now, complete: true),
        isTrue);
    s.updateInputs(games, _Picks(), 1, now,
        evidenceVersion: 2, changedGuideChannels: {'FEED-X'});
    expect(s.checked, isEmpty);
    expect(s.recheckingCount, 1);
  });
  test('high-confidence matches stick past the five-minute horizon', () {
    complete([strong]);
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 30)));
    expect(session.matches.values.single, [strong]);
    expect(session.checked, {'eng.1:one'});
    expect(session.recheckingCount, 0);
  });
  test('possible matches still age out on the short horizon', () {
    complete([weak]);
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 6)));
    expect(session.matches.values.single, [weak]);
    expect(session.checked, isEmpty);
    expect(session.recheckingCount, 1);
  });
  test('empty results are never sticky', () {
    session.apply(batch(const []), session.identities, 1, now,
        complete: true);
    session.updateInputs(
        [game()], _Picks(), 1, now.add(const Duration(minutes: 6)));
    expect(session.checked, isEmpty);
    expect(session.recheckingCount, 1);
  });
}
