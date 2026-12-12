import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/hockeytech.dart';
import 'package:nox_iptv/services/scoreboard_feeds.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/sports_standings_service.dart';
import 'package:nox_iptv/services/standings_feeds.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/sports_presentation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Real replies from the leagues' own HockeyTech (LeagueStat) feed, captured on
/// 12 December 2026. Each schedule file is that day's rows exactly as the feed
/// published them (the ECHL file is 11 December, the day its games finished).
String fixtureText(String name) =>
    File('test/fixtures/hockeytech/$name').readAsStringSync();
Uint8List fixtureBytes(String name) =>
    Uint8List.fromList(File('test/fixtures/hockeytech/$name').readAsBytesSync());

SportsLeague leagueOf(String id) => sportsLeagueById(id)!;

/// The four competitions, with what the captured replies hold.
const leagues = <String, ({String code, int games, int teams, List<String> tables})>{
  'guide.ahl': (
    code: 'ahl',
    games: 15,
    teams: 32,
    tables: ['Eastern Conference', 'Western Conference']
  ),
  'guide.whl': (
    code: 'whl',
    games: 10,
    teams: 23,
    tables: ['Eastern Conference', 'Western Conference']
  ),
  'guide.echl': (code: 'echl', games: 13, teams: 30, tables: ['Eastern', 'Western']),
  'guide.sphl': (code: 'sphl', games: 6, teams: 12, tables: ['SPHL']),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the Add team picker offers every league that can be watched', () {
    final picker = sportsStandingsLeagues.map((l) => l.id).toSet();
    for (final league in kHockeyTechLeagues) {
      expect(picker, contains(league.id),
          reason: '${league.id} can be watched but Add team cannot list it');
    }
    // The same promise for every other competition: a league with a scoreboard
    // and two sides is one whose clubs can be followed. A poll view is the one
    // exception (it has no roster of its own), and the calendar-only guide has
    // no clubs at all.
    for (final league in [...kSportsLeagues, ...kSportsLeagueBank]) {
      if (league.kind != SportsKind.team ||
          league.rankedOnly ||
          league.source == 'Channel guide' ||
          league.id == 'rugby.live' ||
          !supportsSportsScoreboard(league)) {
        continue;
      }
      expect(picker, contains(league.id),
          reason: '${league.id} can be watched but Add team cannot list it');
    }
  });

  test('a followed club joins its league only while that league is on',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    await storage.setSportsLeagues(['nhl']);
    expect(savedSportsLeagues(storage).map((l) => l.id),
        isNot(contains('guide.echl')));
    // Following a club is a request for that club's games, so its competition
    // joins the shelf while the viewer has not turned that league off.
    await storage.setSportsFollowedTeams(['guide.echl|echl:5']);
    expect(savedSportsLeagues(storage).map((l) => l.id),
        contains('guide.echl'));
    // Turning the league off is the last word: the club cannot bring it back.
    await storage.setSportsOffLeagues(['guide.echl']);
    expect(savedSportsLeagues(storage).map((l) => l.id),
        isNot(contains('guide.echl')));
    expect(storage.getSportsFollowedTeams(), ['guide.echl|echl:5']);
  });

  test('the four leagues are scored competitions, off until added', () {
    expect(kHockeyTechLeagues, hasLength(4));
    expect([for (final l in kHockeyTechLeagues) l.id], leagues.keys);
    for (final league in kHockeyTechLeagues) {
      expect(league.source, 'HockeyTech', reason: league.id);
      expect(league.kind, SportsKind.team, reason: league.id);
      expect(league.hasStandings, isTrue, reason: league.id);
      expect(supportsSportsScoreboard(league), isTrue, reason: league.id);
      expect(supportsSportsSchedule(league), isTrue, reason: league.id);
      expect(scoreboardFeedFor(league).window, FeedWindow.month,
          reason: '${league.id} publishes a month per reply');
      expect(standingsFeedFor(league)?.source, 'HockeyTech', reason: league.id);
      final scope = hockeyTechScopeFor(league)!;
      expect(scope.key, matches(RegExp(r'^[0-9a-f]{16}$')), reason: league.id);
    }
    // The AHL shipped as a default guide card; the three added later stay off
    // until the viewer adds them, exactly as 0.2.182 left them.
    final byId = {for (final l in kHockeyTechLeagues) l.id: l};
    expect(byId['guide.ahl']!.enabledByDefault, isTrue);
    for (final id in ['guide.whl', 'guide.echl', 'guide.sphl']) {
      expect(byId[id]!.enabledByDefault, isFalse, reason: id);
    }
  });

  test('fixtures: every league lists its real games for the day', () {
    for (final entry in leagues.entries) {
      final league = leagueOf(entry.key),
          scope = hockeyTechScopeFor(league)!;
      final games = parseHockeyTechScoreboard(
          fixtureText('${entry.value.code}-schedule.json'), league);
      expect(games, hasLength(entry.value.games), reason: entry.key);
      for (final game in games) {
        expect(game.start.isUtc, isTrue, reason: game.id);
        expect(game.id, startsWith('${scope.prefix}:'), reason: game.id);
        expect(game.source, scope.name);
        expect(game.home.name, isNotEmpty);
        expect(game.away.name, isNotEmpty);
        expect(game.home.id, isNot(game.away.id));
        expect(game.home.logoUrl, contains('/logos/'));
        // A game that has not started has no score to show.
        if (game.state == GameState.pre) {
          expect(game.home.score, isNull, reason: game.id);
          expect(game.away.score, isNull, reason: game.id);
        }
      }
    }
  });

  test('a finished game reads its final score, its venue and its state', () {
    final league = leagueOf('guide.echl');
    final games = parseHockeyTechScoreboard(
        fixtureText('echl-2026-12-11.json'), league);
    final game = games.singleWhere((g) => g.id == 'echl:25815');
    expect(game.state, GameState.post);
    expect(game.statusText, 'Final SO');
    expect(game.start, DateTime.utc(2026, 12, 12));
    expect(game.away.name, 'Worcester Railers');
    expect(game.away.score, '2');
    expect(game.home.name, 'Reading Royals');
    expect(game.home.score, '3');
    expect(game.venue, 'Santander Arena');
  });

  test('a live game shows both scores and its clock', () {
    final league = leagueOf('guide.ahl');
    final games = parseHockeyTechScoreboard(
        fixtureText('ahl-schedule.json'), league);
    final game = games.singleWhere((g) => g.id == 'ahl:1029488');
    expect(game.state, GameState.live);
    expect(game.start, DateTime.utc(2026, 12, 12, 18));
    expect(game.away.name, 'Laval Rocket');
    expect(game.away.score, '3');
    expect(game.home.name, 'Cleveland Monsters');
    expect(game.home.score, '0');
    expect(game.statusText, isNotEmpty);
    expect(game.venue, 'Rocket Arena');
  });

  test('a scheduled game keeps its venue and shows no score', () {
    final league = leagueOf('guide.echl');
    final games = parseHockeyTechScoreboard(
        fixtureText('echl-schedule.json'), league);
    final game = games.singleWhere((g) => g.id == 'echl:25821');
    expect(game.state, GameState.pre);
    expect(game.start, DateTime.utc(2026, 12, 12, 21, 5));
    expect(game.home.name, 'Cincinnati Cyclones');
    expect(game.away.name, 'Kalamazoo Wings');
    expect(game.home.score, isNull);
    expect(game.venue, 'Heritage Bank Center');
  });

  test('each league has its usual table, ranked from one', () {
    for (final entry in leagues.entries) {
      final league = leagueOf(entry.key),
          scope = hockeyTechScopeFor(league)!;
      final table = parseHockeyTechStandings(
          fixtureBytes('${entry.value.code}-standings.json'), league);
      expect([for (final t in table.tables) t.name], entry.value.tables,
          reason: entry.key);
      expect(table.sourceName, scope.name);
      final rows = [for (final t in table.tables) ...t.rows];
      expect(rows, hasLength(entry.value.teams), reason: entry.key);
      expect({for (final row in rows) row.team.id}, hasLength(rows.length),
          reason: '${entry.key} repeats a club');
      for (final standing in table.tables) {
        expect([for (final r in standing.rows) r.position], 
            [for (var i = 1; i <= standing.rows.length; i++) i],
            reason: '${entry.key} table ${standing.name} is not ranked from 1');
        for (final row in standing.rows) {
          expect(row.team.id, startsWith('${scope.prefix}:'));
          expect(row.team.name, isNotEmpty);
          // The hockey table's own columns: played, W, L, OTL, points, GD.
          for (final key in ['gamesPlayed', 'wins', 'losses']) {
            expect(int.tryParse(row.stats[key] ?? ''), isNotNull,
                reason: '${row.team.name} $key');
          }
          expect(int.tryParse(row.stats['otLosses']!), isNotNull);
          expect(int.tryParse(row.stats['points']!), isNotNull);
        }
      }
    }
  });

  test('each league lists every club of its season', () {
    for (final entry in leagues.entries) {
      final league = leagueOf(entry.key),
          scope = hockeyTechScopeFor(league)!;
      final directory =
          parseHockeyTechTeams(fixtureBytes('${entry.value.code}-teams.json'), league);
      expect(directory.directory, isTrue);
      expect(directory.hasRows, isTrue);
      final rows = directory.tables.single.rows;
      expect(rows, hasLength(entry.value.teams), reason: entry.key);
      expect({for (final row in rows) row.team.id}, hasLength(rows.length));
      for (final row in rows) {
        expect(row.team.id, startsWith('${scope.prefix}:'));
        expect(row.team.name, isNotEmpty);
        expect(row.team.abbreviation, isNotEmpty, reason: row.team.name);
        expect(row.position, isNull, reason: 'a directory is not a table');
      }
    }
  });

  test('the requests ask the league feed for one month, its teams and its table',
      () {
    final league = leagueOf('guide.whl'),
        scope = hockeyTechScopeFor(league)!;
    final schedule = hockeyTechScheduleUri(DateTime(2026, 12, 12), league);
    expect(schedule.host, 'lscluster.hockeytech.com');
    expect(schedule.path, '/feed/index.php');
    expect(schedule.queryParameters, {
      'feed': 'modulekit',
      'key': scope.key,
      'client_code': 'whl',
      'fmt': 'json',
      'lang': 'en',
      'view': 'schedule',
      'month': '12',
    });
    expect(hockeyTechTeamsUri(league).queryParameters['view'], 'teamsbyseason');
    final table = hockeyTechStandingsUri(league).queryParameters;
    expect(table['view'], 'statviewtype');
    expect(table['type'], 'standings');
    expect(table['stat'], 'conference');
  });

  test('a reply that is not this feed is rejected, not read as empty', () {
    final league = leagueOf('guide.echl');
    expect(
        () => parseHockeyTechScoreboard('Client access denied.', league),
        throwsFormatException);
    expect(
        () => parseHockeyTechScoreboard(
            '{"SiteKit":{"Schedule":null}}', league),
        throwsFormatException);
    expect(
        () => parseHockeyTechStandings(
            Uint8List.fromList(utf8.encode('{"SiteKit":{}}')), league),
        throwsFormatException);
    expect(
        () => parseHockeyTechTeams(
            Uint8List.fromList(utf8.encode('{"SiteKit":{}}')), league),
        throwsFormatException);
    // A league outside the feed answers nothing, never another league's games.
    expect(
        parseHockeyTechScoreboard(
            fixtureText('echl-schedule.json'), leagueOf('nhl')),
        isEmpty);
  });

  test('a day of games reaches the score service in one request', () async {
    final league = leagueOf('guide.echl');
    final known = parseHockeyTechScoreboard(
            fixtureText('echl-2026-12-11.json'), league)
        .singleWhere((g) => g.id == 'echl:25815');
    // The day the viewer is looking at is their own, so ask for the one this
    // fixture's kickoff falls on wherever the box is.
    final local = known.start.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    final requested = <Uri>[];
    final service = SportsService.withClient(MockClient((r) async {
      requested.add(r.url);
      return http.Response(fixtureText('echl-2026-12-11.json'), 200);
    }), clock: () => day.add(const Duration(hours: 20)));
    final games = await service.gamesForDay([league], day);
    expect(games.map((g) => g.id), contains('echl:25815'));
    expect(games.every((g) => g.league.source == 'HockeyTech'), isTrue);
    // A month of fixtures is one request, not one per day of the window.
    expect(requested, hasLength(1));
    expect(requested.single.queryParameters['client_code'], 'echl');
    expect(requested.single.queryParameters['month'], '12');
  });

  test('the team panel and the table are read through the same feed', () async {
    final league = leagueOf('guide.whl');
    final requested = <Uri>[];
    final service = SportsStandingsService(
        clock: () => DateTime(2026, 12, 12),
        client: MockClient((r) async {
          requested.add(r.url);
          if (r.url.queryParameters['view'] == 'teamsbyseason') {
            return http.Response(fixtureText('whl-teams.json'), 200);
          }
          return http.Response(fixtureText('whl-standings.json'), 200);
        }));
    addTearDown(service.close);
    final directory = await service.teamDirectory(league);
    expect(directory.hasRows, isTrue);
    expect(directory.tables.single.rows, hasLength(23));
    expect(directory.tables.single.rows.first.team.name, isNotEmpty);
    final table = await service.load(league);
    expect(table.hasRows, isTrue);
    expect(table.tables, hasLength(2));
    expect([for (final t in table.tables) t.rows.length], [11, 12]);
    expect(requested.first.queryParameters['view'], 'teamsbyseason');
    expect(requested.last.queryParameters['type'], 'standings');
  });
}
