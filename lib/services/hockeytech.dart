import 'dart:convert';
import 'dart:typed_data';

import '../models/sports.dart';
import '../models/standings.dart';

/// One competition on the HockeyTech (LeagueStat) feed: the client code its
/// own site uses, that site's public key, the prefix its club and game ids
/// carry, and the name shown as the source.
///
/// The keys are the ones the leagues' own stat pages load; they are public and
/// per league, so a league is data here rather than a branch in the parser.
typedef HockeyTechScope = ({
  String code,
  String key,
  String prefix,
  String name,
});

/// Every competition this app reads from HockeyTech, by league id.
///
/// These were guide-only leagues until this feed was wired: their ids are
/// unchanged so a saved selection and an existing card still match.
const Map<String, HockeyTechScope> kHockeyTechScopes = {
  'guide.ahl': (
    code: 'ahl',
    key: '50c2cd9b5e18e390',
    prefix: 'ahl',
    name: 'AHL'
  ),
  'guide.whl': (
    code: 'whl',
    key: 'f1aa699db3d81487',
    prefix: 'whl',
    name: 'WHL'
  ),
  'guide.echl': (
    code: 'echl',
    key: '2c2b89ea7345cae8',
    prefix: 'echl',
    name: 'ECHL'
  ),
  'guide.sphl': (
    code: 'sphl',
    key: '8fa10d218c49ec96',
    prefix: 'sphl',
    name: 'SPHL'
  ),
};

/// The scope of [league], or null when this feed does not read it.
HockeyTechScope? hockeyTechScopeFor(SportsLeague league) =>
    kHockeyTechScopes[league.id];

Uri _feed(HockeyTechScope scope, Map<String, String> query) =>
    Uri.https('lscluster.hockeytech.com', '/feed/index.php', {
      'feed': 'modulekit',
      'key': scope.key,
      'client_code': scope.code,
      'fmt': 'json',
      'lang': 'en',
      ...query,
    });

/// A month of [scope]'s fixtures.
///
/// The feed answers a season at a time, or a calendar month of the current
/// season when asked for one, and it stamps each game with the venue's own UTC
/// offset. A month is therefore one request for every day in it, which is how
/// the monthly cache window reuses it.
Uri hockeyTechScheduleUri(DateTime date, SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  if (scope == null) throw const FormatException('Unknown HockeyTech league');
  return _feed(scope, {
    'view': 'schedule',
    'month': date.month.toString().padLeft(2, '0'),
  });
}

/// Every club of the league this season, for the team panel.
Uri hockeyTechTeamsUri(SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  if (scope == null) throw const FormatException('Unknown HockeyTech league');
  return _feed(scope, {'view': 'teamsbyseason'});
}

/// The league table, by conference (the publisher's own grouping).
Uri hockeyTechStandingsUri(SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  if (scope == null) throw const FormatException('Unknown HockeyTech league');
  return _feed(scope, {
    'view': 'statviewtype',
    'stat': 'conference',
    'type': 'standings',
  });
}

/// The published result states: 1 not started, 2 in progress, 3 unofficial
/// final, 4 final.
GameState? _state(String? status) => switch (status) {
      '1' => GameState.pre,
      '2' => GameState.live,
      '3' || '4' => GameState.post,
      _ => null,
    };

/// The feed's kickoff carries the venue's offset (`19:00:00-06:00`). A stamp
/// without one is not a start time this app can place, so it is dropped rather
/// than guessed.
DateTime? _start(Object? stamp) {
  if (stamp is! String || stamp.length < 20 || !stamp.contains('T')) return null;
  final tail = stamp.substring(stamp.indexOf('T'));
  if (!RegExp(r'(Z|[+-]\d{2}:\d{2})$').hasMatch(tail)) return null;
  return DateTime.tryParse(stamp)?.toUtc();
}

