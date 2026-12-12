import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/regional_baseball.dart';
import 'package:nox_iptv/services/sports_standings_service.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/standings_feeds.dart';

Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));
String npbStandings() => '<title>2026 Regular Season | NPB.jp</title>${[
      ['Hanshin', 'Yomiuri', 'DeNA', 'Hiroshima', 'Yakult', 'Chunichi'],
      ['SoftBank', 'Seibu', 'Nippon-Ham', 'ORIX', 'Lotte', 'Rakuten'],
    ].map((teams) => '<table><thead><tr><th></th>${[
          'G',
          'W',
          'L',
          'T',
          'PCT',
          'GB'
        ].map((x) => '<th>$x</th>').join()}</tr></thead><tbody>${teams.map((name) => '<tr><th><span>$name</span><span>$name</span></th><td>12</td><td>8</td><td>3</td><td>1</td><td>.727</td><td>-</td></tr>').join()}</tbody></table>').join()}';
String npbSchedule(
        {String score1 = '2',
        String score2 = '1',
        String comment = '',
        String time = '18:00'}) =>
    '''<link rel="canonical" href="https://npb.jp/games/2026/schedule_10_detail.html"><table><tr id="date1001"><td><div class="team1">阪神</div><div class="score1">$score1</div><div class="state">-</div><div class="score2">$score2</div><div class="team2">巨人</div></td><td><div class="time">$time</div><div class="comment">$comment</div></td></tr></table>''';
String kboStandings() => '<input id="sample_inputYear" value="2026"><table>${[
      'KT',
      'SAMSUNG',
      'KIA',
      'LG',
      'DOOSAN',
      'SSG',
      'LOTTE',
      'NC',
      'HANWHA',
      'KIWOOM'
    ].indexed.map((e) => '<tr>${{
          'RK': '${e.$1 + 1}',
          'TEAM': e.$2,
          'GAMES': '12',
          'W': '8',
          'L': '3',
          'D': '1',
          'PCT': '.727',
          'GB': '0.0'
        }.entries.map((c) => '<td title="${c.key}">${c.value}</td>').join()}</tr>').join()}</table>';
String kboScoreboard(String date,
        {String state = 'FINAL',
        String home = 'KT',
        String homeScore = '6',
        String awayScore = '1'}) =>
    '''<input value="$date(MON)" id="sample_txtSearchDate"><div class="scoreboard_time"><span class="team_name">SAMSUNG</span><span class="team_score">$awayScore</span><span class="timer">$state</span><span class="team_score">$homeScore</span><span class="team_name">$home</span></div><div class="scoreboard_local"><span class="local_time">SUWON 18:30</span></div><div class="tbl_common"></div>''';
Map<String, dynamic> ablTeam(int id) => {
      'id': id,
      'name': 'Club $id',
      'shortName': 'Club $id',
      'abbreviation': 'C$id',
      'league': {'id': 595},
      'sport': {'id': 17}
    };
String ablStandings(int year) => jsonEncode({
      'records': [
        {
          'league': {'id': 595},
          'sport': {'id': 17},
          'teamRecords': [
            for (var i = 1; i <= 4; i++)
              {
                'season': '$year',
                'team': ablTeam(i),
                'leagueRank': '$i',
                'gamesPlayed': 12,
                'leagueGamesBack': '-',
                'leagueRecord': {
                  'wins': 8,
                  'losses': 3,
                  'ties': 1,
                  'pct': '.727'
                }
              }
          ]
        }
      ]
    });
String ablSchedule(
        {bool tbd = false, int league = 595, String status = 'Scheduled'}) =>
    jsonEncode({
      'dates': [
        {
          'games': [
            {
              'gamePk': 10,
              'gameDate': '2026-11-19T08:30:00Z',
              'status': {
                'abstractGameState': 'Preview',
                'detailedState': status,
                'startTimeTBD': tbd
              },
              'teams': {
                'home': {
                  'team': {
                    ...ablTeam(1),
                    'league': {'id': league}
                  }
                },
                'away': {'team': ablTeam(2)}
              }
            }
          ]
        }
      ]
    });

