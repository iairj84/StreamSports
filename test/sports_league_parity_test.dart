import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
import 'package:nox_iptv/services/sports_follows.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:nox_iptv/utils/sports_presentation.dart';
import 'package:nox_iptv/utils/tv_theme.dart';


/// The same league operations must give the same answers for the leagues the
/// app shipped first and for the ones added later. Nothing here is specific to
/// hockey: every case runs once for the NHL and once for a HockeyTech league.
const ordinary = 'nhl';
const added = 'guide.echl';
const addedClub = 'guide.echl|echl:5';
const nhlClub = 'nhl|bos';

Future<StorageService> storageWith(List<String> shown) async {
  SharedPreferences.setMockInitialValues({});
  final storage = StorageService();
  await storage.init();
  await storage.setSportsLeagues(shown);
  return storage;
}

class _Scores extends SportsService {
  _Scores(this.start, {this.leagueId = added})
      : super.withClient(MockClient((_) async => http.Response('{}', 200)));
  final DateTime start;
  final String leagueId;

  String get followedClubId => leagueId == added ? 'echl:5' : 'bos';
  String get followedClubName => leagueId == added ? 'Kalamazoo' : 'Bruins';
  String get otherClubName => leagueId == added ? 'Wheeling' : 'Rangers';

  @override
  Future<List<SportsGame>> gamesForDay(List<SportsLeague> leagues, DateTime day,
      {void Function(List<SportsGame>)? onProgress,
      bool forceRefresh = false,
      void Function(SportsWorkProgress)? onStatus}) async {
    final league = sportsLeagueById(leagueId)!;
    SportsGame game(String id, String homeId, String homeName) => SportsGame(
          id: id,
          league: league,
          start: start,
          state: GameState.live,
          statusText: 'Live',
          home: SportsTeam(
              id: homeId,
              name: homeName,
              shortName: homeName,
              abbreviation: homeName.substring(0, 3).toUpperCase(),
              score: '2'),
          away: const SportsTeam(
              id: 'visitors',
              name: 'Visitors',
              shortName: 'Visitors',
              abbreviation: 'VIS',
              score: '1'),
        );
    return [
      game('followed', followedClubId, followedClubName),
      game('other', leagueId == added ? 'echl:9' : 'nyr', otherClubName),
    ];
  }

  @override
  Future<DateTime?> nextGameStart(SportsLeague league, DateTime from) async =>
      null;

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
}

class _Playlist extends PlaylistManager {
  _Playlist(super.storage, super.db);
  @override
  Future<void> ensureLiveChannelsLoaded() async {}
}

class _Playback extends PlaybackService {
  _Playback(super.storage, super.playlist);
}