SportsTeam? _team(HockeyTechScope scope, Map row, String side,
    {String? score}) {
  final id = '${row['${side}_team'] ?? ''}';
  final name = '${row['${side}_team_name'] ?? ''}'.trim();
  if (id.isEmpty || id == 'null' || name.isEmpty) return null;
  final nickname = '${row['${side}_team_nickname'] ?? ''}'.trim();
  final city = '${row['${side}_team_city'] ?? ''}'.trim();
  return SportsTeam(
      id: '${scope.prefix}:$id',
      name: name,
      shortName: nickname.isEmpty ? name : nickname,
      abbreviation: '${row['${side}_team_code'] ?? ''}'.trim(),
      location: city.isEmpty ? null : city,
      logoUrl: 'https://assets.leaguestat.com/${scope.code}/logos/$id.png',
      score: score);
}

/// Fixtures from one month of the feed. Each row names both clubs, the venue
/// and its published state, so a final score is read only when the feed has
/// finished the game.
List<SportsGame> parseHockeyTechScoreboard(String body, SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  if (scope == null) return const <SportsGame>[];
  final root = jsonDecode(body);
  final site = root is Map ? root['SiteKit'] : null;
  final rows = site is Map ? site['Schedule'] : null;
  if (rows is! List) {
    throw const FormatException('Invalid HockeyTech schedule');
  }
  final games = <SportsGame>[], seen = <String>{};
  for (final row in rows) {
    if (row is! Map) continue;
    final id = '${row['id'] ?? ''}';
    final state = _state('${row['status'] ?? ''}');
    final start = _start(row['GameDateISO8601']);
    if (id.isEmpty || state == null || start == null) continue;
    final playing = state != GameState.pre;
    final homeGoals = playing ? int.tryParse('${row['home_goal_count']}') : null;
    final awayGoals =
        playing ? int.tryParse('${row['visiting_goal_count']}') : null;
    final home = _team(scope, row, 'home', score: homeGoals?.toString());
    final away = _team(scope, row, 'visiting', score: awayGoals?.toString());
    if (home == null || away == null || home.id == away.id) continue;
    if (!seen.add(id)) continue;
    final venue = '${row['venue_name'] ?? ''}'.trim();
    final status = '${row['game_status'] ?? ''}'.trim();
    games.add(SportsGame(
        id: '${scope.prefix}:$id',
        league: league,
        start: start,
        state: state,
        statusText: status.isNotEmpty
            ? status
            : state == GameState.post
                ? 'Final'
                : state == GameState.live
                    ? 'Live'
                    : 'Scheduled',
        home: home,
        away: away,
        venue: venue.isEmpty ? null : venue,
        source: scope.name));
  }
  return games;
}

/// One club row of [scope]'s own table. Hockey tables rank by points, so the
/// row carries the record the league publishes and the goal difference it
/// implies; there is no games-behind column to invent.
StandingTeam? _standing(HockeyTechScope scope, Map row) {
  final id = '${row['team_id'] ?? ''}';
  final name = '${row['name'] ?? ''}'.trim();
  final rank = int.tryParse('${row['rank'] ?? ''}');
  final played = int.tryParse('${row['games_played'] ?? ''}');
  final wins = int.tryParse('${row['wins'] ?? ''}');
  final losses = int.tryParse('${row['losses'] ?? ''}');
  final otLosses = (int.tryParse('${row['ot_losses'] ?? ''}') ?? 0) +
      (int.tryParse('${row['shootout_losses'] ?? ''}') ?? 0);
  final points = int.tryParse('${row['points'] ?? ''}');
  if (id.isEmpty ||
      id == 'null' ||
      name.isEmpty ||
      rank == null ||
      rank < 1 ||
      rank > 24 ||
      played == null ||
      played < 0 ||
      played > 82 ||
      wins == null ||
      wins < 0 ||
      losses == null ||
      losses < 0 ||
      points == null ||
      points < 0) {
    throw const FormatException('Invalid HockeyTech team');
  }
  final goalsFor = int.tryParse('${row['goals_for'] ?? ''}');
  final goalsAgainst = int.tryParse('${row['goals_against'] ?? ''}');
  final code = '${row['team_code'] ?? ''}'.trim();
  final nickname = '${row['nickname'] ?? ''}'.trim();
  final city = '${row['city'] ?? ''}'.trim();
  return StandingTeam(
      SportsTeam(
          id: '${scope.prefix}:$id',
          name: name,
          shortName: nickname.isEmpty ? name : nickname,
          abbreviation: code,
          location: city.isEmpty ? null : city,
          logoUrl: 'https://assets.leaguestat.com/${scope.code}/logos/$id.png'),
      {
        'gamesPlayed': '$played',
        'wins': '$wins',
        'losses': '$losses',
        'otLosses': '$otLosses',
        'points': '$points',
        if (goalsFor != null && goalsAgainst != null)
          'pointDifferential': '${goalsFor - goalsAgainst}',
      },
      rank);
}

