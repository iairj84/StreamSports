import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/models/sports_progress.dart';
import 'package:nox_iptv/screens/sports_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/sports_browse_cache.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/sports_match_session.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/utils/tv_theme.dart';

import 'live_layout_test_support.dart';

final _now = DateTime(2026, 11, 29, 19, 30);
final _guideTime = DateTime(2026, 11, 29, 19, 0);

class _Picks implements SportsMatchPicks {
  @override
  String? channelIdFor(SportsGame game) => null;
}

class _DiskPlaylist extends LayoutPlaylist {
  _DiskPlaylist(super.storage, super.db);

  @override
  Channel? liveChannelById(String id) =>
      fixtureChannels.where((c) => c.id == id).firstOrNull;
}

class _Scores extends SportsService {
  _Scores(this.games)
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));
  final List<SportsGame> games;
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
    return games;
  }
}

class _PendingInitEpg extends LayoutEpg {
  _PendingInitEpg(super.storage);

  final ready = Completer<void>();

  @override
  Future<void> get initialCacheReady => ready.future;
}

SportsGame _fixture() => SportsGame(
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
    );

SportsGame _guideGame() => SportsGame(
      id: 'guide-restore',
      league: sportsLeagueById('nhl')!.withGuideCard(),
      start: _now,
      end: _now.add(const Duration(hours: 2)),
      state: GameState.live,
      statusText: 'Live · guide',
      source: 'Channel guide',
      home: const SportsTeam(
          id: '', name: 'Guide title', shortName: 'Guide title', abbreviation: ''),
      away: const SportsTeam(
          id: '', name: 'Guide title', shortName: 'Guide title', abbreviation: ''),
      event: const SportsEventInfo(
          title: 'Ice Hockey: Boston Bruins vs Toronto Maple Leafs'),
      guideProgrammes: [
        EpgProgram(
            channelId: 'demo::Fox Sports',
            title: 'Ice Hockey: Boston Bruins vs Toronto Maple Leafs',
            start: _now.subtract(const Duration(minutes: 10)),
            stop: _now.add(const Duration(hours: 2))),
      ],
    );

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

