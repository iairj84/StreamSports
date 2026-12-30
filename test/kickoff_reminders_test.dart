import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/kickoff_reminders.dart';
import 'package:nox_iptv/services/sports_follows.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
  });

  Future<void> followEagles() =>
      SportsFollows.load(storage).follow('nfl', 'phi', name: 'Eagles');

  SportsGame nflGame({
    required String id,
    required DateTime start,
    String homeId = 'dal',
    String awayId = 'phi',
    String awayName = 'Eagles',
    GameState state = GameState.pre,
    String status = '7:10 PM',
  }) =>
      SportsGame(
        id: id,
        league: sportsLeagueById('nfl')!,
        start: start,
        state: state,
        statusText: status,
        home: SportsTeam(
            id: homeId,
            name: 'Cowboys',
            shortName: 'Cowboys',
            abbreviation: 'DAL'),
        away: SportsTeam(
            id: awayId,
            name: awayName,
            shortName: awayName,
            abbreviation: 'OPP'),
      );

  final channel = Channel(
      id: 'c1',
      rawId: 'c1',
      playlistId: 'p',
      name: 'ESPN',
      group: 'Sports',
      url: 'http://example.test/c1');

  test('selectUpcoming keeps followed teams inside the ten-minute window',
      () async {
    await followEagles();
    final follows = SportsFollows.load(storage);
    final now = DateTime(2026, 12, 30, 19, 0);
    final games = [
      nflGame(id: 'in', start: now.add(const Duration(minutes: 5))),
      nflGame(id: 'edge', start: now.add(const Duration(minutes: 10))),
      nflGame(id: 'far', start: now.add(const Duration(minutes: 11))),
      nflGame(id: 'started', start: now.subtract(const Duration(seconds: 1))),
      nflGame(
          id: 'live',
          start: now.add(const Duration(minutes: 6)),
          state: GameState.live),
      nflGame(
          id: 'final',
          start: now.add(const Duration(minutes: 7)),
          state: GameState.post),
      nflGame(
          id: 'other',
          start: now.add(const Duration(minutes: 5)),
          homeId: 'wsh',
          awayId: 'nyg',
          awayName: 'Giants'),
      nflGame(
          id: 'postponed',
          start: now.add(const Duration(minutes: 8)),
          status: 'Postponed'),
    ];

    final picked = KickoffReminders.selectUpcoming(games,
        now: now, involves: follows.involves);

    expect(picked.map((game) => game.id), ['in', 'edge']);
  });

  test('refresh loads followed leagues and caches the resolved channel',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 19, 0);
    final upcoming =
        nflGame(id: 'g1', start: now.add(const Duration(minutes: 5)));
    final requestedLeagues = <List<String>>[];
    final requestedDays = <DateTime>[];
    var lookups = 0;
    final reminders = KickoffReminders(
      loadDay: (leagues, day) async {
        requestedLeagues.add([for (final league in leagues) league.id]);
        requestedDays.add(day);
        return [upcoming];
      },
      findChannel: (game) async {
        lookups++;
        return game.id == 'g1' ? channel : null;
      },
    );

    await reminders.refresh(storage: storage, now: now);

    expect(requestedLeagues, [
      ['nfl']
    ]);
    expect(requestedDays, [DateTime(2026, 12, 30)]);
    expect(reminders.active, hasLength(1));
    expect(reminders.active.single.game.id, 'g1');
    expect(reminders.active.single.channel?.id, 'c1');

    await reminders.refresh(
        storage: storage, now: now.add(const Duration(seconds: 30)));
    expect(lookups, 1);
    expect(reminders.active.single.channel?.id, 'c1');
  });

  test('checks tomorrow when the ten-minute window crosses midnight',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 23, 58);
    final late = nflGame(id: 'late', start: DateTime(2026, 12, 31, 0, 5));
    final requestedDays = <DateTime>[];
    final reminders = KickoffReminders(
      loadDay: (leagues, day) async {
        requestedDays.add(day);
        return day.day == 31 ? [late] : const <SportsGame>[];
      },
      findChannel: (_) async => null,
    );

    await reminders.refresh(storage: storage, now: now);

    expect(requestedDays, [DateTime(2026, 12, 30), DateTime(2026, 12, 31)]);
    expect(reminders.active.single.game.id, 'late');
    expect(reminders.active.single.channel, isNull);
  });

  test('dismiss hides one game for the session and advances to the next',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 19, 0);
    final first = nflGame(id: 'a', start: now.add(const Duration(minutes: 3)));
    final second = nflGame(id: 'b', start: now.add(const Duration(minutes: 8)));
    final reminders = KickoffReminders(
      loadDay: (_, __) async => [second, first],
      findChannel: (_) async => null,
    );

    await reminders.refresh(storage: storage, now: now);
    expect(reminders.active.map((reminder) => reminder.game.id), ['a', 'b']);

    reminders.dismiss(reminders.active.first);
    expect(reminders.active.map((reminder) => reminder.game.id), ['b']);

    await reminders.refresh(storage: storage, now: now);
    expect(reminders.active.map((reminder) => reminder.game.id), ['b']);
  });

  test('no followed teams, hidden hub, and setting off publish nothing',
      () async {
    var loads = 0;
    final reminders = KickoffReminders(
      loadDay: (_, __) async {
        loads++;
        return const <SportsGame>[];
      },
      findChannel: (_) async => null,
    );
    final now = DateTime(2026, 12, 30, 19, 0);

    await reminders.refresh(storage: storage, now: now);
    expect(loads, 0);
    expect(reminders.active, isEmpty);

    await followEagles();
    await reminders.refresh(storage: storage, now: now);
    expect(loads, 1);

    await storage.setHideSports(true);
    await reminders.refresh(storage: storage, now: now);
    expect(loads, 1);
    expect(reminders.active, isEmpty);

    await storage.setHideSports(false);
    await storage.setSportsKickoffReminders(false);
    await reminders.refresh(storage: storage, now: now);
    expect(loads, 1);
    expect(reminders.active, isEmpty);
  });

  test('a missing channel is not cached and is retried on the next poll',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 19, 0);
    final upcoming =
        nflGame(id: 'g1', start: now.add(const Duration(minutes: 4)));
    var calls = 0;
    final reminders = KickoffReminders(
      loadDay: (_, __) async => [upcoming],
      findChannel: (_) async => ++calls == 1 ? null : channel,
    );

    await reminders.refresh(storage: storage, now: now);
    expect(reminders.active.single.channel, isNull);

    await reminders.refresh(storage: storage, now: now);
    expect(calls, 2);
    expect(reminders.active.single.channel?.id, 'c1');
  });

  test('dismissing during a later channel lookup does not bring it back',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 19, 0);
    final upcoming =
        nflGame(id: 'g1', start: now.add(const Duration(minutes: 5)));
    final lookup = Completer<Channel?>();
    final lookupStarted = Completer<void>();
    var calls = 0;
    final reminders = KickoffReminders(
      loadDay: (_, __) async => [upcoming],
      findChannel: (_) {
        calls++;
        if (calls == 1) return Future<Channel?>.value(null);
        lookupStarted.complete();
        return lookup.future;
      },
    );

    await reminders.refresh(storage: storage, now: now);
    expect(reminders.active.single.game.id, 'g1');

    final second = reminders.refresh(storage: storage, now: now);
    await lookupStarted.future;
    reminders.dismiss(reminders.active.single);
    expect(reminders.active, isEmpty);

    lookup.complete(channel);
    await second;
    expect(reminders.active, isEmpty);
  });

  test('a channel lookup failure still reminds and retries next poll',
      () async {
    await followEagles();
    final now = DateTime(2026, 12, 30, 19, 0);
    final upcoming =
        nflGame(id: 'g1', start: now.add(const Duration(minutes: 4)));
    var calls = 0;
    final reminders = KickoffReminders(
      loadDay: (_, __) async => [upcoming],
      findChannel: (_) async {
        calls++;
        if (calls == 1) throw StateError('matcher not ready');
        return channel;
      },
    );

    await reminders.refresh(storage: storage, now: now);
    expect(reminders.active.single.game.id, 'g1');
    expect(reminders.active.single.channel, isNull);

    await reminders.refresh(storage: storage, now: now);
    expect(calls, 2);
    expect(reminders.active.single.channel?.id, 'c1');
  });
}