/// The league's tables, in the groups the publisher names. Header rows (a
/// conference label and nothing else) open each group and are not rows.
LeagueStandings parseHockeyTechStandings(
    Uint8List bytes, SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  final root = jsonDecode(utf8.decode(bytes));
  final site = root is Map ? root['SiteKit'] : null;
  final rows = site is Map ? site['Statviewtype'] : null;
  if (scope == null || rows is! List) {
    throw const FormatException('Invalid HockeyTech standings');
  }
  final groups = <String, List<StandingTeam>>{}, order = <String>[];
  final seen = <String>{};
  for (final row in rows) {
    if (row is! Map) continue;
    if (!row.containsKey('rank')) continue;
    final standing = _standing(scope, row);
    if (standing == null) continue;
    if (!seen.add(standing.team.id)) {
      throw const FormatException('Duplicate HockeyTech team');
    }
    final label = '${row['conference_name'] ?? ''}'.trim().isNotEmpty
        ? '${row['conference_name']}'.trim()
        : '${row['division_name'] ?? ''}'.trim().isNotEmpty
            ? '${row['division_name']}'.trim()
            : scope.name;
    if (!groups.containsKey(label)) order.add(label);
    (groups[label] ??= []).add(standing);
  }
  final tables = <StandingTable>[];
  for (final label in order) {
    final table = groups[label]!;
    if (table.length < 4 || table.length > 24) {
      throw const FormatException('Incomplete HockeyTech table');
    }
    table.sort((a, b) => a.position!.compareTo(b.position!));
    tables.add(StandingTable(label, table));
  }
  return LeagueStandings(tables: tables, sourceName: scope.name);
}

/// Every club of the league, for the team panel and for following a club.
LeagueStandings parseHockeyTechTeams(Uint8List bytes, SportsLeague league) {
  final scope = hockeyTechScopeFor(league);
  final root = jsonDecode(utf8.decode(bytes));
  final site = root is Map ? root['SiteKit'] : null;
  final rows = site is Map ? site['Teamsbyseason'] : null;
  if (scope == null || rows is! List) {
    throw const FormatException('Invalid HockeyTech teams');
  }
  final teams = <StandingTeam>[], seen = <String>{};
  for (final row in rows) {
    if (row is! Map) continue;
    final id = '${row['id'] ?? ''}';
    final name = '${row['name'] ?? ''}'.trim();
    if (id.isEmpty || id == 'null' || name.isEmpty) continue;
    final team = SportsTeam(
        id: '${scope.prefix}:$id',
        name: name,
        shortName: '${row['nickname'] ?? ''}'.trim().isEmpty
            ? name
            : '${row['nickname']}'.trim(),
        abbreviation: '${row['code'] ?? ''}'.trim(),
        location: '${row['city'] ?? ''}'.trim().isEmpty
            ? null
            : '${row['city']}'.trim(),
        logoUrl: '${row['team_logo_url'] ?? ''}'.trim().isEmpty
            ? 'https://assets.leaguestat.com/${scope.code}/logos/$id.png'
            : '${row['team_logo_url']}'.trim());
    if (!seen.add(team.id)) continue;
    teams.add(StandingTeam(team, const {}, null));
  }
  if (teams.length < 4 || teams.length > 40) {
    throw const FormatException('Incomplete HockeyTech directory');
  }
  teams.sort((a, b) => a.team.name.compareTo(b.team.name));
  return LeagueStandings(
      tables: [StandingTable('${scope.name} teams', teams)],
      directory: true,
      sourceName: scope.name);
}
