import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/screens/sports_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/utils/tv_theme.dart';

import 'live_layout_test_support.dart';

/// Both teams mapped to their own feed: opening the game asks which one to
/// watch once, instead of silently playing the home team's channel.
class _FeedScores extends LayoutHeldScores {
  _FeedScores(this.fixture);
  final SportsGame fixture;

  @override
  Future<void> firstBatch() async {
    batch = [fixture];
    publish?.call(batch);
  }
}

final _game = SportsGame(
    id: 'feed',
    league: sportsLeagueById('nhl')!,
    start: DateTime.now().subtract(const Duration(hours: 1)),
    state: GameState.live,
    statusText: 'Live',
    home: const SportsTeam(
        id: 'h0',
        name: 'Boston Bruins',
        shortName: 'Bruins',
        abbreviation: 'BOS'),
    away: const SportsTeam(
        id: 'a',
        name: 'Toronto Maple Leafs',
        shortName: 'Maple Leafs',
        abbreviation: 'TOR'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final cache = await Directory.systemTemp.createTemp('iptv-feed-choice-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cache.path,
    );
  });

  late StorageService storage;

  Future<LayoutPlayback> pump(WidgetTester tester,
      Map<String, String> teams) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    storage = StorageService();
    await storage.init();
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    await storage.setSportsChannelPicks(
        jsonEncode({'events': <String, Object>{}, 'teams': teams}));
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = LayoutEpg(storage);
    final scores = _FeedScores(_game);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider<PlaybackService>.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: guide),
        ],
        child: MaterialApp(
            theme: buildAppTheme(prefs.palette),
            navigatorObservers: [appRouteObserver],
            home: SportsScreen(scores: scores, clock: () => scores.start))));
    await tester.pump();
    await scores.firstBatch();
    scores.done.complete(scores.batch);
    await settleSports(tester);
    return playback;
  }

  /// Drop the board and let the background matcher's timeout timers run out,
  /// so the widget test ends with none pending.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 3));
  }

  Future<void> tapCard(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('card-nhl:feed')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('both mapped teams ask which feed, then remember the answer',
      (tester) async {
    final playback = await pump(tester, {
      'nhl:h0': 'demo::Seven',
      'nhl:a': 'demo::Nine',
    });

    await tapCard(tester);
    expect(find.text('Which feed?'), findsOneWidget);
    expect(find.text('Boston Bruins'), findsWidgets);
    expect(find.text('Toronto Maple Leafs'), findsWidgets);
    expect(playback.played, isEmpty,
        reason: 'the home feed must not play while the question is open');

    await tester.tap(find.byKey(const ValueKey('feed-choice-away')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(playback.currentChannel?.name, 'Nine');

    // The answer is remembered for the session, and it is not a pick: a pick
    // would outrank team feeds and freeze the in-play swap for this game.
    expect(SportsChannelPicks.load(storage).gamePickFor(_game), isNull);
    await playback.stop();
    await tester.pump();
    await tapCard(tester);
    expect(find.text('Which feed?'), findsNothing);
    expect(playback.currentChannel?.name, 'Nine');
    await finish(tester);
  });

  testWidgets('the hold menu lists both mapped feeds and switches between them',
      (tester) async {
    final playback = await pump(tester, {
      'nhl:h0': 'demo::Seven',
      'nhl:a': 'demo::Nine',
    });

    // The card opens its menu on a hold longer than a plain long press.
    final gesture = await tester
        .startGesture(tester.getCenter(find.byKey(const ValueKey('card-nhl:feed'))));
    await tester.pump(const Duration(milliseconds: 700));
    await gesture.up();
    await settleSports(tester);
    expect(find.byKey(const ValueKey('game-channel:demo::Seven')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('game-channel:demo::Nine')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('game-channel:demo::Nine')));
    await tester.pumpAndSettle();
    expect(playback.currentChannel?.name, 'Nine');
    expect(SportsChannelPicks.load(storage).gamePickFor(_game), isNull,
        reason: 'choosing a mapped feed must not become a pick');
    await finish(tester);
  });

  testWidgets('two mapped feeds say so until the answer is given',
      (tester) async {
    final playback = await pump(tester, {
      'nhl:h0': 'demo::Seven',
      'nhl:a': 'demo::Nine',
    });

    // Nothing is decided yet, so the card may not name the home feed as if it
    // were the answer.
    expect(find.text('Two feeds · Choose'), findsWidgets);
    expect(find.text('Watch · Seven'), findsNothing);

    // Tapping focuses the game, which is what puts it in the hero; the hero
    // must ask too rather than naming the home feed.
    await tapCard(tester);
    expect(find.text('Which feed?'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('sports-channel-box')),
            matching: find.text('Two feeds · Choose')),
        findsOneWidget,
        reason: 'the hero must ask too, not show the home feed');
    await tester.tap(find.byKey(const ValueKey('feed-choice-away')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(playback.currentChannel?.name, 'Nine');
    expect(find.text('Two feeds · Choose'), findsNothing);
    // The card names the feed that is playing, not the home team's mapping.
    expect(find.text('Team channel · Nine'), findsWidgets);
    await finish(tester);
  });

  testWidgets('one mapped side plays without asking', (tester) async {
    final playback = await pump(tester, {'nhl:h0': 'demo::Seven'});

    await tapCard(tester);
    expect(find.text('Which feed?'), findsNothing);
    expect(playback.currentChannel?.name, 'Seven');
    await finish(tester);
  });

  testWidgets('a channel carrying both sides is not a choice', (tester) async {
    final playback = await pump(tester, {
      'nhl:h0': 'demo::Seven',
      'nhl:a': 'demo::Seven',
    });

    await tapCard(tester);
    expect(find.text('Which feed?'), findsNothing);
    expect(playback.currentChannel?.name, 'Seven');
    await finish(tester);
  });
}
