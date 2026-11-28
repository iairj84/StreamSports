import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/sports_browse_cache.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/sports_match_session.dart';

class Picks implements SportsMatchPicks {
  String? picked;
  @override
  String? channelIdFor(SportsGame game) => picked;
}

void main() {
  final now = DateTime.utc(2026, 10, 26, 10);
  final channel = Channel(
      id: 'one',
      rawId: 'one',
      playlistId: 'p',
      name: 'Event feed',
      group: 'Sports',
      url: 'https://example.invalid');
  SportsGame game(
          {String id = 'one',
          String away = 'Leeds',
          List<SportsBroadcast> online = const [],
          DateTime? start,
          GameState state = GameState.live}) =>
      SportsGame(
          id: id,
          league: sportsLeagueById('eng.1')!,
          start: start ?? now,
          state: state,
          statusText: 'Live',
          onlineBroadcasts: online,
          home: const SportsTeam(
              id: 'h',
              name: 'Everton',
              shortName: 'Everton',
              abbreviation: 'EVE'),
          away: SportsTeam(
              id: 'a', name: away, shortName: away, abbreviation: 'LEE'));
  late SportsBrowseCache cache;
  late SportsMatchSession session;
  late Picks picks;
  setUp(() {
    cache = SportsBrowseCache();
    picks = Picks();
    session = SportsMatchSession();
    session.updateInputs([game()], picks, 1, now);
    session.apply({
      'eng.1:one': [
        ChannelMatch(channel, MatchReason.guide, 500,
            programme: EpgProgram(
                channelId: 'one',
                title: 'Everton v Leeds',
                start: now,
                stop: now.add(const Duration(minutes: 2))))
      ]
    }, session.identities, 1, now, complete: true);
    cache.save('today', session, [], 'signature', now, games: [game()]);
  });
  test('restores completed results without sharing mutable route state', () {
    final restored = cache.read('today', now)!.restoreSession(at: now);
    restored.updateInputs([game()], picks, 1, now);
    expect(restored.checked, {'eng.1:one'});
    expect(restored.matches, same(session.matches));
    restored
        .apply({'eng.1:one': []}, restored.identities, 1, now, complete: true);
    expect(session.matches.values.single, hasLength(1));
    expect(
        cache.read('today', now)!.restoreSession(at: now).matches.values.single,
        hasLength(1));
  });
  test('a narrowed day snapshot restores matches from earlier filter scopes',
      () {
    session.updateInputs([], picks, 1, now);
    cache.save('today', session, [], null, now, games: []);
    final restored = cache.read('today', now)!.restoreSession(at: now);
    restored.updateInputs([game()], picks, 1, now);
    expect(restored.matches['eng.1:one'], hasLength(1));
    expect(restored.checked, {'eng.1:one'});
    final hidden = cache.read('today', now)!.restoreSession(at: now);
    hidden.discardHiddenResults();
    hidden.updateInputs([game()], picks, 1, now);
    expect(hidden.matches, isEmpty);
    final again = cache.read('today', now)!.restoreSession(at: now);
    again.updateInputs([game()], picks, 1, now);
    expect(again.matches['eng.1:one'], hasLength(1));
  });
  test(
      'programme end, fixture and catalogue changes cannot revive old evidence',
      () {
    for (var change = 0; change < 3; change++) {
      final restored = cache.read('today', now)!.restoreSession(at: now);
      restored.updateInputs(
          [game(away: change == 1 ? 'Fulham' : 'Leeds')],
          picks,
          change == 2 ? 2 : 1,
          change == 0 ? now.add(const Duration(minutes: 2)) : now);
      expect(restored.matches.values.expand((m) => m), isEmpty);
      expect(restored.checked, isEmpty);
    }
  });
  test(
      'manual pick changes invalidate completion without dropping alternatives',
      () {
    final restored = cache.read('today', now)!.restoreSession(at: now);
    picks.picked = 'different';
    restored.updateInputs([game()], picks, 1, now);
    expect(restored.checked, isEmpty);
    expect(restored.matches.values.single, hasLength(1));
  });
  test(
      'bounded age, clock rollback, scope and memory pressure invalidate snapshots',
      () {
    expect(cache.read('different-guide-or-playlist', now), isNull);
    expect(cache.read('today', now.add(SportsBrowseCache.retention)), isNull);
    cache.save('today', session, [], 'signature', now, games: [game()]);
    expect(
        cache.read('today', now.subtract(const Duration(seconds: 1))), isNull);
    for (var i = 0; i < 6; i++) {
      cache.save(i, session, [], 's', now, games: [game()]);
    }
    expect(cache.read(1, now), isNull);
    expect(cache.read(2, now), isNotNull,
        reason: 'Four boards survive their sibling scopes');
    expect(cache.read(5, now), isNotNull);
    cache.didHaveMemoryPressure();
    expect(cache.read(2, now), isNull);
  });
  test('partial results survive a route change without becoming completed', () {
    final partial = SportsMatchSession()..updateInputs([game()], picks, 1, now);
    partial.apply(session.matches, partial.identities, 1, now, complete: false);
    cache.save('partial', partial, [game()], null, now, games: [game()]);
    final restored = cache.read('partial', now)!.restoreSession(at: now);
    restored.updateInputs([game()], picks, 1, now);
    expect(restored.matches.values.single, hasLength(1));
    expect(restored.checked, isEmpty);
    expect(cache.read('partial', now)!.guideGames, hasLength(1));
    expect(cache.read('partial', now)!.signature, isNull);
  });
  test('a snapshot keeps the guide version it was matched against', () {
    cache.save('guided', session, [], 's', now,
        games: [game()], guideVersion: ('rev', 3));
    expect(cache.read('guided', now)!.guideVersion, ('rev', 3));
    cache.save('unguided', session, [], 's', now, games: [game()]);
    expect(cache.read('unguided', now)!.guideVersion, isNull);
  });

  test('a visit before the evidence moves reuses the board unchecked', () {
    final long = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton v Leeds',
            start: now,
            stop: now.add(const Duration(minutes: 30))));
    // Hours from kick-off: the check is not due again for half an hour.
    final far = game(
        start: now.add(const Duration(hours: 3)), state: GameState.pre);
    final live = SportsMatchSession()..updateInputs([far], picks, 1, now);
    live.apply({
      'eng.1:one': [long]
    }, live.identities, 1, now, complete: true);
    cache.save('long', live, [], 'signature', now, games: [far]);
    final at = now.add(const Duration(minutes: 20));
    final restored = cache.read('long', at)!.restoreSession(at: at);
    restored.updateInputs([far], picks, 1, at);
    SportsMatchSession restoreAgain(DateTime when) {
      final again = cache.read('long', when)!.restoreSession(at: when);
      again.updateInputs([far], picks, 1, when);
      return again;
    }
    expect(restored.matches['eng.1:one'], [long]);
    // Twenty minutes is not evidence of anything: the programme still runs, so
    // the check stands and the board is reused without a background pass.
    expect(restored.checked, {'eng.1:one'});
    expect(restored.recheckingCount, 0);
    // The programme stopping is what ends the check, not the clock.
    final afterStop = now.add(const Duration(minutes: 31));
    // Expired evidence is dropped, not merely queued: the card cannot offer a
    // channel showing something else.
    expect(restoreAgain(afterStop).checked, isEmpty);
  });
  test('a fixture whose programme has not started is reused, then rechecked '
      'when it ends', () {
    final upcoming = ChannelMatch(channel, MatchReason.guide, 500,
        programme: EpgProgram(
            channelId: 'one',
            title: 'Everton v Leeds',
            start: now.add(const Duration(minutes: 10)),
            stop: now.add(const Duration(minutes: 40))));
    final far = game(
        start: now.add(const Duration(hours: 3)), state: GameState.pre);
    final live = SportsMatchSession()..updateInputs([far], picks, 1, now);
    live.apply({
      'eng.1:one': [upcoming]
    }, live.identities, 1, now, complete: true);
    cache.save('upcoming', live, [], 'signature', now, games: [far]);
    SportsMatchSession restoreAt(DateTime at) {
      final restored = cache.read('upcoming', at)!.restoreSession(at: at);
      restored.updateInputs([far], picks, 1, at);
      return restored;
    }

    // Before kick-off nothing has moved, so age alone must not recheck it.
    final early = restoreAt(now.add(const Duration(minutes: 5)));
    expect(early.matches['eng.1:one'], [upcoming]);
    expect(early.recheckingCount, 0);
    // Once the programme is over, the evidence is no longer current.
    final later = restoreAt(now.add(const Duration(minutes: 45)));
    expect(later.checked, isEmpty);
  });

  test('online boundary expires its event without discarding the snapshot', () {
    cache.save('online', session, [], 's', now,
        games: [
          game(online: [
            SportsBroadcast('Sky',
                source: 'listing',
                expiresAt: now.add(const Duration(seconds: 10)))
          ])
        ]);
    expect(
        cache.read('online', now.add(const Duration(seconds: 9))), isNotNull);
    final at = now.add(const Duration(seconds: 10));
    final restored = cache.read('online', at)!.restoreSession(at: at);
    expect(restored.matches, isEmpty);
    expect(restored.checked, isEmpty);
    expect(
        cache.read('today', at)!.restoreSession(at: at).checked, {'eng.1:one'});
  });
  test('one fixture boundary preserves other matches in the same snapshot', () {
    final expiring = game(online: [
      SportsBroadcast('Sky',
          source: 'listing', expiresAt: now.add(const Duration(seconds: 10)))
    ]);
    final other = game(id: 'two', away: 'Fulham');
    final both = SportsMatchSession()
      ..updateInputs([expiring, other], picks, 1, now);
    both.apply({
      'eng.1:one': session.matches['eng.1:one']!,
      'eng.1:two': session.matches['eng.1:one']!
    }, both.identities, 1, now, complete: true);
    cache.save('both', both, [], 's', now, games: [expiring, other]);
    final at = now.add(const Duration(seconds: 10));
    final restored = cache.read('both', at)!.restoreSession(at: at);
    expect(restored.checked, {'eng.1:two'});
    expect(restored.matches.keys, ['eng.1:two']);
    expect(
        cache.read('both', now)!.restoreSession(at: now).checked, hasLength(2));
  });
}