class _Epg extends EpgService {
  _Epg(super.storage);
  @override
  Future<List<EpgProgram>> findSportsProgrammesForChannels(
          List<String> ids, DateTime from, DateTime to) async =>
      const [];
  @override
  Future<Map<String, List<EpgProgram>>> sportsGuideSlice(
          Iterable<String> channelIds) async =>
      const {};
  @override
  Iterable<EpgProgram> cachedCurrentProgrammes(DateTime now) => const [];
  @override
  Future<List<EpgProgram>> findProgrammesByTitle(
          DateTime from, DateTime to, List<String> terms,
          {List<String>? channelIds}) async =>
      const [];
  @override
  List<EpgProgram> getPrograms(String channelId) => const [];
  @override
  EpgProgram? getCurrentProgram(String channelId) => null;
  @override
  EpgProgram? getNextProgram(String channelId) => null;
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 16));
    if (!tester.binding.hasScheduledFrame) break;
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ordinary league behaviour', () {
    for (final id in [ordinary, added]) {
      test('$id: added to the league list means it is shown', () async {
        final storage = await storageWith(['nhl', id]);
        expect(savedSportsLeagues(storage).map((l) => l.id), contains(id));
        expect(supportsSportsScoreboard(sportsLeagueById(id)!), isTrue);
      });

      test('$id: following one team leaves the league list alone', () async {
        final storage = await storageWith(['nhl']);
        final before = savedSportsLeagues(storage).map((l) => l.id).toList();
        await storage
            .setSportsFollowedTeams([id == added ? addedClub : nhlClub]);
        expect(savedSportsLeagues(storage).map((l) => l.id), before,
            reason: 'a followed team is not a league switch, for any league');
      });

      test('$id: turned off it is gone, even with a team followed', () async {
        // Another league is shown, so this one is the one the viewer left off.
        final storage = await storageWith([id == added ? 'nhl' : 'mlb']);
        await storage
            .setSportsFollowedTeams([id == added ? addedClub : nhlClub]);
        expect(savedSportsLeagues(storage).map((l) => l.id),
            isNot(contains(id)));
        expect(storage.getSportsFollowedTeams(), hasLength(1),
            reason: 'the followed team itself is kept');
      });

      test('$id: a followed team of it is a favourite fixture', () async {
        final storage = await storageWith(['nhl']);
        final league = sportsLeagueById(id)!;
        final game = SportsGame(
            id: 'g',
            league: league,
            start: DateTime(2026, 12, 12, 19),
            state: GameState.pre,
            statusText: 'Scheduled',
            home: SportsTeam(
                id: id == added ? 'echl:5' : 'bos',
                name: 'Home',
                shortName: 'Home',
                abbreviation: 'HOM'),
            away: const SportsTeam(
                id: 'away',
                name: 'Away',
                shortName: 'Away',
                abbreviation: 'AWY'));
        await storage
            .setSportsFollowedTeams([id == added ? addedClub : nhlClub]);
        expect(SportsFollows.load(storage).involves(game), isTrue,
            reason: 'Favourites shows a followed club in any league');
      });
    }

    test('the team picker lists the league and its clubs', () {
      for (final league in [ordinary, added]) {
        final offered = sportsStandingsLeagues.map((l) => l.id);
        expect(offered, contains(league),
            reason: '$league cannot be followed from Add team');
      }
    });
  });

  testWidgets('a league that is on shows the games of one followed club',
      (tester) async {
    final storage = await storageWith(['nhl', added]);
    await storage.setSportsFollowedTeams([addedClub]);
    final start = DateTime(2026, 12, 12, 12);
    final hub = await mountHub(tester, storage, _Scores(start), start);

    expect(savedSportsLeagues(storage).map((l) => l.id), contains(added));

    // One club followed, the whole league also on: its game is a My Teams
    // fixture exactly as a followed hockey club is in any other league.
    expect(find.text('Kalamazoo'), findsWidgets,
        reason: 'a followed club plays, whichever league it is in');
    expect(find.text('Wheeling'), findsWidgets,
        reason: 'the whole league is on, so its other games are there too');
    expect(tester.takeException(), isNull);

    await unmountHub(tester, hub);
  });

  // Following one club is not following the league: the club's games show
  // while the league stays off, and the rest of the league stays out. The same
  // case runs for a league the app shipped with and for one added later.
  for (final leagueId in [ordinary, added]) {
    testWidgets('$leagueId: a followed club shows with its league off',
        (tester) async {
      final storage = await storageWith(['nfl']);
      await storage
          .setSportsFollowedTeams([leagueId == added ? addedClub : nhlClub]);
      final start = DateTime(2026, 12, 12, 12);
      final scores = _Scores(start, leagueId: leagueId);
      final hub = await mountHub(tester, storage, scores, start);

      expect(savedSportsLeagues(storage).map((l) => l.id),
          isNot(contains(leagueId)),
          reason: 'the league itself is still off');
      expect(find.text(scores.followedClubName), findsWidgets,
          reason: 'the followed club plays today');
      expect(find.byKey(const ValueKey('my-teams-heading')), findsOneWidget,
          reason: 'its game is a My Teams fixture');
      expect(find.text(scores.otherClubName), findsNothing,
          reason: 'the rest of the league stays out of the way');
      expect(tester.takeException(), isNull);

      await unmountHub(tester, hub);
    });
  }
}

/// Mounts the Sports hub with the storage, playlist and service doubles every
/// widget case here needs.
Future<({PlaylistManager playlist, PlaybackService playback, EpgService guide})>
    mountHub(WidgetTester tester, StorageService storage, SportsService scores,
        DateTime start) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  addTearDown(SportsChannelMatcher.disposeShared);
  SportsService.resetForTesting();
  addTearDown(SportsService.resetForTesting);

  tester.view.physicalSize = const Size(960, 540);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await storage.setSportsChannelFilter('all');
  await storage.setSportsOnlineExtras(false);
  final prefs = AppPreferences(storage);
  await prefs.init();
  prefs.isTelevision = true;
  addTearDown(prefs.dispose);
  final playlist = _Playlist(storage, CatalogDatabase());
  final playback = _Playback(storage, playlist);
  final guide = _Epg(storage);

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
          home: SportsScreen(scores: scores, clock: () => start))));
  await settle(tester);
  return (playlist: playlist, playback: playback, guide: guide);
}

Future<void> unmountHub(
    WidgetTester tester,
    ({PlaylistManager playlist, PlaybackService playback, EpgService guide})
        hub) async {
  await tester.pumpWidget(const SizedBox());
  SportsChannelMatcher.disposeShared();
  hub.playback.dispose();
  hub.playlist.dispose();
  hub.guide.dispose();
  await tester.pump(const Duration(minutes: 21));
}
