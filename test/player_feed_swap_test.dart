import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/models/sports_progress.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/tv_theme.dart';
import 'package:nox_iptv/widgets/player_scores_panel.dart';

import 'live_layout_test_support.dart';

/// One live fixture, so the scores panel opens on the card being watched.
class _Scores extends SportsService {
  _Scores(this.start)
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));
  final DateTime start;

  @override
  Future<List<SportsGame>> gamesForDay(List<SportsLeague> leagues, DateTime day,
      {void Function(List<SportsGame>)? onProgress,
      bool forceRefresh = false,
      void Function(SportsWorkProgress)? onStatus}) async {
    if (leagues.isEmpty) return const [];
    return [_game];
  }

  @override
  Future<List<SportsGame>> gamesForDayWhileActive(
          List<SportsLeague> leagues, DateTime day,
          {required bool Function() shouldContinue,
          bool forceRefresh = false,
          void Function(List<SportsGame>)? onProgress,
          void Function(SportsWorkProgress)? onStatus}) =>
      gamesForDay(leagues, day,
          forceRefresh: forceRefresh,
          onProgress: onProgress,
          onStatus: onStatus);

  @override
  Future<DateTime?> nextGameStart(SportsLeague league, DateTime from) async =>
      null;
}

final _game = SportsGame(
    id: 'swap',
    league: sportsLeagueById('nhl')!,
    start: DateTime.now().subtract(const Duration(hours: 1)),
    state: GameState.live,
    statusText: 'Live',
    home: const SportsTeam(
        id: 'h0',
        name: 'Boston Bruins',
        shortName: 'Bruins',
        abbreviation: 'BOS',
        score: '2'),
    away: const SportsTeam(
        id: 'a',
        name: 'Toronto Maple Leafs',
        shortName: 'Maple Leafs',
        abbreviation: 'TOR',
        score: '1'));

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 16));
    if (!tester.binding.hasScheduledFrame) break;
  }
  await tester.pumpAndSettle();
}

Future<(StorageService, AppPreferences, LayoutPlaylist, LayoutPlayback)>
    _harness(Map<String, String> teams) async {
  SharedPreferences.setMockInitialValues({});
  final storage = StorageService();
  await storage.init();
  await storage.setSportsLeagues(['nhl']);
  await storage.setSportsChannelFilter('all');
  await storage.setSportsOnlineExtras(false);
  await storage.setSportsChannelPicks(
      jsonEncode({'events': <String, Object>{}, 'teams': teams}));
  final prefs = AppPreferences(storage);
  await prefs.init();
  prefs.isTelevision = true;
  addTearDown(prefs.dispose);
  final playlist = LayoutPlaylist(storage, CatalogDatabase());
  return (storage, prefs, playlist, LayoutPlayback(storage, playlist));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);

  Future<void> pump(WidgetTester tester, StorageService storage,
      AppPreferences prefs, LayoutPlaylist playlist,
      {required Channel watched,
      ValueChanged<Channel>? onSwapFeed,
      ValueChanged<SportsGame>? onPlay}) async {
    final start = DateTime.now();
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
        ],
        child: MaterialApp(
            theme: buildAppTheme(prefs.palette),
            home: Scaffold(
                body: PlayerScoresPanel(
                    scores: _Scores(start),
                    watchingGame: _game,
                    watchedChannel: watched,
                    onSwapFeed: onSwapFeed,
                    onClose: () {},
                    onPlay: onPlay ?? (_) {})))));
    await settle(tester);
  }

  testWidgets('the scores panel swaps the watched game between its two feeds',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (storage, prefs, playlist, _) = await _harness(
        {'nhl:h0': 'demo::Seven', 'nhl:a': 'demo::Nine'});
    final swapped = <Channel>[];
    final played = <SportsGame>[];
    await pump(tester, storage, prefs, playlist,
        watched: playlist.liveChannelById('demo::Seven')!,
        onSwapFeed: swapped.add,
        onPlay: played.add);

    // The row names both feeds, so a wrong guess has a visible way out.
    expect(find.text('Feeds'), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-chip-demo::Seven')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-chip-demo::Nine')), findsOneWidget);
    expect(find.text('OK switches'), findsOneWidget);

    // The panel opens on the card of the game being watched; OK there is the
    // swap, not another match pass.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(swapped.map((c) => c.name).toList(), ['Nine']);
    expect(played, isEmpty,
        reason: 'OK on the watched game swaps feed instead of re-matching');

    // Once the other feed is the one playing, OK swaps back.
    await pump(tester, storage, prefs, playlist,
        watched: playlist.liveChannelById('demo::Nine')!,
        onSwapFeed: swapped.add,
        onPlay: played.add);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(swapped.map((c) => c.name).toList(), ['Nine', 'Seven']);

    // The swap is session-only: a game pick would outrank the team feeds and
    // freeze this fixture's feeds for good.
    expect(SportsChannelPicks.load(storage).gamePickFor(_game), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a game with one mapped side has nothing to swap',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (storage, prefs, playlist, _) = await _harness({'nhl:h0': 'demo::Seven'});
    final swapped = <Channel>[];
    final played = <SportsGame>[];
    await pump(tester, storage, prefs, playlist,
        watched: playlist.liveChannelById('demo::Seven')!,
        onSwapFeed: swapped.add,
        onPlay: played.add);

    expect(find.text('Feeds'), findsNothing);
    expect(find.text('OK switches'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(played.single.id, 'swap', reason: 'OK still tunes the game');
    expect(swapped, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
