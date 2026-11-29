import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/models/sports_progress.dart';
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

final _now = DateTime(2026, 11, 29, 19, 30);

class _Scores extends SportsService {
  _Scores()
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));
  int calls = 0;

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
  Future<List<SportsGame>> gamesForDay(List<SportsLeague> leagues, DateTime day,
      {void Function(List<SportsGame>)? onProgress,
      bool forceRefresh = false,
      void Function(SportsWorkProgress)? onStatus}) async {
    calls++;
    return [
      SportsGame(
        id: 'restore-one',
        league: sportsLeagueById('nhl')!,
        start: _now.subtract(const Duration(minutes: 10)),
        state: GameState.live,
        statusText: 'Live',
        home: const SportsTeam(
            id: 'h',
            name: 'Boston Bruins',
            shortName: 'Bruins',
            abbreviation: 'BOS',
            score: '2'),
        away: const SportsTeam(
            id: 'a',
            name: 'Toronto Maple Leafs',
            shortName: 'Maple Leafs',
            abbreviation: 'TOR',
            score: '1'),
      )
    ];
  }
}

Widget _hub(
        StorageService storage,
        AppPreferences prefs,
        LayoutPlaylist playlist,
        LayoutPlayback playback,
        EpgService guide,
        SportsService scores) =>
    MultiProvider(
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
            home: SportsScreen(scores: scores, clock: () => _now)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final cache = await Directory.systemTemp.createTemp('iptv-restore-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cache.path,
    );
  });
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);

  testWidgets(
      'a restored board keeps its playlist-side state through a guide change',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    final storage = StorageService();
    await storage.init();
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    await storage.setSportsAddedLeagues(['nhl']);
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = LayoutEpg(storage);
    final scores = _Scores();
    addTearDown(() {
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester
            .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<void> mount() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester
          .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
      await tester.pump();
      await flush();
    }

    final cards = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('card-nhl:'));
    await mount();
    expect(cards, findsWidgets, reason: 'The first visit loads the day');
    final indexed = playlist.catalogueLoads;
    expect(indexed, greaterThan(0),
        reason: 'The first visit indexes the channel catalogue');

    // Same guide: the snapshot is reused outright.
    await mount();
    expect(playlist.catalogueLoads, indexed,
        reason: 'A restore with the same guide re-indexes nothing');
    expect(cards, findsWidgets);

    // A guide refresh costs the guide-derived events, not the channel index.
    guide.notifyListeners();
    await mount();
    expect(cards, findsWidgets, reason: 'The restored board still fills');
    expect(playlist.catalogueLoads, indexed,
        reason:
            'Restored playlist-side state must survive a guide change: the '
            'channel catalogue was not reloaded (${playlist.catalogueLoads} '
            'catalogue loads)');
    expect(scores.calls, greaterThanOrEqualTo(3));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });
}