String _status(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('sports-load-status'))).data ??
    '';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cacheDir;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    cacheDir = await Directory.systemTemp.createTemp('iptv-board-restore-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cacheDir.path,
    );
  });
  tearDownAll(() async {
    if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
  });
  var testCount = 0;
  late String boardPath;
  setUp(() async {
    testCount++;
    boardPath =
        '${cacheDir.path}${Platform.pathSeparator}board-$testCount.json';
    SportsBrowseCache.shared
      ..disableDisk()
      ..forgetMemory()
      ..enableDisk(path: boardPath);
  });
  tearDown(() async {
    SportsBrowseCache.shared
      ..disableDisk()
      ..forgetMemory();
    final file = File(boardPath);
    if (await file.exists()) await file.delete();
  });
  tearDown(SportsChannelMatcher.disposeShared);
  setUp(SportsService.resetForTesting);
  tearDown(SportsService.resetForTesting);

  testWidgets(
      'a cold open shows the saved board before the guide, then rechecks silently',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setLayoutPreferences({'sports_online_extras': false});
    final storage = StorageService();
    await storage.init();
    await storage.setEpgLastUpdated(_guideTime);
    await storage.setSportsAddedLeagues(['nhl']);
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsChannelFilter('all');
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final playlist = _DiskPlaylist(storage, CatalogDatabase());
    final playback = LayoutPlayback(storage, playlist);
    final guide = _PendingInitEpg(storage);
    addTearDown(() {
      if (!guide.ready.isCompleted) guide.ready.complete();
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    final fixture = _fixture();
    final guideGame = _guideGame();
    final scores = _Scores([fixture, guideGame]);
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    // Build the completed board from a previous run and write it to disk.
    final fox = playlist.fixtureChannels.firstWhere((c) => c.name == 'Fox Sports');
    final session = SportsMatchSession()
      ..updateInputs([fixture, guideGame], _Picks(), 1, _now);
    final fixtureProgramme = EpgProgram(
        channelId: fox.id,
        title: 'Ice Hockey: Boston Bruins vs Toronto Maple Leafs',
        start: _now.subtract(const Duration(minutes: 10)),
        stop: _now.add(const Duration(hours: 2)));
    session.apply({
      'nhl:restore-one': [
        ChannelMatch(fox, MatchReason.guide, 500, programme: fixtureProgramme)
      ],
      'nhl:guide-restore': [
        ChannelMatch(fox, MatchReason.guide, 500, programme: fixtureProgramme)
      ],
    }, session.identities, 1, _now, complete: true);
    final channels = SportsChannelMatcher.matchChannels(playlist);
    final diskKey = SportsBoardDiskKey(
        day: '2026-11-29',
        preferredPlaylistId: storage.getSportsPreferredPlaylistId(),
        viewerId: storage.getActiveViewerId(),
        onlineExtras: storage.getSportsOnlineExtras(),
        catalogueFingerprint:
            SportsChannelMatcher.catalogueFingerprint(playlist, channels),
        guideUpdatedAt: storage.getEpgLastUpdated());
    await tester.runAsync(() async {
      SportsBrowseCache.shared.save('memory', session, [guideGame],
          'signature', _now,
          games: [fixture, guideGame],
          guideDiscovery: ('rev', 1),
          guideDiscoveryUntil: _now.add(const Duration(hours: 2)),
          guideVersion: ('rev', 1),
          diskKey: diskKey);
      await SportsBrowseCache.shared.diskWritten;
    });
    expect(File(boardPath).existsSync(), isTrue);
    SportsBrowseCache.shared.forgetMemory();

    final fixtureCard = find.byKey(const ValueKey('card-nhl:restore-one'));
    final guideCard = find.byKey(const ValueKey('card-nhl:guide-restore'));
    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    await flush();

    expect(fixtureCard, findsOneWidget,
        reason: 'The saved board shows while the guide is still loading');
    expect(guideCard, findsOneWidget,
        reason: 'Saved guide coverage restores with the board');
    expect(find.textContaining('Fox Sports'), findsWidgets);
    expect(_status(tester), contains('Ready to browse'));
    expect(SportsChannelMatcher.shared(guide).dayPasses, 0,
        reason: 'The background pass waits for its bounded startup gate');

    // The guide cache finishes. The normal pass rechecks the restored answers
    // silently and keeps the restored guide list instead of scanning again.
    guide.ready.complete();
    await tester.pump(const Duration(seconds: 3));
    await flush();
    for (var i = 0; i < 20 && _status(tester).contains('Channels'); i++) {
      await flush();
    }
    expect(SportsChannelMatcher.shared(guide).dayPasses, greaterThan(0),
        reason: 'The restored answers are rechecked in the background');
    expect(guideCard, findsOneWidget,
        reason: 'No new day scan replaced the restored guide coverage');
    expect(scores.calls, greaterThan(0));
    for (var i = 0;
        i < 80 && storage.getSportsBoardMap() == null;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(storage.getSportsBoardMap(), isNot('{}'),
        reason: 'An empty recheck does not write an empty shared mapping');
    expect(
        (jsonDecode(File(boardPath).readAsStringSync())
            as Map<String, Object?>)['guideDiscovery'],
        isTrue,
        reason: 'A completed background recheck keeps its discovery marker');
    expect(tester.takeException(), isNull);

    // A guide refresh clears the old file at once.
    await tester.runAsync(() async {
      await storage.setEpgLastUpdated(_guideTime.add(const Duration(minutes: 5)));
    });
    guide.notifyListeners();
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0;
          i < 20 && await File(boardPath).exists();
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(File(boardPath).existsSync(), isFalse,
        reason: 'A guide refresh clears the saved board');

    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
    await tester.pumpWidget(const SizedBox());
  });

}
