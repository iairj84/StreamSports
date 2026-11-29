import 'dart:async';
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
import 'package:nox_iptv/widgets/sports_activity_status.dart';

import 'live_layout_test_support.dart';

final _now = DateTime(2026, 11, 29, 19, 30);

/// Every score request is held so a poll can be observed in flight, and each
/// one reports feed progress exactly like the real service does.
class _HeldScores extends SportsService {
  _HeldScores()
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));

  final requests = <Completer<List<SportsGame>>>[];

  SportsGame game(String score) => SportsGame(
        id: 'one',
        league: sportsLeagueById('nhl')!,
        start: _now.subtract(const Duration(minutes: 10)),
        state: GameState.live,
        statusText: 'Live',
        home: SportsTeam(
            id: 'h',
            name: 'Boston Bruins',
            shortName: 'Bruins',
            abbreviation: 'BOS',
            score: score),
        away: const SportsTeam(
            id: 'a',
            name: 'Toronto Maple Leafs',
            shortName: 'Maple Leafs',
            abbreviation: 'TOR',
            score: '1'),
      );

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
      void Function(SportsWorkProgress)? onStatus}) {
    onStatus?.call(const SportsWorkProgress(SportsWorkStage.scores, total: 2));
    final request = Completer<List<SportsGame>>();
    requests.add(request);
    return request.future;
  }
}

/// The first channel check fails outright; later ones stay in flight until the
/// test opens the gate, so a poll can be observed while a failure is on screen.
class _GatedPlaylist extends LayoutPlaylist {
  _GatedPlaylist(super.storage, super.db);

  final gate = Completer<void>();
  int checks = 0;

  @override
  Future<void> ensureLiveChannelsLoaded() async {
    if (++checks == 1) throw StateError('provider offline');
    await gate.future;
  }
}

String _status(WidgetTester tester) =>
    tester
        .widget<Text>(find.byKey(const ValueKey('sports-load-status')))
        .data ??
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
    final cache = await Directory.systemTemp.createTemp('iptv-poll-');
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
      'a background score poll updates the board without taking the load path',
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
    final guide = LayoutEpg(storage);
    final scores = _HeldScores();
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

    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    expect(scores.requests, isNotEmpty);
    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([scores.game('0')]);
    }
    await flush();
    final cards = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('card-nhl:'));
    expect(cards, findsWidgets, reason: 'The first batch reaches the board');
    expect(_status(tester), contains('Events: loaded'));
    expect(_status(tester), contains('Channels: checked'));
    final before = scores.requests.length;

    // The 30s tick polls scores with no viewer action behind it.
    await tester.pump(const Duration(seconds: 31));
    expect(scores.requests.length, before + 1,
        reason: 'The tick must still ask the feed for new scores');
    expect(_status(tester), contains('Events: loaded'),
        reason: 'A poll is not a load: the board keeps describing what it '
            'holds, status "${_status(tester)}"');
    expect(_status(tester), isNot(contains('Events: loading')));
    expect(_status(tester), isNot(contains('Channels: waiting')));
    expect(_status(tester), isNot(contains('Loading sports')));
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('sports-status-slot')),
            matching: find.byType(LinearProgressIndicator)),
        findsNothing);
    expect(cards, findsWidgets,
        reason: 'In-flight scores never empty the board');

    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([scores.game('2')]);
    }
    await flush();
    expect(find.text('2'), findsWidgets,
        reason: 'The polled score still reaches the cards');
    expect(_status(tester), contains('Events: loaded'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });

  testWidgets('a poll keeps a channel failure the viewer is reading',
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
    final playlist = _GatedPlaylist(storage, CatalogDatabase());
    addTearDown(() {
      if (!playlist.gate.isCompleted) playlist.gate.complete();
    });
    final playback = LayoutPlayback(storage, playlist);
    final guide = LayoutEpg(storage);
    final scores = _HeldScores();
    addTearDown(() {
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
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
    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([scores.game('0')]);
    }
    await flush();
    String? channelError() => tester
        .widget<SportsActivityStatus>(find.byType(SportsActivityStatus).first)
        .channelError;
    expect(channelError(), isNotNull,
        reason: 'The failed check is reported, not hidden');

    // The tick starts a new check, which is still running. The failure stays
    // until that check actually replaces it: clearing it here flashed the
    // error off and back on every thirty seconds while the provider stayed
    // unreachable.
    await tester.pump(const Duration(seconds: 31));
    expect(channelError(), isNotNull,
        reason: 'A poll is not a verdict on the last channel check');

    playlist.gate.complete();
    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([scores.game('0')]);
    }
    await flush();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });

  testWidgets('a poll that hands back the same games rebuilds nothing',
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
    final guide = LayoutEpg(storage);
    final scores = _HeldScores();
    addTearDown(() {
      playlist.dispose();
      guide.dispose();
      prefs.dispose();
    });
    Future<void> flush() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    // The same object the service will hand back on the next tick.
    final live = scores.game('1');
    await tester
        .pumpWidget(_hub(storage, prefs, playlist, playback, guide, scores));
    await tester.pump();
    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([live]);
    }
    await flush();
    final cards = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('card-nhl:'));
    expect(cards, findsWidgets);
    final card = tester.widget<Widget>(cards.first);
    final identities = SportsChannelMatcher.identityComputations;

    await tester.pump(const Duration(seconds: 31));
    for (final request in scores.requests) {
      if (!request.isCompleted) request.complete([live]);
    }
    await flush();
    expect(identical(tester.widget<Widget>(cards.first), card), isTrue,
        reason: 'No score, clock or status moved, so the card is untouched');
    expect(SportsChannelMatcher.identityComputations, identities,
        reason: 'The poll reuses the picks and models it already had');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    SportsChannelMatcher.disposeShared();
    await tester.pump(const Duration(minutes: 21));
  });
}
