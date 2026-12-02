import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:nox_iptv/models/epg_program.dart';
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

/// A feed that answers immediately: the point of this test is the guide, not
/// the score request.
class _ReadyScores extends SportsService {
  _ReadyScores(this.game)
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));

  final SportsGame game;

  @override
  Future<List<SportsGame>> gamesForDayWhileActive(
          List<SportsLeague> leagues, DateTime day,
          {required bool Function() shouldContinue,
          bool forceRefresh = false,
          void Function(List<SportsGame>)? onProgress,
          void Function(SportsWorkProgress)? onStatus}) =>
      Future.value([game]);

  @override
  Future<List<SportsGame>> gamesForDay(List<SportsLeague> leagues, DateTime day,
          {void Function(List<SportsGame>)? onProgress,
          bool forceRefresh = false,
          void Function(SportsWorkProgress)? onStatus}) =>
      Future.value([game]);
}

/// A guide whose startup cache load has not finished yet, the way a cold open
/// reaches the Sports hub before `EpgService.init` publishes its revision.
class _PendingInitEpg extends LayoutEpg {
  _PendingInitEpg(super.storage);

  final ready = Completer<void>();

  @override
  Future<void> get initialCacheReady => ready.future;
}

/// A cold open where the all-channel preload never finishes *and* the store
/// holds the sports slice back, the way a big guide insert can on a slow box.
class _StalledSliceEpg extends _PendingInitEpg {
  _StalledSliceEpg(super.storage);

  final slice = Completer<Map<String, List<EpgProgram>>>();

  @override
  Future<Map<String, List<EpgProgram>>> sportsGuideSlice(
          Iterable<String> channelIds) =>
      slice.future;
}

SportsGame _liveGame() => SportsGame(
      id: 'one',
      league: sportsLeagueById('nhl')!,
      start: _now.subtract(const Duration(minutes: 10)),
      state: GameState.live,
      statusText: 'Live',
      home: const SportsTeam(
          id: 'h',
          name: 'Boston Bruins',
          shortName: 'Bruins',
          abbreviation: 'BOS',
          score: '1'),
      away: const SportsTeam(
          id: 'a',
          name: 'Toronto Maple Leafs',
          shortName: 'Maple Leafs',
          abbreviation: 'TOR',
          score: '0'),
    );

String _status(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('sports-load-status'))).data ??
    '';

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
    final cache = await Directory.systemTemp.createTemp('iptv-startup-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cache.path,
    );
  });
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);

  testWidgets('the first match waits for the guide cache', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    final storage = StorageService();
    await storage.init();
    await storage.setSportsAddedLeagues(['nhl']);
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = _PendingInitEpg(storage);
    addTearDown(() {
      if (!guide.ready.isCompleted) guide.ready.complete();
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    final scores = _ReadyScores(_liveGame());
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    await flush();
    final cards = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('card-nhl:'));
    expect(cards, findsWidgets,
        reason: 'Scores do not wait for the guide to finish loading');
    final passes = SportsChannelMatcher.shared(guide).dayPasses;
    expect(passes, 0,
        reason: 'A pass started before EpgService.init only runs again when its '
            'revision lands, which is the second pass being removed');

    // The startup cache load publishes its revision now, once.
    guide.ready.complete();
    await flush();
    expect(SportsChannelMatcher.shared(guide).dayPasses, greaterThan(passes),
        reason: 'The pass the gate held back runs against the loaded guide');
    expect(_status(tester), contains('Channels: checked'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });

  testWidgets('a preload that never finishes cannot hold the first pass',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    final storage = StorageService();
    await storage.init();
    await storage.setSportsAddedLeagues(['nhl']);
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = _PendingInitEpg(storage);
    addTearDown(() {
      if (!guide.ready.isCompleted) guide.ready.complete();
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    final scores = _ReadyScores(_liveGame());
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    await flush();
    expect(SportsChannelMatcher.shared(guide).dayPasses, 0,
        reason: 'The bounded wait has not elapsed yet');

    // The preload never finishes. The pass starts anyway and matches its own
    // store slice, so a slow box stops sitting on "Waiting for channel check".
    await tester.pump(const Duration(seconds: 3));
    await flush();
    expect(SportsChannelMatcher.shared(guide).dayPasses, greaterThan(0),
        reason: 'The pass waits a bounded time for the all-channel preload');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });

  testWidgets('a timed-out guide slice cannot complete a check with no channels',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    final storage = StorageService();
    await storage.init();
    await storage.setSportsAddedLeagues(['nhl']);
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = LayoutPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = _StalledSliceEpg(storage);
    addTearDown(() {
      if (!guide.ready.isCompleted) guide.ready.complete();
      if (!guide.slice.isCompleted) guide.slice.complete(const {});
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    final scores = _ReadyScores(_liveGame());
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    await flush();
    await tester.pump(const Duration(seconds: 3));
    await flush();
    // The store never answers, so the slice read gives up after its own bound.
    await tester.pump(const Duration(seconds: 10));
    await flush();
    await flush();

    expect(_status(tester), isNot(contains('Channels: checked')),
        reason: 'A pass that never read the guide cannot report a finished '
            'check; status was "${_status(tester)}"');
    expect(_status(tester), contains('Channels: not all checked'),
        reason: 'The events are left unchecked for the next trigger');
    expect(find.text('Waiting for channel check'), findsWidgets,
        reason: 'Cards stay pending instead of showing a no-channel verdict');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });
}
