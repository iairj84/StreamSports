/// Provider-neutral sports models shared by schedule, score and guide adapters. Store
/// times in UTC and convert only for display.
library;

import 'channel.dart';
import 'epg_program.dart';

part 'motorsport_leagues.dart';

/// Team sports are two sides with a score. The others are "event sports":
/// ESPN lists athletes instead of teams, so they get their own parsing and
/// cards (see [SportsEventInfo]).
enum SportsKind {
  /// A current guide programme; no invented teams, score or live timing.
  broadcast,
  team,

  /// One multi-day tournament per event, a leaderboard of 70-150 players.
  golf,

  /// One event per race weekend; each session (qualifying, sprint, race)
  /// becomes its own card.
  racing,

  /// One event per fight card; the main event's two fighters play the part
  /// of the two teams.
  fight,

  /// One event per tournament; each main-draw singles match is its own card,
  /// the two players playing the part of the two teams (score = sets won).
  tennis,
}

class SportsLeague {
  const SportsLeague({
    required this.id,
    required this.espnPath,
    required this.name,
    required this.shortName,
    required this.logoUrl,
    this.soccer = false,
    this.region,
    this.hasStandings = true,
    this.kind = SportsKind.team,
    this.seriesPhrases = const [],
    this.source = 'ESPN',
    this.allowSportOnlySuggestions = true,
    this.enabledByDefault = true,
    this.espnGroup,
    this.rankedOnly = false,
  });

  final SportsKind kind;
  final String source;

  /// Some competitions are mostly carried on event streams. A generic
  /// "football" programme is not useful evidence of their availability.
  /// Exact fixtures, listed broadcasters and league-specific suggestions
  /// remain eligible when this is false.
  final bool allowSportOnlySuggestions;

  /// Optional regional feeds remain selectable without adding startup requests
  /// for viewers who have not enabled them.
  final bool enabledByDefault;

  /// ESPN `groups` filter: a college conference id (`8` is the SEC) or another
  /// provider grouping. Null fetches the whole competition.
  final String? espnGroup;

  /// Keep only games involving a ranked (top 25) side — a poll view, not a
  /// separate feed: ESPN returns the same scoreboard with poll positions.
  final bool rankedOnly;

  /// Event sports: how channels and guide titles name the series ("formula
  /// 1", "nascar", "pga tour"), lower-case — the channel matcher's fallback
  /// when no channel names the event itself.
  final List<String> seriesPhrases;

  /// The full competition a conference or poll pick narrows, else null. A pick
  /// never adds coverage — showing it replaces its full list, and showing the
  /// full list already covers every pick.
  String? get parentLeagueId => switch (espnPath) {
        'football/college-football' when espnGroup != null || rankedOnly =>
          'college-football',
        'basketball/mens-college-basketball'
            when espnGroup != null || rankedOnly =>
          'basketball.mens-college-basketball',
        _ => null,
      };

  /// Golf and racing — no two sides, a leaderboard instead.
  bool get isField =>
      kind == SportsKind.golf ||
      kind == SportsKind.racing ||
      kind == SportsKind.broadcast;

  /// Stable id stored in prefs (`nhl`, `eng.1`, ...).
  final String id;

  /// `{sport}/{league}` segment of ESPN's site API.
  final String espnPath;
  final String name;
  final String shortName;
  final String logoUrl;

  /// Soccer reads "Home vs Away" and shows a minute clock; North American
  /// leagues read "Away at Home".
  final bool soccer;

  /// Bank leagues only: the League manager's group heading (English, shown
  /// through `tr`). Null for the base leagues.
  final String? region;

  /// Whether the provider supplies a league table. A team directory may still
  /// be available for cups and competitions without a single table.
  final bool hasStandings;

  bool get isBase => region == null;

  /// The same competition as a channel-guide card.
  ///
  /// A competition that publishes scores can still be discovered from the
  /// guide: the card names the programme it found, not two placeholder clubs.
  /// It keeps its id, which is what attaches the programme to the
  /// competition's own fixtures.
  SportsLeague withGuideCard() => SportsLeague(
        id: id,
        espnPath: espnPath,
        name: name,
        shortName: shortName,
        logoUrl: logoUrl,
        soccer: soccer,
        region: region,
        hasStandings: false,
        kind: SportsKind.broadcast,
        seriesPhrases: seriesPhrases,
        source: 'Channel guide',
        allowSportOnlySuggestions: allowSportOnlySuggestions,
        enabledByDefault: enabledByDefault,
        espnGroup: espnGroup,
        rankedOnly: rankedOnly,
      );

  /// The same competition with a different card logo — used when the
  /// provider's own channel artwork is a better picture of what a card opens
  /// than the league's mark.
  SportsLeague withLogo(String logoUrl) => SportsLeague(
        id: id,
        espnPath: espnPath,
        name: name,
        shortName: shortName,
        logoUrl: logoUrl,
        soccer: soccer,
        region: region,
        hasStandings: hasStandings,
        kind: kind,
        seriesPhrases: seriesPhrases,
        source: source,
        allowSportOnlySuggestions: allowSportOnlySuggestions,
        enabledByDefault: enabledByDefault,
        espnGroup: espnGroup,
        rankedOnly: rankedOnly,
      );
}

/// Minor professional and major-junior hockey.
///
/// The leagues publish their games, clubs and tables through HockeyTech
/// (LeagueStat), the platform behind their own sites, so they are scored
/// competitions rather than channel guide entries. Their ids are the ones
/// these leagues had as guide entries, so a saved selection still matches.
const List<SportsLeague> kHockeyTechLeagues = [
  SportsLeague(
      id: 'guide.ahl',
      espnPath: 'hockey/guide',
      name: 'American Hockey League',
      shortName: 'AHL',
      logoUrl: '',
      source: 'HockeyTech'),
  SportsLeague(
      id: 'guide.whl',
      espnPath: 'hockey/guide',
      name: 'Western Hockey League',
      shortName: 'WHL',
      logoUrl: '',
      source: 'HockeyTech',
      enabledByDefault: false),
  SportsLeague(
      id: 'guide.echl',
      espnPath: 'hockey/guide',
      name: 'ECHL',
      shortName: 'ECHL',
      logoUrl: '',
      source: 'HockeyTech',
      enabledByDefault: false),
  SportsLeague(
      id: 'guide.sphl',
      espnPath: 'hockey/guide',
      name: 'Southern Professional Hockey League',
      shortName: 'SPHL',
      logoUrl: '',
      source: 'HockeyTech',
      enabledByDefault: false),
];

