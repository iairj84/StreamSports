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
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/sports_match_session.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/utils/tv_theme.dart';

import 'live_layout_test_support.dart';

final _now = DateTime(2026, 11, 29, 19, 30);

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
          score: '1'),
    );

class _NoPicks implements SportsMatchPicks {
  const _NoPicks();
  @override
  String? channelIdFor(SportsGame game) => null;
}

/// One live fixture that never gathers guide evidence, so every pass has to ask
/// the guide - which is held, making the re-check observable while it runs.
Widget _hub(StorageService storage, AppPreferences prefs, LayoutPlaylist playlist,
        LayoutPlayback playback, LayoutSlowGuide guide, LayoutRowScores scores,
        DateTime Function() clock) =>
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
            home: SportsScreen(scores: scores, clock: clock)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('aged results stay on the board', () {
    test('a due refresh keeps the completed answer while it re-checks', () {
      final game = _liveGame();
      const picks = _NoPicks();
      const catalogue = 7;
      final session = SportsMatchSession();
      session.updateInputs([game], picks, catalogue, _now);
      final key = session.identities.keys.single;
      expect(
          session.apply({key: const <ChannelMatch>[]}, session.identities,
              catalogue, _now,
              complete: true),
          isTrue);
      expect(session.checked, {key});
      expect(session.wasCompleted(key), isTrue);
      expect(session.completedCount, 1);
      expect(session.hasDueRechecks, isFalse);

      // Past this live fixture's five-minute memory, with no new evidence.
      final due = _now.add(const Duration(minutes: 6));
      session.updateInputs([game], picks, catalogue, due);
      expect(session.checked, isEmpty, reason: 'The pass has work again');
      expect(session.hasDueRechecks, isTrue);
      expect(session.wasCompleted(key), isTrue,
          reason: 'A due refresh must not look like an event that never '
              'matched, or its card resets to pending');
      expect(session.completedCount, 1);

      // The silent pass lands: checked again, still the same completed answer.
      session.updateInputs([game], picks, catalogue, due);
      expect(
          session.apply(
              {key: const <ChannelMatch>[]}, session.identities, catalogue, due,
              complete: true),
          isTrue);
      expect(session.hasDueRechecks, isFalse);
      expect(session.wasCompleted(key), isTrue);
    });
  });

  group('a due-only re-check is invisible', () {
    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final cache = await Directory.systemTemp.createTemp('iptv-recheck-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => cache.path,
      );
    });
    tearDown(SportsChannelMatcher.disposeShared);

    testWidgets('six minutes past a live result shows no second pass',
        (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      setLayoutPreferences({'sports_online_extras': false});
      final storage = StorageService();
      await storage.init();
      await storage.setSportsAddedLeagues(['nhl']);
      await storage.setSportsLeagues(['nhl']);
      await storage.setSportsChannelFilter('possible');
      final prefs = AppPreferences(storage);
      await prefs.init();
      prefs.isTelevision = true;
      final playlist = LayoutPlaylist(storage, CatalogDatabase());
      final playback = LayoutPlayback(storage, playlist);
      final guide = LayoutSlowGuide(storage);
      final scores = LayoutRowScores(counts: {'nhl': 1});
      addTearDown(() {
        playlist.dispose();
        guide.dispose();
        prefs.dispose();
      });
      var now = _now;
      Future<void> flush() async {
        for (var i = 0; i < 80; i++) {
          await tester
              .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      String status() =>
          tester
              .widget<Text>(find.byKey(const ValueKey('sports-load-status')))
              .data ??
          '';
      Finder statusSpinner() => find.descendant(
          of: find.byKey(const ValueKey('sports-status-slot')),
          matching: find.byType(LinearProgressIndicator));

      await tester.pumpWidget(_hub(
          storage, prefs, playlist, playback, guide, scores, () => now));
      await tester.pump();
      await flush();
      expect(guide.requests, isNotEmpty,
          reason: 'The first pass asks the guide about the fixture');
      for (final request in guide.requests) {
        if (!request.isCompleted) request.complete(const []);
      }
      await flush();
      expect(status(), contains('Channels: checked'));
      expect(find.text('Checking event channels'), findsNothing);
      final passes = SportsChannelMatcher.shared(guide).dayPasses;

      // The score poll advances the clock past the fixture's five-minute
      // memory. Its result is refreshed; nothing may say so on screen.
      now = _now.add(const Duration(minutes: 6));
      await tester.pump(const Duration(seconds: 31));
      await flush();
      expect(SportsChannelMatcher.shared(guide).dayPasses, greaterThan(passes),
          reason: 'A due result is still re-checked as a safety net');
      expect(status(), contains('Channels: checked'),
          reason: 'Status was "${status()}" during a silent re-check');
      expect(status(), isNot(contains('events left')));
      expect(find.text('Checking event channels'), findsNothing,
          reason: 'A refresh of known answers must not announce itself');
      expect(statusSpinner(), findsNothing);

      for (final request in guide.requests) {
        if (!request.isCompleted) request.complete(const []);
      }
      await flush();
      expect(status(), contains('Channels: checked'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      SportsChannelMatcher.disposeShared();
      await tester.pump(const Duration(minutes: 21));
    });
  });
}
