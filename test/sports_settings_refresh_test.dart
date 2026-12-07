import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/screens/sports_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/sports_standings_service.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/utils/tv_theme.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'live_layout_test_support.dart';
import 'sports_standings_service_test.dart' as standings_fixture;

/// Settings > Sports is a second door to the hub's configuration, and on a
/// phone it opens over the hub itself. These cases pin what the hub does when
/// that door closes: it re-reads the display prefs, and it leaves when the hub
/// was switched off underneath it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final cache =
        await Directory.systemTemp.createTemp('iptv-sports-settings-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cache.path,
    );
  });

  late StorageService storage;
  late AppPreferences prefs;

  Future<NavigatorState> openHub(WidgetTester tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    storage = StorageService();
    await storage.init();
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = LayoutEpg(storage), scores = LayoutInlineScores();
    final standings = SportsStandingsService(
        client: MockClient((_) async =>
            http.Response(standings_fixture.table(teams: 8), 200)));
    addTearDown(() {
      prefs.dispose();
      playlist.dispose();
      guide.dispose();
    });
    await tester.pumpWidget(MultiProvider(providers: [
      Provider.value(value: storage),
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider<PlaybackService>.value(value: playback),
      ChangeNotifierProvider<EpgService>.value(value: guide),
    ], child: MaterialApp(
        theme: buildAppTheme(prefs.palette),
        navigatorObservers: [appRouteObserver],
        home: const Scaffold(body: Text('root')))));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => SportsScreen(
            scores: scores,
            standings: standings,
            clock: () => scores.start))));
    await settleSports(tester);
    return navigator;
  }

  /// Covers the hub the way Settings does on a phone, leaving it subscribed
  /// and covered while [change] runs.
  Future<void> coverAnd(
      WidgetTester tester, NavigatorState navigator,
      {required Future<void> Function() change}) async {
    unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('covered')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await change();
    navigator.pop();
    await settleSports(tester);
  }

  testWidgets('the hub leaves when Settings hid it underneath', (tester) async {
    final navigator = await openHub(tester);
    expect(find.byType(SportsScreen), findsOneWidget);

    await coverAnd(tester, navigator,
        change: () async => prefs.setHideSports(true));

    expect(find.byType(SportsScreen), findsNothing);
    expect(find.text('root'), findsOneWidget);
    await _drainMatcher(tester);
  });

  testWidgets('a display pref changed while backgrounded reaches the hub',
      (tester) async {
    await openHub(tester);

    // Phone settings flip scores on the box with no route pushed over it.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await storage.setSportsHideScores(true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleSports(tester);

    await tester.tap(find.byTooltip('Sports options'));
    await settleSports(tester);
    expect(find.text('Show scores'), findsOneWidget);
    await _drainMatcher(tester);
  });

  testWidgets('a display pref changed underneath reaches the hub',
      (tester) async {
    final navigator = await openHub(tester);

    await coverAnd(tester, navigator,
        change: () => storage.setSportsHideScores(true));

    // The hub's own sheet reads its state, not storage: "Show scores" here
    // means the re-read happened.
    await tester.tap(find.byTooltip('Sports options'));
    await settleSports(tester);
    expect(find.text('Show scores'), findsOneWidget);
    await _drainMatcher(tester);
  });
}

/// The shared matcher keeps its channel index warm behind a 20-minute idle
/// timer, and the framework checks for pending timers before tearDowns run.
/// Stopping it here is the only way to end a hub test cleanly.
Future<void> _drainMatcher(WidgetTester tester) async {
  SportsChannelMatcher.disposeShared();
  await tester.pump(const Duration(seconds: 1));
}