/// Known guide competitions stay visible even when no broadcast is airing.
/// They read the existing EPG snapshot and never query a scoreboard.
const List<SportsLeague> kGuideSportsLeagues = [
  SportsLeague(
      id: 'guide.euroleague',
      espnPath: 'basketball/guide',
      name: 'EuroLeague on TV',
      shortName: 'EuroLeague',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.eurocup',
      espnPath: 'basketball/guide',
      name: 'EuroCup basketball on TV',
      shortName: 'EuroCup',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  // A competition added after a viewer already has the app stays off until
  // they add it: only the guide leagues that predate them join a list on its
  // own.
  SportsLeague(
      id: 'guide.world-juniors',
      espnPath: 'hockey/guide',
      name: 'World Juniors on TV',
      shortName: 'World Juniors',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      enabledByDefault: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.iihf',
      espnPath: 'hockey/guide',
      name: 'IIHF World Championship on TV',
      shortName: 'IIHF Worlds',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      enabledByDefault: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.cfl',
      espnPath: 'football/guide',
      name: 'CFL on TV',
      shortName: 'CFL',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      enabledByDefault: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.aflw',
      espnPath: 'australian-football/guide',
      name: 'AFL Women’s on TV',
      shortName: 'AFLW',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.ekstraklasa',
      espnPath: 'soccer/guide',
      name: 'Polish Ekstraklasa on TV',
      shortName: 'Ekstraklasa',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.wwe',
      espnPath: 'wrestling/guide',
      name: 'WWE on TV',
      shortName: 'WWE',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.aew',
      espnPath: 'wrestling/guide',
      name: 'All Elite Wrestling on TV',
      shortName: 'AEW',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.tna',
      espnPath: 'wrestling/guide',
      name: 'TNA Wrestling on TV',
      shortName: 'TNA',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.climbing',
      espnPath: 'climbing/guide',
      name: 'Sport climbing on TV',
      shortName: 'Climbing',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.gymnastics',
      espnPath: 'gymnastics/guide',
      name: 'Gymnastics on TV',
      shortName: 'Gymnastics',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.cyclocross',
      espnPath: 'cycling/guide',
      name: 'Cyclocross on TV',
      shortName: 'Cyclocross',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.racing',
      espnPath: 'racing/guide',
      name: 'Motorsport · live TV coverage',
      shortName: 'Motorsport',
      logoUrl: '',
      kind: SportsKind.broadcast,
      region: 'Motorsport',
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.mma',
      espnPath: 'mma/guide',
      name: 'MMA events',
      shortName: 'MMA events',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.one',
      espnPath: 'mma/guide',
      name: 'ONE Championship',
      shortName: 'ONE Championship',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.muay-thai',
      espnPath: 'mma/guide',
      name: 'Muay Thai & kickboxing',
      shortName: 'Muay Thai & kickboxing',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.boxing',
      espnPath: 'boxing/guide',
      name: 'Boxing',
      shortName: 'Boxing',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.poker',
      espnPath: 'poker/guide',
      name: 'Poker',
      shortName: 'Poker',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.npb',
      espnPath: 'baseball/guide',
      name: 'NPB · Japanese baseball',
      shortName: 'NPB',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.kbo',
      espnPath: 'baseball/guide',
      name: 'KBO · Korean baseball',
      shortName: 'KBO',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.cpbl',
      espnPath: 'baseball/guide',
      name: 'CPBL · Taiwanese baseball',
      shortName: 'CPBL',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.darts',
      espnPath: 'darts/guide',
      name: 'Darts on TV',
      shortName: 'Darts',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.esports',
      espnPath: 'esports/guide',
      name: 'Esports on TV',
      shortName: 'Esports',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.action-sports',
      espnPath: 'action-sports/guide',
      name: 'Action sports on TV',
      shortName: 'Action sports',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.billiards',
      espnPath: 'billiards/guide',
      name: 'Snooker & pool on TV',
      shortName: 'Snooker & pool',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.bowling',
      espnPath: 'bowling/guide',
      name: 'Bowling on TV',
      shortName: 'Bowling',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.badminton',
      espnPath: 'badminton/guide',
      name: 'Badminton on TV',
      shortName: 'Badminton',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.table-tennis',
      espnPath: 'table-tennis/guide',
      name: 'Table tennis on TV',
      shortName: 'Table tennis',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.baseball',
      espnPath: 'baseball/guide',
      name: 'Asian baseball on TV',
      shortName: 'Asian baseball',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.netball',
      espnPath: 'netball/guide',
      name: 'Netball on TV',
      shortName: 'Netball',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.handball',
      espnPath: 'handball/guide',
      name: 'Handball on TV',
      shortName: 'Handball',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.squash',
      espnPath: 'squash/guide',
      name: 'Squash on TV',
      shortName: 'Squash',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.padel',
      espnPath: 'padel/guide',
      name: 'Padel on TV',
      shortName: 'Padel',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.pickleball',
      espnPath: 'pickleball/guide',
      name: 'Pickleball on TV',
      shortName: 'Pickleball',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.taekwondo',
      espnPath: 'taekwondo/guide',
      name: 'Taekwondo on TV',
      shortName: 'Taekwondo',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.sailing',
      espnPath: 'sailing/guide',
      name: 'Sailing on TV',
      shortName: 'Sailing',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.triathlon',
      espnPath: 'triathlon/guide',
      name: 'Triathlon on TV',
      shortName: 'Triathlon',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.cycling',
      espnPath: 'cycling/guide',
      name: 'Cycling on TV',
      shortName: 'Cycling',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.field-hockey',
      espnPath: 'field-hockey/guide',
      name: 'Field hockey on TV',
      shortName: 'Field hockey',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.sumo',
      espnPath: 'sumo/guide',
      name: 'Sumo on TV',
      shortName: 'Sumo',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.skating',
      espnPath: 'skating/guide',
      name: 'Ice skating on TV',
      shortName: 'Ice skating',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.skiing',
      espnPath: 'skiing/guide',
      name: 'Skiing on TV',
      shortName: 'Skiing',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
  SportsLeague(
      id: 'guide.basketball',
      espnPath: 'basketball/guide',
      name: 'FIBA 3×3 basketball on TV',
      shortName: 'FIBA 3×3 basketball',
      logoUrl: '',
      kind: SportsKind.broadcast,
      hasStandings: false,
      source: 'Channel guide'),
];

const kLiveRugbyLeague = SportsLeague(
    id: 'rugby.live',
    espnPath: 'rugby/all',
    name: 'Rugby · live matches',
    shortName: 'Live rugby',
    logoUrl: '',
    hasStandings: false);
const kAutomaticSportsLeagues = [...kGuideSportsLeagues, kLiveRugbyLeague];

bool matchesSportsLeague(SportsLeague league, String? filter) =>
    filter == null ||
    league.id == filter ||
    // RedZone belongs to the NFL section, so filtering to the NFL keeps it.
    (filter == 'nfl' && league.id == kNflRedZoneLeague.id) ||
    (filter == 'rugby.live' && league.espnPath.startsWith('rugby/'));

/// True when two league ids name one competition through different picks: a
/// college conference or poll view and the full list it narrows. A followed
/// team belongs to the competition, not to the view it was added from.
bool sameSportsCompetition(String a, String b) {
  if (a == b) return true;
  final first = sportsLeagueById(a), second = sportsLeagueById(b);
  if (first == null || second == null) return false;
  return first.parentLeagueId == b || second.parentLeagueId == a;
}

/// NFL RedZone is a channel, not a competition: it gets a card of its own on
/// the NFL's day rather than a place in the scoreboard, and it is never
/// offered in the League manager.
const kNflRedZoneLeague = SportsLeague(
    id: 'redzone',
    espnPath: 'football/nfl',
    name: 'NFL RedZone',
    shortName: 'RedZone',
    logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/nfl.png',
    kind: SportsKind.broadcast,
    hasStandings: false,
    source: 'RedZone',
    enabledByDefault: false);

/// How a playlist names the channel, for both the card and its picker.
final redZoneChannelName = RegExp(r'\bred\s*zone\b', caseSensitive: false);

/// The channel a RedZone card opens: the viewer's own choice, else the first
/// channel in the playlist named for it.
Channel? redZoneChannelOf(Iterable<Channel> channels, String? chosenId) {
  if (chosenId != null) {
    for (final channel in channels) {
      if (channel.id == chosenId) return channel;
    }
  }
  for (final channel in channels) {
    if (redZoneChannelName.hasMatch(channel.name)) return channel;
  }
  return null;
}

/// RedZone's own card: a channel rather than a fixture, so it carries the
/// provider's artwork and reads as live on the day itself.
SportsGame nflRedZoneGame(DateTime day,
    {String? logoUrl, bool today = true}) {
  final league = logoUrl != null && logoUrl.isNotEmpty
      ? kNflRedZoneLeague.withLogo(logoUrl)
      : kNflRedZoneLeague;
  final side = SportsTeam(
      id: '',
      name: kNflRedZoneLeague.name,
      shortName: 'RedZone',
      abbreviation: 'RZ');
  return SportsGame(
      id: 'redzone:${day.year}-${day.month}-${day.day}',
      league: league,
      // 1 PM ET; the fixed offset matches how the service reads ESPN's day.
      start: DateTime.utc(day.year, day.month, day.day, 18).toLocal(),
      state: today ? GameState.live : GameState.pre,
      statusText: today ? 'Live · RedZone' : 'Sundays · 1 PM ET',
      home: side,
      away: side,
      source: 'RedZone',
      event: SportsEventInfo(
          title: kNflRedZoneLeague.name, venue: 'Sundays from 1 PM ET'),
      broadcasts: const ['NFL RedZone']);
}

/// One ESPN event can arrive twice: a conference feed and its poll (Top 25)
/// view publish the same scoreboard row. Keep one card per game, preferring the
/// conference's own label over the poll view's.
///
/// Keyed on the fixture — both participants and the kickoff time — rather than
/// on the provider's event id. The two views do not always agree on that id;
/// when they disagree, an id-keyed dedupe keeps both copies and the same game
/// renders twice. Entries with no two named sides (a race, a round, a fight
/// card) have no fixture to compare and fall back to the id.
List<SportsGame> dedupeSportsEvents(Iterable<SportsGame> games) {
  final kept = <String, SportsGame>{};
  for (final game in games) {
    final key = _fixtureKeyOf(game) ?? '${game.league.espnPath}:${game.id}';
    final seen = kept[key];
    if (seen == null || (seen.league.rankedOnly && !game.league.rankedOnly)) {
      kept[key] = game;
    }
  }
  return kept.values.toList();
}

/// Two named sides at one kickoff, independent of which feed carried the row.
/// Team ids repeat across sports (every ESPN sport has its own team 5 at
/// overlapping kickoff times), so the sport scopes the key: a fixture reached
/// through a conference and through the sport's own scoreboard is still one
/// fixture, but unrelated same-id pairs in other sports are not.
String? _fixtureKeyOf(SportsGame game) {
  final home = game.home.id, away = game.away.id;
  if (home.isEmpty || away.isEmpty || home == away) return null;
  final pair = [home, away]..sort();
  final sport = game.league.espnPath.split('/').first;
  return '$sport:${game.start.toUtc().toIso8601String()}:${pair.first}>${pair.last}';
}

/// The base leagues — always available in the League manager, in the
/// default order. Extra leagues come from [kSportsLeagueBank].
const List<SportsLeague> kSportsLeagues = [
  SportsLeague(
      id: 'nhl',
      espnPath: 'hockey/nhl',
      name: 'NHL',
      shortName: 'NHL',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/nhl.png'),
  SportsLeague(
      id: 'nfl',
      espnPath: 'football/nfl',
      name: 'NFL',
      shortName: 'NFL',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/nfl.png'),
  SportsLeague(
      id: 'nba',
      espnPath: 'basketball/nba',
      name: 'NBA',
      shortName: 'NBA',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/nba.png'),
  SportsLeague(
      id: 'mlb',
      espnPath: 'baseball/mlb',
      name: 'MLB',
      shortName: 'MLB',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/mlb.png'),
  SportsLeague(
      id: 'college-football',
      espnPath: 'football/college-football',
      name: 'College Football',
      shortName: 'NCAAF',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png'),
  SportsLeague(
      id: 'wnba',
      espnPath: 'basketball/wnba',
      name: 'WNBA',
      shortName: 'WNBA',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/wnba.png'),
  SportsLeague(
      id: 'usa.1',
      espnPath: 'soccer/usa.1',
      name: 'MLS',
      shortName: 'MLS',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/19.png',
      soccer: true),
  SportsLeague(
      id: 'eng.1',
      espnPath: 'soccer/eng.1',
      name: 'Premier League',
      shortName: 'EPL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/23.png',
      soccer: true),
  SportsLeague(
      id: 'uefa.champions',
      espnPath: 'soccer/uefa.champions',
      name: 'Champions League',
      shortName: 'UCL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2.png',
      soccer: true),
  SportsLeague(
      id: 'esp.1',
      espnPath: 'soccer/esp.1',
      name: 'LaLiga',
      shortName: 'LaLiga',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/15.png',
      soccer: true),
  SportsLeague(
      id: 'ger.1',
      espnPath: 'soccer/ger.1',
      name: 'Bundesliga',
      shortName: 'BUN',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/10.png',
      soccer: true),
  SportsLeague(
      id: 'ita.1',
      espnPath: 'soccer/ita.1',
      name: 'Serie A',
      shortName: 'SA',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/12.png',
      soccer: true),
  SportsLeague(
      id: 'fra.1',
      espnPath: 'soccer/fra.1',
      name: 'Ligue 1',
      shortName: 'L1',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/9.png',
      soccer: true),
  ...kHockeyTechLeagues,
  ...kAutomaticSportsLeagues,
];

/// Existing default coverage; optional feeds require an explicit selection.
final List<String> kDefaultSportsLeagueIds = List.unmodifiable({
  for (final league in [...kSportsLeagues, ...kSportsLeagueBank])
    if (league.enabledByDefault) league.id,
});

/// College picks: an ESPN conference is just another `groups` value, so each
/// one is a selectable league that narrows the same scoreboard. Poll entries
/// narrow it further to games with a ranked side.
const List<SportsLeague> kCollegeGroupLeagues = [
  SportsLeague(
      id: 'college-football.acc',
      espnPath: 'football/college-football',
      name: 'ACC Football',
      shortName: 'ACC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '1'),
  SportsLeague(
      id: 'college-football.big12',
      espnPath: 'football/college-football',
      name: 'Big 12 Football',
      shortName: 'Big 12',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '4'),
  SportsLeague(
      id: 'college-football.bigten',
      espnPath: 'football/college-football',
      name: 'Big Ten Football',
      shortName: 'Big Ten',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '5'),
  SportsLeague(
      id: 'college-football.sec',
      espnPath: 'football/college-football',
      name: 'SEC Football',
      shortName: 'SEC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '8'),
  SportsLeague(
      id: 'college-football.pac12',
      espnPath: 'football/college-football',
      name: 'Pac-12 Football',
      shortName: 'Pac-12',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '9'),
  SportsLeague(
      id: 'college-football.cusa',
      espnPath: 'football/college-football',
      name: 'Conference USA Football',
      shortName: 'CUSA',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '12'),
  SportsLeague(
      id: 'college-football.mwc',
      espnPath: 'football/college-football',
      name: 'Mountain West Football',
      shortName: 'MWC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '17'),
  SportsLeague(
      id: 'basketball.acc',
      espnPath: 'basketball/mens-college-basketball',
      name: 'ACC Basketball',
      shortName: 'ACC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '2'),
  SportsLeague(
      id: 'basketball.atlantic10',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Atlantic 10 Basketball',
      shortName: 'A-10',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '3'),
  SportsLeague(
      id: 'basketball.bigeast',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Big East Basketball',
      shortName: 'Big East',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '4'),
  SportsLeague(
      id: 'basketball.bigten',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Big Ten Basketball',
      shortName: 'Big Ten',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '7'),
  SportsLeague(
      id: 'basketball.big12',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Big 12 Basketball',
      shortName: 'Big 12',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '8'),
  SportsLeague(
      id: 'basketball.mwc',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Mountain West Basketball',
      shortName: 'MWC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '21'),
  SportsLeague(
      id: 'basketball.sec',
      espnPath: 'basketball/mens-college-basketball',
      name: 'SEC Basketball',
      shortName: 'SEC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Conference',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      espnGroup: '23'),
  SportsLeague(
      id: 'college-football.top25',
      espnPath: 'football/college-football',
      name: 'Top 25 Football',
      shortName: 'CFB Top 25',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-football-college.png',
      region: 'Top 25',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      rankedOnly: true),
  SportsLeague(
      id: 'basketball.mens-college-basketball.top25',
      espnPath: 'basketball/mens-college-basketball',
      name: 'Top 25 Basketball',
      shortName: 'CBB Top 25',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Top 25',
      kind: SportsKind.team,
      hasStandings: false,
      enabledByDefault: false,
      rankedOnly: true),
];

/// Additional selectable competitions. Each entry declares its data source,
/// default selection, event kind and standings support.
const List<SportsLeague> kSportsLeagueBank = [
  ...kCollegeGroupLeagues,
  ...kMotorsportCalendarLeagues,
  ...kAdditionalEnduranceLeagues,
  SportsLeague(
      id: 'rugby.180659',
      espnPath: 'rugby/180659',
      name: "Six Nations",
      shortName: "Six Nations",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.244293',
      espnPath: 'rugby/244293',
      name: "The Rugby Championship",
      shortName: "Rugby Championship",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.271937',
      espnPath: 'rugby/271937',
      name: "European Rugby Champions Cup",
      shortName: "Champions Cup",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.272073',
      espnPath: 'rugby/272073',
      name: "European Rugby Challenge Cup",
      shortName: "Challenge Cup",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.267979',
      espnPath: 'rugby/267979',
      name: "Gallagher Prem",
      shortName: "Prem Rugby",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.270559',
      espnPath: 'rugby/270559',
      name: "French Top 14",
      shortName: "Top 14",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.17567',
      espnPath: 'rugby/17567',
      name: "Nations Championship",
      shortName: "Nations Championship",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.242041',
      espnPath: 'rugby/242041',
      name: "Super Rugby Pacific",
      shortName: "Super Rugby",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.270563',
      espnPath: 'rugby/270563',
      name: "New Zealand NPC",
      shortName: "NPC",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.289237',
      espnPath: 'rugby/289237',
      name: "Women's Rugby World Cup",
      shortName: "Women\u2019s RWC",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.289262',
      espnPath: 'rugby/289262',
      name: "Major League Rugby",
      shortName: "MLR",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.289234',
      espnPath: 'rugby/289234',
      name: "International Test Match",
      shortName: "Tests",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: true),
  SportsLeague(
      id: 'rugby.268565',
      espnPath: 'rugby/268565',
      name: "British and Irish Lions Tour",
      shortName: "Lions",
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby',
      hasStandings: false),
  SportsLeague(
      id: 'golf.pga',
      espnPath: 'golf/pga',
      name: 'PGA Tour',
      shortName: 'PGA',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/pgatour.png',
      region: 'Golf',
      hasStandings: false,
      kind: SportsKind.golf,
      seriesPhrases: ['pga tour', 'golf channel']),
  SportsLeague(
      id: 'golf.lpga',
      espnPath: 'golf/lpga',
      name: 'LPGA Tour',
      shortName: 'LPGA',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/lpga.png',
      region: 'Golf',
      hasStandings: false,
      kind: SportsKind.golf,
      seriesPhrases: ['lpga', 'golf channel']),
  SportsLeague(
      id: 'golf.eur',
      espnPath: 'golf/eur',
      name: 'DP World Tour',
      shortName: 'DPWT',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/espn/teamlogos/500/european_tour.png',
      region: 'Golf',
      hasStandings: false,
      kind: SportsKind.golf,
      seriesPhrases: ['dp world tour', 'golf channel']),
  SportsLeague(
      id: 'golf.liv',
      espnPath: 'golf/liv',
      name: 'LIV Golf',
      shortName: 'LIV',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/livgolf.png',
      region: 'Golf',
      hasStandings: false,
      kind: SportsKind.golf,
      seriesPhrases: ['liv golf', 'golf channel']),
  SportsLeague(
      id: 'mma.ufc',
      espnPath: 'mma/ufc',
      name: 'UFC',
      shortName: 'UFC',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/ufc.png',
      region: 'Fighting',
      hasStandings: false,
      kind: SportsKind.fight,
      seriesPhrases: ['ufc']),
  SportsLeague(
      id: 'mma.pfl',
      espnPath: 'mma/pfl',
      name: 'PFL',
      shortName: 'PFL',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/pfl.png',
      region: 'Fighting',
      hasStandings: false,
      kind: SportsKind.fight,
      seriesPhrases: ['pfl']),
  SportsLeague(
      id: 'racing.f1',
      espnPath: 'racing/f1',
      name: 'Formula 1',
      shortName: 'F1',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/f1.png',
      region: 'Motorsport',
      hasStandings: true,
      kind: SportsKind.racing,
      seriesPhrases: ['formula 1', 'formula one', 'sky sports f1', 'f1']),
  SportsLeague(
      id: 'racing.nascar-premier',
      espnPath: 'racing/nascar-premier',
      name: 'NASCAR Cup Series',
      shortName: 'NASCAR',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-NASCAR.png',
      region: 'Motorsport',
      hasStandings: true,
      kind: SportsKind.racing,
      seriesPhrases: ['nascar cup', 'nascar']),
  SportsLeague(
      id: 'racing.irl',
      espnPath: 'racing/irl',
      name: 'IndyCar',
      shortName: 'INDYCAR',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/espn/teamlogos/500/indycar_series.png',
      region: 'Motorsport',
      hasStandings: true,
      kind: SportsKind.racing,
      seriesPhrases: ['indycar']),
  SportsLeague(
      id: 'tennis.atp',
      espnPath: 'tennis/atp',
      name: 'ATP Tour',
      shortName: 'ATP',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-tennis.png',
      region: 'Tennis',
      hasStandings: false,
      kind: SportsKind.tennis,
      seriesPhrases: ['atp', 'tennis channel', 'tennis']),
  SportsLeague(
      id: 'tennis.wta',
      espnPath: 'tennis/wta',
      name: 'WTA Tour',
      shortName: 'WTA',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-tennis.png',
      region: 'Tennis',
      hasStandings: false,
      kind: SportsKind.tennis,
      seriesPhrases: ['wta', 'tennis channel', 'tennis']),
  SportsLeague(
      id: 'usa.ncaa.m.1',
      espnPath: 'soccer/usa.ncaa.m.1',
      name: "NCAA Men's Soccer",
      shortName: 'NCAAMS',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/sports-soccer-solid.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'usa.ncaa.w.1',
      espnPath: 'soccer/usa.ncaa.w.1',
      name: "NCAA Women's Soccer",
      shortName: 'NCAAWS',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/sports-soccer-solid.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'ger.2',
      espnPath: 'soccer/ger.2',
      name: '2. Bundesliga',
      shortName: 'BUN2',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/97.png',
      region: 'Germany',
      soccer: true),
  SportsLeague(
      id: 'eng.2',
      espnPath: 'soccer/eng.2',
      name: 'EFL Championship',
      shortName: 'EFL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/24.png',
      region: 'England',
      soccer: true),
  SportsLeague(
      id: 'eng.3',
      espnPath: 'soccer/eng.3',
      name: 'EFL League One',
      shortName: 'LEAGUE 1',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/25.png',
      region: 'England',
      soccer: true),
  SportsLeague(
      id: 'eng.4',
      espnPath: 'soccer/eng.4',
      name: 'EFL League Two',
      shortName: 'LEAGUE 2',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/26.png',
      region: 'England',
      soccer: true),
  SportsLeague(
      id: 'eng.5',
      espnPath: 'soccer/eng.5',
      name: 'National League',
      shortName: 'NATIONAL',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100',
      region: 'England',
      soccer: true),
  SportsLeague(
      id: 'esp.2',
      espnPath: 'soccer/esp.2',
      name: 'LALIGA 2',
      shortName: 'LALIGA2',
      logoUrl: 'http://a.espncdn.com/i/leaguelogos/soccer/500/107.png',
      region: 'Spain',
      soccer: true),
  SportsLeague(
      id: 'ita.2',
      espnPath: 'soccer/ita.2',
      name: 'Serie B',
      shortName: 'SB',
      logoUrl: 'http://a.espncdn.com/i/leaguelogos/soccer/500/99.png',
      region: 'Italy',
      soccer: true),
  SportsLeague(
      id: 'fra.2',
      espnPath: 'soccer/fra.2',
      name: 'Ligue 2',
      shortName: 'L2',
      logoUrl: 'http://a.espncdn.com/i/leaguelogos/soccer/500/96.png',
      region: 'France',
      soccer: true),
  SportsLeague(
      id: 'ned.1',
      espnPath: 'soccer/ned.1',
      name: 'Eredivisie',
      shortName: 'ERE',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/11.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'por.1',
      espnPath: 'soccer/por.1',
      name: 'Primeira Liga',
      shortName: 'LIGA PT',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/14.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'tur.1',
      espnPath: 'soccer/tur.1',
      name: 'Turkish Super Lig',
      shortName: 'SÜPER LIG',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/18.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'sco.1',
      espnPath: 'soccer/sco.1',
      name: 'Scottish Premiership',
      shortName: 'SPFL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/45.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'bel.1',
      espnPath: 'soccer/bel.1',
      name: 'Belgian Pro League',
      shortName: 'JPL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/6.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'aut.1',
      espnPath: 'soccer/aut.1',
      name: 'Austrian Bundesliga',
      shortName: 'AUT',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/5.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'gre.1',
      espnPath: 'soccer/gre.1',
      name: 'Greek Super League',
      shortName: 'GRE',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/98.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'rus.1',
      espnPath: 'soccer/rus.1',
      name: 'Russian Premier League',
      shortName: 'RPL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/106.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'den.1',
      espnPath: 'soccer/den.1',
      name: 'Danish Superliga',
      shortName: 'DEN',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'nor.1',
      espnPath: 'soccer/nor.1',
      name: 'Norwegian Eliteserien',
      shortName: 'NOR',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'swe.1',
      espnPath: 'soccer/swe.1',
      name: 'Swedish Allsvenskan',
      shortName: 'ALLSV',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/16.png',
      region: 'Europe',
      soccer: true),
  SportsLeague(
      id: 'mex.1',
      espnPath: 'soccer/mex.1',
      name: 'Liga MX',
      shortName: 'LIGA MX',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/22.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'arg.1',
      espnPath: 'soccer/arg.1',
      name: 'Liga Profesional (ARG)',
      shortName: 'LPF',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'bra.1',
      espnPath: 'soccer/bra.1',
      name: 'Brasileirão Série A',
      shortName: 'BRA',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/85.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'jpn.1',
      espnPath: 'soccer/jpn.1',
      name: 'J1 League',
      shortName: 'J1',
      allowSportOnlySuggestions: false,
      // Guides also use the competition's dotted or joined name. Keep full
      // phrases: the two-character short code would broaden title searches.
      seriesPhrases: ['j league', 'jleague'],
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2199.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'chn.1',
      espnPath: 'soccer/chn.1',
      name: 'Chinese Super League',
      shortName: 'CSL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2350.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'aus.1',
      espnPath: 'soccer/aus.1',
      name: 'A-League Men',
      shortName: 'A-LEAGUE',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1308.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'ind.1',
      espnPath: 'soccer/ind.1',
      name: 'Indian Super League',
      shortName: 'ISL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2334.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'rsa.1',
      espnPath: 'soccer/rsa.1',
      name: 'South African Premiership',
      shortName: 'RSA',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'uefa.europa',
      espnPath: 'soccer/uefa.europa',
      name: 'UEFA Europa League',
      shortName: 'UEL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2310.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'uefa.europa.conf',
      espnPath: 'soccer/uefa.europa.conf',
      name: 'UEFA Conference League',
      shortName: 'UECL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/20296.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'uefa.champions_qual',
      espnPath: 'soccer/uefa.champions_qual',
      name: 'UEFA Champions League Qualifying',
      shortName: 'UCL Q',
      logoUrl: '',
      region: 'Cups',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'uefa.super_cup',
      espnPath: 'soccer/uefa.super_cup',
      name: 'UEFA Super Cup',
      shortName: 'SUPER CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1272.png',
      region: 'Cups',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'uefa.euro',
      espnPath: 'soccer/uefa.euro',
      name: 'UEFA EURO',
      shortName: 'EURO',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/74.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'uefa.nations',
      espnPath: 'soccer/uefa.nations',
      name: 'UEFA Nations League',
      shortName: 'UNL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2395.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'eng.fa',
      espnPath: 'soccer/eng.fa',
      name: 'English FA Cup',
      shortName: 'FA CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/40.png',
      region: 'England',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'eng.league_cup',
      espnPath: 'soccer/eng.league_cup',
      name: 'Carabao Cup',
      shortName: 'EFL CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/41.png',
      region: 'England',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'ger.dfb_pokal',
      espnPath: 'soccer/ger.dfb_pokal',
      name: 'DFB-Pokal',
      shortName: 'POKAL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2061.png',
      region: 'Germany',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'esp.copa_del_rey',
      espnPath: 'soccer/esp.copa_del_rey',
      name: 'Spanish Copa del Rey',
      shortName: 'COPA',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/80.png',
      region: 'Spain',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'ita.coppa_italia',
      espnPath: 'soccer/ita.coppa_italia',
      name: 'Coppa Italia',
      shortName: 'COPPA',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2192.png',
      region: 'Italy',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'esp.super_cup',
      espnPath: 'soccer/esp.super_cup',
      name: 'Spanish Supercopa',
      shortName: 'SUPERCOPA',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/431.png',
      region: 'Spain',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'ita.super_cup',
      espnPath: 'soccer/ita.super_cup',
      name: 'Italian Supercoppa',
      shortName: 'SUPERCOPPA',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100',
      region: 'Italy',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'fra.coupe_de_france',
      espnPath: 'soccer/fra.coupe_de_france',
      name: 'Coupe de France',
      shortName: 'CDF',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/182.png',
      region: 'France',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'fifa.world',
      espnPath: 'soccer/fifa.world',
      name: 'FIFA World Cup',
      shortName: 'WORLD CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/4.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'fifa.wwc',
      espnPath: 'soccer/fifa.wwc',
      name: "FIFA Women's World Cup",
      shortName: 'WWC',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/60.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'fifa.worldq.concacaf',
      espnPath: 'soccer/fifa.worldq.concacaf',
      name: 'World Cup Qualifying (Concacaf)',
      shortName: 'WCQ',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/64.png',
      region: 'Cups',
      soccer: true),
  SportsLeague(
      id: 'afc.champions',
      espnPath: 'soccer/afc.champions',
      name: 'AFC Champions League Elite',
      shortName: 'ACL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2200.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'caf.champions',
      espnPath: 'soccer/caf.champions',
      name: 'CAF Champions League',
      shortName: 'CAF CL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2391.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'afc.asian.cup',
      espnPath: 'soccer/afc.asian.cup',
      name: 'AFC Asian Cup',
      shortName: 'ASIAN CUP',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/i/leaguelogos/soccer/500/2243.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'caf.nations',
      espnPath: 'soccer/caf.nations',
      name: 'Africa Cup of Nations',
      shortName: 'AFCON',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/76.png',
      region: 'World',
      soccer: true),
  SportsLeague(
      id: 'concacaf.champions',
      espnPath: 'soccer/concacaf.champions',
      name: 'Concacaf Champions Cup',
      shortName: 'CCC',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2298.png',
      region: 'Americas',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'concacaf.gold',
      espnPath: 'soccer/concacaf.gold',
      name: 'Concacaf Gold Cup',
      shortName: 'GOLD CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/59.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'conmebol.libertadores',
      espnPath: 'soccer/conmebol.libertadores',
      name: 'CONMEBOL Libertadores',
      shortName: 'LIBERTADORES',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/58.png',
      region: 'Americas',
      soccer: true),
  SportsLeague(
      id: 'usa.open',
      espnPath: 'soccer/usa.open',
      name: 'U.S. Open Cup',
      shortName: 'US OPEN CUP',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/69.png',
      region: 'Americas',
      soccer: true,
      hasStandings: false),
  SportsLeague(
      id: 'eng.w.1',
      espnPath: 'soccer/eng.w.1',
      name: "Women's Super League",
      shortName: 'WSL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2314.png',
      region: 'Women',
      soccer: true),
  SportsLeague(
      id: 'esp.w.1',
      espnPath: 'soccer/esp.w.1',
      name: 'Liga F',
      shortName: 'LIGA F',
      logoUrl: '',
      region: 'Women',
      soccer: true),
  SportsLeague(
      id: 'fra.w.1',
      espnPath: 'soccer/fra.w.1',
      name: 'Première Ligue (women)',
      shortName: 'D1F',
      logoUrl: '',
      region: 'Women',
      soccer: true),
  SportsLeague(
      id: 'usa.nwsl',
      espnPath: 'soccer/usa.nwsl',
      name: 'NWSL',
      shortName: 'NWSL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2323.png',
      region: 'Women',
      soccer: true),
  SportsLeague(
      id: 'uefa.wchampions',
      espnPath: 'soccer/uefa.wchampions',
      name: "UEFA Women's Champions League",
      shortName: 'UWCL',
      logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2408.png',
      region: 'Women',
      soccer: true),
  SportsLeague(
      id: 'basketball.mens-college-basketball',
      espnPath: 'basketball/mens-college-basketball',
      name: "NCAA Men's Basketball",
      shortName: 'NCAAM',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Basketball'),
  SportsLeague(
      id: 'basketball.womens-college-basketball',
      espnPath: 'basketball/womens-college-basketball',
      name: "NCAA Women's Basketball",
      shortName: 'NCAAW',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-basketball.png',
      region: 'Basketball'),
  SportsLeague(
      id: 'baseball.college-baseball',
      espnPath: 'baseball/college-baseball',
      name: 'NCAA Baseball',
      shortName: 'CBASE',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-baseball.png',
      region: 'Baseball'),
  SportsLeague(
      id: 'hockey.mens-college-hockey',
      espnPath: 'hockey/mens-college-hockey',
      name: "NCAA Men's Ice Hockey",
      shortName: 'NCAAH',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-hockey.png',
      region: 'Hockey'),
  SportsLeague(
      id: 'hockey.womens-college-hockey',
      espnPath: 'hockey/womens-college-hockey',
      name: "NCAA Women's Hockey",
      shortName: 'CWHOC',
      logoUrl:
          'https://a.espncdn.com/redesign/assets/img/icons/ESPN-icon-hockey.png',
      region: 'Hockey'),
  SportsLeague(
      id: 'australian-football.afl',
      espnPath: 'australian-football/afl',
      name: 'AFL',
      shortName: 'AFL',
      logoUrl: 'https://a.espncdn.com/i/teamlogos/leagues/500/afl.png',
      region: 'Other'),
  SportsLeague(
      id: 'rugby.270557',
      espnPath: 'rugby/270557',
      name: 'United Rugby Championship',
      shortName: 'URC',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby'),
  SportsLeague(
      id: 'rugby.164205',
      espnPath: 'rugby/164205',
      name: 'Rugby World Cup',
      shortName: 'RWC',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/ESPN-icon-rugby.png',
      region: 'Rugby'),
  SportsLeague(
      id: 'volleyball.womens-college-volleyball',
      espnPath: 'volleyball/womens-college-volleyball',
      name: "NCAA Women's Volleyball",
      shortName: 'NCAA WVB',
      logoUrl:
          'https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/sports-volleyball-solid.png',
      region: 'Other'),
  SportsLeague(
      id: 'basketball.nbl',
      espnPath: 'basketball/nbl',
      name: 'National Basketball League',
      shortName: 'NBL',
      logoUrl: '',
      region: 'Basketball',
      seriesPhrases: ['nbl', 'national basketball league']),
  SportsLeague(
      id: 'usa.usl.1',
      espnPath: 'soccer/usa.usl.1',
      name: 'USL Championship',
      shortName: 'USL',
      logoUrl: '',
      soccer: true,
      region: 'Americas',
      seriesPhrases: ['usl championship']),
  SportsLeague(
      id: 'ksa.1',
      espnPath: 'soccer/ksa.1',
      name: 'Saudi Pro League',
      shortName: 'Saudi Pro',
      logoUrl: '',
      soccer: true,
      region: 'World',
      seriesPhrases: ['saudi pro league', 'roshn saudi league']),
  SportsLeague(
      id: 'ned.cup',
      espnPath: 'soccer/ned.cup',
      name: 'KNVB Beker',
      shortName: 'KNVB Cup',
      logoUrl: '',
      soccer: true,
      region: 'Cups',
      hasStandings: false,
      seriesPhrases: ['knvb beker', 'knvb cup', 'dutch cup']),
  SportsLeague(
      id: 'eng.w.fa',
      espnPath: 'soccer/eng.w.fa',
      name: "Women's FA Cup",
      shortName: 'W FA Cup',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: false,
      seriesPhrases: ['womens fa cup']),
  SportsLeague(
      id: 'golf.champions-tour',
      espnPath: 'golf/champions-tour',
      name: 'PGA Tour Champions',
      shortName: 'Champions',
      logoUrl: '',
      region: 'Golf',
      hasStandings: false,
      kind: SportsKind.golf,
      seriesPhrases: ['pga tour champions', 'champions tour']),
  SportsLeague(
      id: 'field-hockey.womens-college-field-hockey',
      espnPath: 'field-hockey/womens-college-field-hockey',
      name: "NCAA Women's Field Hockey",
      shortName: 'NCAA FH',
      logoUrl: '',
      region: 'Other',
      hasStandings: true,
      seriesPhrases: ['college field hockey', 'ncaa field hockey']),
  SportsLeague(
      id: 'afc.cup',
      espnPath: 'soccer/afc.cup',
      name: 'AFC Champions League Two',
      shortName: 'ACL Two',
      logoUrl: '',
      region: 'World',
      soccer: true,
      hasStandings: true,
      source: 'ESPN'),
  SportsLeague(
      id: 'kor.1',
      espnPath: 'soccer/kor.1',
      name: 'K League 1',
      shortName: 'K League 1',
      allowSportOnlySuggestions: false,
      logoUrl: '',
      region: 'World',
      soccer: true,
      hasStandings: true,
      source: 'K League'),
  SportsLeague(
      id: 'kor.2',
      espnPath: 'soccer/kor.2',
      name: 'K League 2',
      shortName: 'K League 2',
      allowSportOnlySuggestions: false,
      logoUrl: '',
      region: 'World',
      soccer: true,
      hasStandings: true,
      source: 'K League'),
  SportsLeague(
      id: 'basketball.bleague',
      espnPath: 'basketball/bleague',
      name: 'Japan B.League',
      shortName: 'B.League',
      logoUrl: '',
      region: 'Basketball',
      source: 'B.League',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: ['b.league', 'japan b league', 'bリーグ']),
  SportsLeague(
      id: 'baseball.npb',
      espnPath: 'baseball/npb',
      name: 'Nippon Professional Baseball',
      shortName: 'NPB',
      logoUrl: '',
      region: 'Baseball',
      source: 'NPB',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: [
        'npb',
        'nippon professional baseball',
        'japanese baseball'
      ]),
  SportsLeague(
      id: 'baseball.kbo',
      espnPath: 'baseball/kbo',
      name: 'KBO League',
      shortName: 'KBO',
      logoUrl: '',
      region: 'Baseball',
      source: 'KBO',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: ['kbo', 'korean baseball']),
  SportsLeague(
      id: 'baseball.abl',
      espnPath: 'baseball/abl',
      name: 'Australian Baseball League',
      shortName: 'ABL',
      logoUrl: '',
      region: 'Baseball',
      source: 'MLB StatsAPI',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: ['australian baseball league', 'abl baseball']),
  SportsLeague(
      id: 'basketball.easl',
      espnPath: 'basketball/easl',
      name: 'East Asia Super League',
      shortName: 'EASL',
      logoUrl: '',
      region: 'Basketball',
      hasStandings: true,
      source: 'EASL',
      seriesPhrases: ['east asia super league', 'easl']),
  SportsLeague(
      id: 'aus.w.1',
      espnPath: 'soccer/aus.w.1',
      name: 'A-League Women',
      shortName: 'A-League Women',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: true),
  SportsLeague(
      id: 'ksa.kings.cup',
      espnPath: 'soccer/ksa.kings.cup',
      name: 'Saudi King’s Cup',
      shortName: 'King’s Cup',
      logoUrl: '',
      soccer: true,
      region: 'World',
      hasStandings: false),
  SportsLeague(
      id: 'ind.2',
      espnPath: 'soccer/ind.2',
      name: 'Indian I-League',
      shortName: 'I-League',
      logoUrl: '',
      soccer: true,
      region: 'World',
      hasStandings: true),
  SportsLeague(
      id: 'fifa.friendly',
      espnPath: 'soccer/fifa.friendly',
      name: 'International friendlies',
      shortName: 'Internationals',
      logoUrl: '',
      soccer: true,
      region: 'World',
      hasStandings: false),
  SportsLeague(
      id: 'fifa.friendly.w',
      espnPath: 'soccer/fifa.friendly.w',
      name: 'Women’s international friendlies',
      shortName: 'Women’s internationals',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: false),
  SportsLeague(
      id: 'sco.cis',
      espnPath: 'soccer/sco.cis',
      name: 'Scottish League Cup',
      shortName: 'League Cup',
      logoUrl: '',
      soccer: true,
      region: 'Europe',
      hasStandings: true),
  SportsLeague(
      id: 'sco.tennents',
      espnPath: 'soccer/sco.tennents',
      name: 'Scottish Cup',
      shortName: 'Scottish Cup',
      logoUrl: '',
      soccer: true,
      region: 'Europe',
      hasStandings: false),
  SportsLeague(
      id: 'concacaf.central.american.cup',
      espnPath: 'soccer/concacaf.central.american.cup',
      name: 'Concacaf Central American Cup',
      shortName: 'Central American Cup',
      logoUrl: '',
      soccer: true,
      region: 'Americas',
      hasStandings: true),
  SportsLeague(
      id: 'sco.2',
      espnPath: 'soccer/sco.2',
      name: 'Scottish Championship',
      shortName: 'Scottish Champ',
      logoUrl: '',
      soccer: true,
      region: 'Europe',
      hasStandings: true,
      seriesPhrases: ['scottish championship']),
  SportsLeague(
      id: 'usa.w.usl.1',
      espnPath: 'soccer/usa.w.usl.1',
      name: 'USL Super League',
      shortName: 'USL Super',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: true,
      seriesPhrases: [
        'usl super league',
        'usl superleague',
        'gainbridge super league'
      ]),
  SportsLeague(
      id: 'fifa.wworld.u17',
      espnPath: 'soccer/fifa.wworld.u17',
      name: 'FIFA Under-17 Women’s World Cup',
      shortName: 'Women’s U17 World Cup',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: true,
      seriesPhrases: ['u17 womens world cup', 'under 17 womens world cup']),
  SportsLeague(
      id: 'mex.w.1',
      espnPath: 'soccer/mex.w.1',
      name: 'Liga MX Femenil',
      shortName: 'Liga MX Femenil',
      logoUrl: '',
      soccer: true,
      region: 'Women',
      hasStandings: true,
      seriesPhrases: [
        'liga mx femenil',
        'mexico womens soccer first division'
      ]),
  SportsLeague(
      id: 'col.1',
      espnPath: 'soccer/col.1',
      name: 'Colombian Primera A',
      shortName: 'Colombia Primera A',
      logoUrl: '',
      soccer: true,
      region: 'Americas',
      hasStandings: true,
      seriesPhrases: [
        'colombian primera a',
        'liga betplay',
        'futbol colombiano'
      ]),
  SportsLeague(
      id: 'per.1',
      espnPath: 'soccer/per.1',
      name: 'Peruvian Liga 1',
      shortName: 'Peru Liga 1',
      logoUrl: '',
      soccer: true,
      region: 'Americas',
      hasStandings: true,
      seriesPhrases: ['peruvian liga 1', 'liga 1 peru']),
  SportsLeague(
      id: 'conmebol.sudamericana',
      espnPath: 'soccer/conmebol.sudamericana',
      name: 'CONMEBOL Sudamericana',
      shortName: 'Sudamericana',
      logoUrl: '',
      soccer: true,
      region: 'Americas',
      hasStandings: true,
      seriesPhrases: ['copa sudamericana']),
  SportsLeague(
      id: 'eng.trophy',
      espnPath: 'soccer/eng.trophy',
      name: 'EFL Trophy',
      shortName: 'EFL Trophy',
      logoUrl: '',
      soccer: true,
      region: 'England',
      hasStandings: true),

  // Optional verified feeds never add requests to an unchanged default setup.
  SportsLeague(
      id: 'football.ufl',
      espnPath: 'football/ufl',
      name: 'United Football League',
      shortName: 'UFL',
      logoUrl: '',
      region: 'Other',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['ufl', 'united football league']),
  SportsLeague(
      id: 'basketball.nba-development',
      espnPath: 'basketball/nba-development',
      name: 'NBA G League',
      shortName: 'G League',
      logoUrl: '',
      region: 'Basketball',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['nba g league', 'g league']),
  SportsLeague(
      id: 'baseball.college-softball',
      espnPath: 'baseball/college-softball',
      name: 'NCAA Softball',
      shortName: 'NCAA Softball',
      logoUrl: '',
      region: 'Baseball',
      enabledByDefault: false,
      hasStandings: false,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['ncaa softball', 'college softball']),
  SportsLeague(
      id: 'lacrosse.mens-college-lacrosse',
      espnPath: 'lacrosse/mens-college-lacrosse',
      name: 'NCAA Men’s Lacrosse',
      shortName: 'NCAA Lacrosse',
      logoUrl: '',
      region: 'Other',
      enabledByDefault: false,
      hasStandings: false,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['ncaa lacrosse', 'college lacrosse']),
  SportsLeague(
      id: 'lacrosse.womens-college-lacrosse',
      espnPath: 'lacrosse/womens-college-lacrosse',
      name: 'NCAA Women’s Lacrosse',
      shortName: 'NCAA W Lacrosse',
      logoUrl: '',
      region: 'Other',
      enabledByDefault: false,
      hasStandings: false,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['ncaa womens lacrosse']),
  SportsLeague(
      id: 'volleyball.mens-college-volleyball',
      espnPath: 'volleyball/mens-college-volleyball',
      name: 'NCAA Men’s Volleyball',
      shortName: 'NCAA M Volleyball',
      logoUrl: '',
      region: 'Other',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: false,
      seriesPhrases: ['ncaa mens volleyball']),
  SportsLeague(
      id: 'golf.ntw',
      espnPath: 'golf/ntw',
      name: 'Korn Ferry Tour',
      shortName: 'Korn Ferry',
      logoUrl: '',
      region: 'Golf',
      enabledByDefault: false,
      hasStandings: false,
      kind: SportsKind.golf,
      soccer: false,
      seriesPhrases: ['korn ferry', 'korn ferry tour']),
  SportsLeague(
      id: 'uru.1',
      espnPath: 'soccer/uru.1',
      name: 'Uruguayan Primera División',
      shortName: 'Uruguay',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'chi.1',
      espnPath: 'soccer/chi.1',
      name: 'Chilean Primera División',
      shortName: 'Chile',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'ecu.1',
      espnPath: 'soccer/ecu.1',
      name: 'Ecuadorian LigaPro',
      shortName: 'Ecuador',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'crc.1',
      espnPath: 'soccer/crc.1',
      name: 'Costa Rican Primera División',
      shortName: 'Costa Rica',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'ven.1',
      espnPath: 'soccer/ven.1',
      name: 'Venezuelan Primera División',
      shortName: 'Venezuela',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'bol.1',
      espnPath: 'soccer/bol.1',
      name: 'Bolivian Primera División',
      shortName: 'Bolivia',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'par.1',
      espnPath: 'soccer/par.1',
      name: 'Paraguayan Primera División',
      shortName: 'Paraguay',
      logoUrl: '',
      region: 'Americas',
      enabledByDefault: false,
      hasStandings: true,
      kind: SportsKind.team,
      soccer: true,
      seriesPhrases: []),
  SportsLeague(
      id: 'usa.usl.l1',
      espnPath: 'soccer/usa.usl.l1',
      name: 'USL League One',
      shortName: 'USL L1',
      logoUrl: '',
      region: 'Americas',
      soccer: true,
      seriesPhrases: ['usl league one']),
  // Olympic hockey is a February competition: outside an Olympic winter it has
  // nothing to show, so it stays off until a viewer enables it.
  SportsLeague(
      id: 'hockey.olympics-mens',
      espnPath: 'hockey/olympics-mens-ice-hockey',
      name: 'Olympic men’s hockey',
      shortName: 'Olympic men',
      logoUrl: '',
      region: 'Hockey',
      hasStandings: false,
      enabledByDefault: false),
  SportsLeague(
      id: 'hockey.olympics-womens',
      espnPath: 'hockey/olympics-womens-ice-hockey',
      name: 'Olympic women’s hockey',
      shortName: 'Olympic women',
      logoUrl: '',
      region: 'Hockey',
      hasStandings: false,
      enabledByDefault: false),
  // The four affiliated minor-league levels, read from the MLB StatsAPI. A level
  // is several leagues; the parser and the request scope live in
  // regional_baseball.dart.
  SportsLeague(
      id: 'baseball.aaa',
      espnPath: 'baseball/aaa',
      name: 'Triple-A baseball',
      shortName: 'Triple-A',
      logoUrl: '',
      region: 'Baseball',
      source: 'MLB StatsAPI',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: [
        'triple-a',
        'triple a baseball',
        'international league',
        'pacific coast league'
      ]),
  SportsLeague(
      id: 'baseball.aa',
      espnPath: 'baseball/aa',
      name: 'Double-A baseball',
      shortName: 'Double-A',
      logoUrl: '',
      region: 'Baseball',
      source: 'MLB StatsAPI',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: [
        'double-a',
        'double a baseball',
        'eastern league',
        'southern league',
        'texas league'
      ]),
  SportsLeague(
      id: 'baseball.aplus',
      espnPath: 'baseball/aplus',
      name: 'High-A baseball',
      shortName: 'High-A',
      logoUrl: '',
      region: 'Baseball',
      source: 'MLB StatsAPI',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: [
        'high-a',
        'high a baseball',
        'south atlantic league',
        'midwest league',
        'northwest league'
      ]),
  SportsLeague(
      id: 'baseball.a',
      espnPath: 'baseball/a',
      name: 'Single-A baseball',
      shortName: 'Single-A',
      logoUrl: '',
      region: 'Baseball',
      source: 'MLB StatsAPI',
      enabledByDefault: false,
      allowSportOnlySuggestions: false,
      seriesPhrases: [
        'single-a',
        'single a baseball',
        'carolina league',
        'florida state league',
        'california league'
      ]),
];

/// Bank group headings, in display order.
const List<String> kSportsLeagueRegions = [
  'England',
  'Spain',
  'Germany',
  'Italy',
  'France',
  'Europe',
  'Cups',
  'Americas',
  'World',
  'Women',
  'Basketball',
  'Conference',
  'Top 25',
  'Hockey',
  'Baseball',
  'Golf',
  'Tennis',
  'Fighting',
  'Motorsport',
  'Rugby',
  'Other',
];

SportsLeague? sportsLeagueById(String id) {
  for (final l in kSportsLeagues) {
    if (l.id == id) return l;
  }
  for (final l in kSportsLeagueBank) {
    if (l.id == id) return l;
  }
  return null;
}

/// ESPN serves original logos up to 500 px (~100 KB each); its own resizer
/// returns a ~8 KB version — what a weak TV box should download and decode.
String? sportsLogoUrl(String? url, {int size = 96}) {
  if (url == null || url.isEmpty) return null;
  // Upstream's compact variant avoids fetching large supplemental logos.
  if (size <= 100 &&
      url.startsWith('https://r2.thesportsdb.com/') &&
      url.endsWith('.png')) {
    return '$url/tiny';
  }
  const host = 'https://a.espncdn.com/';
  if (!url.startsWith(host) || url.contains('/combiner/')) return url;
  final path = url.substring(host.length - 1);
  return '${host}combiner/i?img=$path&w=$size&h=$size';
}

/// ESPN's dark-background variant of a team/league logo (`/500-dark/`) —
/// navy or black logos (Capitals, Nets, Raiders) vanish on the app's black
/// theme otherwise. Not every team has one (404) — callers fall back to the
/// original. Null when the URL isn't an ESPN `/500/` logo.
String? sportsDarkLogoUrl(String? url) {
  if (url == null) return null;
  for (final segment in const ['/500/scoreboard/', '/500/']) {
    if (url.contains(segment)) return url.replaceFirst(segment, '/500-dark/');
  }
  return null;
}

enum GameState { pre, live, post }

class SportsTeam {
  const SportsTeam({
    required this.id,
    required this.name,
    required this.shortName,
    required this.abbreviation,
    this.location,
    this.logoUrl,
    this.color,
    this.record,
    this.score,
    this.rank,
  });

  final String id;

  /// Full name ("Detroit Red Wings").
  final String name;

  /// Nickname ("Red Wings"; soccer: "Bremen").
  final String shortName;
  final String abbreviation;

  /// School/city identity supplied by the scoreboard, without the mascot.
  final String? location;
  final String? logoUrl;

  /// Hex without `#`, e.g. `e30526`.
  final String? color;

  /// "1-3-1" (W-L-OTL / W-D-L).
  final String? record;
  final String? score;

  /// Provider poll position (AP/coaches top 25) when the scoreboard supplies
  /// one. College sports only; never invented for leagues without a poll.
  final int? rank;

  /// "#8" for a ranked side, empty otherwise.
  String get rankLabel => rank == null ? '' : '#$rank';
}

/// The sportsbook line ESPN carries for a game. One book at a time (usually
/// DraftKings); the numbers are the provider's own, never calculated here.
class SportsOdds {
  const SportsOdds({
    this.provider = '',
    this.details = '',
    this.overUnder,
    this.homeMoneyLine,
    this.awayMoneyLine,
    this.drawMoneyLine,
  });

  /// The book that published the line ("DraftKings").
  final String provider;

  /// The provider's own wording of the handicap ("BUF -3.5").
  final String details;

  /// Total points or goals for the over/under (45.5, 2.5).
  final double? overUnder;

  /// American moneyline for each side ("-175", "+150", "+450").
  final String? homeMoneyLine, awayMoneyLine, drawMoneyLine;
}

class SportsGame {
  const SportsGame({
    required this.id,
    required this.league,
    required this.start,
    required this.state,
    required this.statusText,
    required this.home,
    required this.away,
    this.broadcasts = const [],
    this.scoreboardBroadcasts = const [],
    this.event,
    this.end,
    this.leaders = const [],
    this.situation,
    this.odds,
    this.source = 'ESPN',
    this.venue,
    this.onlineBroadcasts = const [],
    this.guideProgrammes = const [],
  });

  /// The scoreboard's top performers (in-game once it starts), at most one
  /// per stat — the live list's fantasy line. Team sports only.
  final List<SportsLeader> leaders;

  /// Football: down & distance / red zone; baseball: count, outs, bases.
  final SportsSituation? situation;

  /// The published betting line, when this game has one. Most games do;
  /// some (far-future fixtures, leagues without a book) never will.
  final SportsOdds? odds;

  final String id;
  final SportsLeague league;
  final DateTime start;

  /// Arena or stadium the provider published for this fixture, when it
  /// publishes one (the HockeyTech leagues do).
  final String? venue;

  /// Golf: the tournament's last day (ESPN's US-Eastern midnight). The
  /// event shows on every day from [start] to here.
  final DateTime? end;

  /// Event sports only (golf / racing / fight): what the card shows instead
  /// of two teams. For golf and racing [home]/[away] are placeholders named
  /// after the event; for a fight card they're the main event's fighters.
  final SportsEventInfo? event;
  final GameState state;

  /// Multi-day tournaments can remain in progress between active sessions.
  bool get isLive => state == GameState.live && event?.playActive != false;

  /// Provider's short status ("End of 2nd", "73'", "Final", "7:00 PM").
  final String statusText;
  final SportsTeam home;
  final SportsTeam away;

  /// TV networks the provider lists ("ESPN", "TNT", "MSGB").
  final List<String> broadcasts;
  final List<SportsBroadcast> scoreboardBroadcasts;
  final String source;

  /// Calendar windows are estimates, not live timing or broadcast proof.
  bool get isScheduleOnly => source == 'RaceTV Guide' || source == 'Jolpica';

  /// Exact current guide slots, not keyword-based broadcaster suggestions.
  final List<EpgProgram> guideProgrammes;
  bool get isGuideEvent => source == 'Channel guide';
  bool get isOnAirOnly => isGuideEvent && statusText.startsWith('On air');
  final List<SportsBroadcast> onlineBroadcasts;

  SportsGame withOnlineBroadcasts(List<SportsBroadcast> listings) => SportsGame(
      id: id,
      league: league,
      start: start,
      state: state,
      statusText: statusText,
      home: home,
      away: away,
      broadcasts: broadcasts,
      scoreboardBroadcasts: scoreboardBroadcasts,
      event: event,
      end: end,
      leaders: leaders,
      situation: situation,
      odds: odds,
      source: source,
      onlineBroadcasts: listings,
      guideProgrammes: guideProgrammes);

  /// The two sides in on-screen order (see [SportsLeague.soccer]).
  /// Fights read "A vs B" in the order ESPN bills them, like soccer.
  bool get _homeFirst => league.soccer || league.kind != SportsKind.team;
  SportsTeam get first => _homeFirst ? home : away;
  SportsTeam get second => _homeFirst ? away : home;
  String get joiner => _homeFirst ? 'vs' : 'at';

  String get title => league.isField
      ? (event?.title ?? first.name)
      : '${first.shortName} $joiner ${second.shortName}';
}

/// An event-specific listing, kept separate from generic broadcaster guesses.
class SportsBroadcast {
  const SportsBroadcast(this.name,
      {required this.source,
      this.country = '',
      this.requiresGuide = false,
      this.medium = '',
      this.market = '',
      this.language = '',
      this.tournamentOnly = false,
      this.programme,
      this.expiresAt});
  final String name, source, country, medium, market, language;
  final bool requiresGuide;
  bool get isStreaming => medium.toLowerCase() == 'streaming';

  static String countryName(String code) => switch (code.toUpperCase()) {
        'US' || 'USA' => 'United States',
        'GB' || 'UK' || 'GBR' => 'United Kingdom',
        'CA' || 'CAN' => 'Canada',
        'AU' || 'AUS' => 'Australia',
        'NZ' || 'NZL' => 'New Zealand',
        'FR' || 'FRA' => 'France',
        'DE' || 'DEU' => 'Germany',
        'ES' || 'ESP' => 'Spain',
        'IT' || 'ITA' => 'Italy',
        _ => code,
      };

  /// Optional exact linear schedule evidence. Never written into provider EPG.
  final EpgProgram? programme;
  final DateTime? expiresAt;

  String get evidenceKey =>
      '$name|$country|$source|$tournamentOnly|$medium|$market|$language|$requiresGuide|'
      '${programme?.start.millisecondsSinceEpoch}|'
      '${programme?.stop.millisecondsSinceEpoch}|${programme?.title}|'
      '${programme?.description}|${expiresAt?.millisecondsSinceEpoch}';

  /// A tournament listing cannot establish which court this feed will show.
  final bool tournamentOnly;
}

/// A stat leader from the scoreboard ("PASS  G. Stockton  181 YDS, 1 TD").
class SportsLeader {
  const SportsLeader({
    required this.stat,
    required this.name,
    required this.value,
    this.teamId,
    this.position,
  });

  /// ESPN's short label ("PASS", "G", "Pts", "HR").
  final String stat;

  /// "G. Stockton".
  final String name;

  /// Game line ("11/18, 181 YDS, 1 TD") or a bare number ("29").
  final String value;
  final String? teamId;

  /// "QB", "C".
  final String? position;
}

/// Live game state beyond the clock.
class SportsSituation {
  const SportsSituation({
    this.text,
    this.possessionTeamId,
    this.redZone = false,
    this.lastPlay,
  });

  /// "3rd & 8 at AUB 28" / "2 out · 1st, 3rd".
  final String? text;
  final String? possessionTeamId;
  final bool redZone;
  final String? lastPlay;
}

/// One line of an event's leaderboard / running order.
class SportsEventEntry {
  const SportsEventEntry({
    required this.position,
    required this.name,
    this.flagUrl,
    this.value,
  });

  /// "1", "T3" (golf ties).
  final String position;

  /// "M. Verstappen".
  final String name;
  final String? flagUrl;

  /// Golf: score to par ("-12", "E"). Racing: none.
  final String? value;
}

/// What an event-sport card shows ([SportsKind.golf], `racing`, `fight`).
class SportsEventInfo {
  const SportsEventInfo({
    required this.title,
    this.session,
    this.venue,
    this.matchingNames = const [],
    this.court,
    this.leaders = const [],
    this.playActive = true,
    this.participantIds = const [],
    this.participantNames = const {},
  });

  /// "Singapore Airlines Singapore Grand Prix", "UFC Fight Night: Allen vs.
  /// Duncan", "Butterfield Bermuda Championship".
  final String title;

  /// "Race", "Qualifying", "Round 2" (English, shown through `tr`), or a
  /// fight's weight class.
  final String? session;

  /// Circuit / arena / city.
  final String? venue;

  /// Short tournament names supplied alongside the scoreboard title.
  /// Used for matching only; the displayed tournament name stays unchanged.
  final List<String> matchingNames;

  /// Explicit court supplied for a tennis match; never inferred from its order.
  final String? court;

  /// Top of the leaderboard (golf, racing), best first. Empty for fights.
  final List<SportsEventEntry> leaders;

  /// False only when the feed explicitly reports a break or suspension.
  final bool playActive;

  /// Exact athlete IDs supplied by this league's feed, including competitors
  /// outside the displayed leaders. Empty when the source has no entry list.
  final List<String> participantIds;

  /// Racing providers can reuse numeric IDs for drivers and constructors.
  /// Names disambiguate those saved identities without guessing membership.
  final Map<String, String> participantNames;
}

/// A team in My Teams. Team ids are only unique within a league.
class FollowedTeam {
  const FollowedTeam(this.leagueId, this.teamId);

  final String leagueId;
  final String teamId;

  /// Stored form, `leagueId|teamId`; null when malformed.
  static FollowedTeam? parse(String raw) {
    final i = raw.indexOf('|');
    if (i <= 0 || i == raw.length - 1) return null;
    return FollowedTeam(raw.substring(0, i), raw.substring(i + 1));
  }

  String get key => '$leagueId|$teamId';

  @override
  bool operator ==(Object other) =>
      other is FollowedTeam &&
      other.leagueId == leagueId &&
      other.teamId == teamId;

  @override
  int get hashCode => Object.hash(leagueId, teamId);
}