/// One Triple-A club: the level's leagues are the International League (117)
/// and the Pacific Coast League (112).
Map<String, dynamic> minorsTeam(int id, {int league = 117}) => {
      'id': id,
      'name': 'Club $id',
      'shortName': 'Club $id',
      'abbreviation': 'C$id',
      'league': {'id': league},
      'sport': {'id': 11}
    };
String minorsSchedule(
        {bool tbd = false, int league = 117, String status = 'Final'}) =>
    jsonEncode({
      'dates': [
        {
          'games': [
            {
              'gamePk': 815655,
              'gameDate': '2026-07-01T22:35:00Z',
              'doubleHeader': 'N',
              'status': {
                'abstractGameState': 'Final',
                'detailedState': status,
                'startTimeTBD': tbd
              },
              'venue': {'name': 'NBT Bank Stadium'},
              'teams': {
                'home': {'score': 3, 'team': minorsTeam(1, league: league)},
                'away': {'score': 5, 'team': minorsTeam(2)}
              }
            }
          ]
        }
      ]
    });
String minorsStandings() => jsonEncode({
      'records': [
        for (final (i, division) in [
          'International League East',
          'International League West'
        ].indexed)
          {
            'league': {'id': 117, 'name': 'International League'},
            'sport': {'id': 11},
            'division': {'id': 219 + i, 'name': division},
            'teamRecords': [
              for (var rank = 1; rank <= 4; rank++)
                {
                  'season': '2026',
                  'team': minorsTeam(i * 4 + rank),
                  'divisionRank': '$rank',
                  'leagueRank': '${i * 4 + rank}',
                  'gamesPlayed': 12,
                  'divisionGamesBack': rank == 1 ? '-' : '${rank - 1}.0',
                  'leagueRecord': {
                    'wins': 8,
                    'losses': 3,
                    'ties': 1,
                    'pct': '.727'
                  }
                }
            ]
          }
      ]
    });

/// One club of any minor level: its sport is the level, its league one of the
/// leagues that level publishes.
Map<String, dynamic> levelTeam(int id, int league, int sport) => {
      'id': id,
      'name': 'Club $id',
      'shortName': 'Club $id',
      'abbreviation': 'C$id',
      'league': {'id': league},
      'sport': {'id': sport}
    };

/// A level's table, in both shapes the provider publishes: one row per
/// division with the division columns, and the division-less shape the
/// Northwest League returns (no division, no division rank).
String levelStandings(int sport, int league, {bool division = true}) =>
    jsonEncode({
      'records': [
        {
          'league': {'id': league, 'name': 'League $league'},
          'sport': {'id': sport},
          if (division)
            'division': {'id': league + 1, 'name': 'League $league East'},
          'teamRecords': [
            for (var rank = 1; rank <= 4; rank++)
              {
                'season': '2026',
                'team': levelTeam(sport * 100 + rank, league, sport),
                if (division) 'divisionRank': '$rank',
                'leagueRank': '$rank',
                'gamesPlayed': 12,
                if (division)
                  'divisionGamesBack': rank == 1 ? '-' : '${rank - 1}.0',
                'leagueGamesBack': rank == 1 ? '-' : '${rank - 1}.0',
                'leagueRecord': {
                  'wins': 8,
                  'losses': 3,
                  'ties': 1,
                  'pct': '.727'
                }
              }
          ]
        }
      ]
    });

/// A level's own team list, plus one club of another competition (the
/// Australian league, 595), which the level's scope must drop.
String levelDirectory(int sport, int league) => jsonEncode({
      'teams': [
        for (var i = 1; i <= 4; i++) levelTeam(sport * 100 + i, league, sport),
        levelTeam(9, 595, sport)
      ]
    });

void main() {
  final npb = sportsLeagueById('baseball.npb')!,
      kbo = sportsLeagueById('baseball.kbo')!,
      abl = sportsLeagueById('baseball.abl')!;
  test(
      'regional leagues are opt-in and existing automatic guide identities stay unchanged',
      () {
    for (final league in [npb, kbo, abl]) {
      expect(kDefaultSportsLeagueIds, isNot(contains(league.id)));
      expect(supportsSportsScoreboard(league), isTrue);
      expect(league.allowSportOnlySuggestions, isFalse);
    }
    expect(sportsLeagueById('guide.npb')!.source, 'Channel guide');
    expect(sportsLeagueById('guide.kbo')!.source, 'Channel guide');
  });
  test('NPB validates all12 unique identities and correct season', () {
    final result = parseNpbStandings((bytes(npbStandings()), 2026));
    expect(result.tables.length, 2);
    expect(result.tables.first.rows.first.team.id, 'npb:t');
    expect(result.tables.last.rows.first.nameAliases, contains('ソフトバンク'));
    expect(() => parseNpbStandings((bytes(npbStandings()), 2025)),
        throwsFormatException);
    expect(
        () => parseNpbStandings(
            (bytes(npbStandings().replaceAll('Yomiuri', 'Hanshin')), 2026)),
        throwsFormatException);
    expect(
        () => parseNpbStandings((
              bytes(npbStandings().replaceFirst('<td>8</td>', '<td>-8</td>')),
              2026
            )),
        throwsFormatException);
  });
  test('KBO validates complete standings and stable team aliases', () {
    final result = parseKboStandings(bytes(kboStandings()));
    expect(result.tables.single.rows.length, 10);
    expect(result.tables.single.rows.first.team.id, 'kbo:KT');
    expect(
        () => parseKboStandings(
            bytes(kboStandings().replaceAll('SAMSUNG', 'UNKNOWN'))),
        throwsFormatException);
  });
  test(
      'NPB dates use JST, keep tied finals and exclude unknown/cancelled/past placeholders',
      () {
    final game = parseNpbScoreboard(npbSchedule(score2: '2'), npb).single;
    expect(game.start, DateTime.utc(2026, 10, 1, 9));
    expect(game.home.id, 'npb:t');
    expect(game.home.score, '2');
    expect(game.away.score, '2');
    expect(game.state, GameState.post);
    expect(parseNpbScoreboard(npbSchedule(comment: '中止'), npb), isEmpty);
    expect(parseNpbScoreboard(npbSchedule(time: '25:00'), npb), isEmpty);
    expect(
        parseNpbScoreboard(npbSchedule(score1: '', score2: ''), npb,
            now: DateTime.utc(2026, 10, 2)),
        isEmpty);
    expect(
        parseNpbScoreboard(npbSchedule(score1: '', score2: ''), npb,
                now: DateTime.utc(2026, 9, 1))
            .single
            .state,
        GameState.pre);
    expect(() => parseNpbScoreboard('<html>Error</html>', npb),
        throwsFormatException);
  });
  test(
      'KBO preserves KST/home identity, ignores cancelled and unverified states',
      () {
    final game = parseKboScoreboard(kboScoreboard('2026.11.03'), kbo).single;
    expect(game.home.id, 'kbo:KT');
    expect(game.away.id, 'kbo:SS');
    expect(game.home.score, '6');
    expect(game.start, DateTime.utc(2026, 11, 3, 9, 30));
    expect(
        parseKboScoreboard(
                kboScoreboard('2026.11.03',
                    state: '18:30', homeScore: '', awayScore: ''),
                kbo)
            .single
            .state,
        GameState.pre);
    expect(
        parseKboScoreboard(
            kboScoreboard('2026.11.03', state: 'CANCELLED'), kbo),
        isEmpty);
    expect(
        parseKboScoreboard(kboScoreboard('2026.11.03', home: 'UNKNOWN'), kbo),
        isEmpty);
  });
  test('ABL rejects foreign teams, TBD starts and cancelled games', () {
    final game = parseAblScoreboard(ablSchedule(), abl).single;
    expect(game.home.id, 'abl:1');
    expect(game.start, DateTime.utc(2026, 11, 19, 8, 30));
    expect(parseAblScoreboard(ablSchedule(tbd: true), abl), isEmpty);
    expect(parseAblScoreboard(ablSchedule(league: 103), abl), isEmpty);
    expect(parseAblScoreboard(ablSchedule(status: 'Postponed'), abl), isEmpty);
    expect(() => parseAblStandings((bytes(ablStandings(2025)), 2026, false)),
        throwsFormatException);
    expect(ablSeasonYear(DateTime(2027, 1, 10)), 2026);
  });
  test(
      'standings cache is on-demand and preserves last verified table on failed refresh',
      () async {
    var calls = 0, bad = false;
    final service = SportsStandingsService(
        clock: () => DateTime(2026, 11, 2),
        client: MockClient((r) async {
          calls++;
          return http.Response(bad ? 'changed markup' : npbStandings(), 200);
        }));
    addTearDown(service.close);
    expect(calls, 0);
    final data = await service.load(npb);
    expect(data.hasRows, isTrue);
    expect(calls, 1);
    expect(identical(await service.load(npb), data), isTrue);
    bad = true;
    final failed = await service.load(npb, refresh: true);
    expect(failed.failed, isTrue);
    expect(failed.tables.first.rows.first.team.id, 'npb:t');
    expect(calls, 2);
  });
  test(
      'ABL empty preseason retries only previous season and caches labelled result',
      () async {
    final years = <String>[];
    final service = SportsStandingsService(
        clock: () => DateTime(2026, 11, 2),
        client: MockClient((r) async {
          final year = r.url.queryParameters['season']!;
          years.add(year);
          return http.Response(
              year == '2026' ? '"invalid"' : ablStandings(2025), 200);
        }));
    addTearDown(service.close);
    final failed = await service.load(abl);
    expect(failed.failed, isTrue);
    expect(years, ['2026']);
    service.close();
    years.clear();
    final available = SportsStandingsService(
        clock: () => DateTime(2026, 11, 2),
        client: MockClient((r) async {
          final year = r.url.queryParameters['season']!;
          years.add(year);
          return http.Response(
              year == '2026' ? '{"records":[]}' : ablStandings(2025), 200);
        }));
    addTearDown(available.close);
    final data = await available.load(abl);
    expect(data.previousSeason, isTrue);
    expect(data.season, '2025–2026');
    expect(data.tables.single.rows.length, 4);
    await available.load(abl);
    expect(years, ['2026', '2025']);
  });
  test('regional score responses stop at the bounded payload limit', () async {
    var chunksRead = 0;
    final service =
        SportsService.withClient(MockClient.streaming((request, body) async {
      Stream<List<int>> chunks() async* {
        for (var i = 0; i < 8; i++) {
          chunksRead++;
          yield List<int>.filled(512 * 1024, 32);
        }
      }

      return http.StreamedResponse(chunks(), 200);
    }), clock: () => DateTime(2026, 11, 2));
    expect(await service.gamesForDay([npb], DateTime(2026, 11, 2)), isEmpty);
    expect(chunksRead, 5);
  });
  test('NPB monthly and ABL season snapshots deduplicate adjacent-day requests',
      () async {
    for (final league in [npb, abl]) {
      var calls = 0;
      final service = SportsService.withClient(MockClient((r) async {
        calls++;
        return http.Response(league == npb ? npbSchedule() : ablSchedule(), 200,
            headers: {'content-type': 'text/html; charset=utf-8'});
      }), clock: () => DateTime(2026, 11, 2));
      final day =
          league == npb ? DateTime(2026, 10, 15) : DateTime(2026, 11, 19);
      await service.gamesForDay([league], day);
      expect(calls, 1);
      await service.gamesForDay([league], day);
      expect(calls, 1);
    }
  });
  test('minor-league levels are opt-in and read one day of their own league',
      () {
    final aaa = sportsLeagueById('baseball.aaa')!;
    for (final id in [
      'baseball.aaa',
      'baseball.aa',
      'baseball.aplus',
      'baseball.a'
    ]) {
      final league = sportsLeagueById(id)!;
      expect(kDefaultSportsLeagueIds, isNot(contains(id)), reason: id);
      expect(league.source, 'MLB StatsAPI', reason: id);
      expect(supportsSportsScoreboard(league), isTrue, reason: id);
      expect(supportsSportsSchedule(league), isTrue, reason: id);
    }
    final game = parseStatsApiScoreboard(minorsSchedule(), aaa).single;
    expect(game.id, 'aaa:815655');
    expect(game.home.id, 'aaa:1');
    expect(game.home.score, '3');
    expect(game.away.score, '5');
    expect(game.start, DateTime.utc(2026, 7, 1, 22, 35));
    expect(game.source, 'Triple-A');
    // Another league's club, a TBD start and a cancelled game are not fixtures.
    expect(parseStatsApiScoreboard(minorsSchedule(league: 103), aaa), isEmpty);
    expect(parseStatsApiScoreboard(minorsSchedule(tbd: true), aaa), isEmpty);
    expect(parseStatsApiScoreboard(minorsSchedule(status: 'Cancelled'), aaa),
        isEmpty);
    final day = statsApiScheduleUri(DateTime(2026, 7, 1), aaa);
    expect(day.queryParameters['date'], '2026-07-01');
    expect(day.queryParameters['sportId'], '11');
    expect(
        statsApiScheduleUri(DateTime(2026, 7, 1), abl)
            .queryParameters['season'],
        '2026');
  });
  test('a level asks for all its leagues and reads one table per division', () {
    final aaa = sportsLeagueById('baseball.aaa')!;
    final request = (
      league: aaa,
      now: DateTime(2026, 11, 2),
      year: 2026,
      previous: false
    );
    final uri = kStandingsFeeds['baseball.aaa']!.uri(request);
    expect(uri.queryParameters['leagueId'], '112,117');
    expect(uri.queryParameters['season'], '2026');
    final table = parseStatsApiStandings(bytes(minorsStandings()), aaa, 2026);
    expect(table.tables.map((t) => t.name),
        ['International League East', 'International League West']);
    expect(table.tables.first.rows.first.team.id, 'aaa:1');
    expect(table.tables.first.rows.first.position, 1);
    expect(table.tables.first.rows.first.stats['gamesPlayed'], '12');
    expect(table.tables.last.rows.length, 4);
    expect(table.season, '2026');
    expect(() => parseStatsApiStandings(bytes(minorsStandings()), aaa, 2025),
        throwsFormatException);
    expect(
        kStandingsFeeds['baseball.abl']!.uri((
          league: abl,
          now: DateTime(2026, 11, 2),
          year: 2026,
          previous: false
        )).queryParameters['leagueId'],
        '595');
  });
  test('every minor level lists its teams from its table or its directory',
      () {
    for (final (id, sport, league) in [
      ('baseball.aaa', 11, 117),
      ('baseball.aa', 12, 113),
      ('baseball.aplus', 13, 126),
      ('baseball.a', 14, 110),
    ]) {
      final level = sportsLeagueById(id)!;
      for (final division in [true, false]) {
        final table = parseStatsApiStandings(
            bytes(levelStandings(sport, league, division: division)),
            level,
            2026);
        final rows = table.tables.expand((t) => t.rows).toList();
        expect(rows, hasLength(4), reason: '$id division=$division');
        expect(rows.first.position, 1, reason: '$id division=$division');
        expect(table.tables.single.name,
            division ? 'League $league East' : 'League $league',
            reason: '$id division=$division');
      }
      expect(statsApiTeamsUri(level, 2026).queryParameters['sportId'], '$sport',
          reason: id);
      final directory = parseStatsApiTeamDirectory(
          bytes(levelDirectory(sport, league)), level, 2026);
      expect(directory.directory, isTrue, reason: id);
      expect(directory.tables.single.rows, hasLength(4), reason: id);
    }
  });
  test(
      'the team picker falls back to the level directory when a table is empty',
      () async {
    final requested = <Uri>[];
    final service = SportsStandingsService(
        clock: () => DateTime(2026, 11, 2),
        client: MockClient((r) async {
          requested.add(r.url);
          if (r.url.path.endsWith('/standings')) {
            return http.Response('{"records":[]}', 200);
          }
          return http.Response(levelDirectory(13, 126), 200);
        }));
    addTearDown(service.close);
    final level = sportsLeagueById('baseball.aplus')!;
    expect((await service.load(level)).hasRows, isFalse);
    final directory = await service.teamDirectory(level);
    expect(directory.hasRows, isTrue);
    expect(directory.tables.single.rows, hasLength(4));
    expect(requested.last.queryParameters['sportId'], '13');
  });
  test('a minor level makes one fixture request per day of the window',
      () async {
    var calls = 0;
    final service = SportsService.withClient(MockClient((r) async {
      calls++;
      expect(r.url.queryParameters['sportId'], '11');
      return http.Response(minorsSchedule(), 200);
    }), clock: () => DateTime(2026, 7, 1, 12));
    await service.gamesForDay([sportsLeagueById('baseball.aaa')!],
        DateTime(2026, 7, 1));
    // The local day and the two beside it, each asked once.
    expect(calls, 3);
  });
}
