import '../models/channel.dart';
import '../models/sports.dart';
import '../utils/channel_name_matching.dart';
import 'sports_channel_matcher.dart';

/// One team channel the mapping exercise proposes: the team, the channel whose
/// name *is* the team, and the phrase they matched on.
class TeamChannelProposal {
  const TeamChannelProposal(
      {required this.team, required this.channel, required this.phrase});

  final SportsTeam team;
  final Channel channel;

  /// The team phrase the channel's name equalled, e.g. `San Francisco 49ers`.
  final String phrase;
}

/// Words a provider appends after the team name on a spare or extra copy of
/// the same channel — `San Francisco 49ers VIP`, `… Backup 1`.
///
/// Deliberately closed, and deliberately only words that mean "another copy of
/// this channel": a *live* or *plus* or *feed* suffix marks a different feed,
/// often one showing something other than the game, so it is left for hand
/// search rather than mapped as the team's channel.
///
/// Also deliberately not `_qualityTokens` in `channel_name_matching.dart`:
/// channel linking shares that set, and widening it there would merge channels
/// elsewhere. Proposal matching only drops these from the end of a name, at most
/// two of them, and the unstripped name is tried first, so a name that genuinely
/// ends in one of these words still matches itself.
const Set<String> teamChannelDecorations = <String>{
  'VIP',
  'BACKUP',
  'BKP',
  'ALT',
  'ALTERNATE',
};

/// Proposes one channel per team whose name *is* that team — the "Team mapping"
/// exercise's whole rule. Pure and synchronous: no guide, no network, no
/// widgets, so the screen can run it on a whole league in one frame.
///
/// Strict by design (see the design doc's "What a proposal is"): token-set
/// equality against a team phrase, after at most two trailing provider
/// decorations. `49ers Talk`, `Niners Rewind` and `49ers vs Seahawks` keep a
/// word that is not decoration, so they are never proposals.
List<TeamChannelProposal> proposeTeamChannels({
  required SportsLeague league,
  required List<SportsTeam> teams,
  required List<Channel> channels,
  Set<String> excludedPlaylistIds = const <String>{},
  String? preferredPlaylistId,
  Map<String, String> playlistNames = const <String, String>{},
}) {
  // Tokenise every channel once, not once per team: a league is 20-30 teams
  // against up to 20k channels, and the name forms never change.
  final candidates = <({Channel channel, int order, List<List<String>> forms})>[
    for (var i = 0; i < channels.length; i++)
      if (!excludedPlaylistIds.contains(channels[i].playlistId))
        (channel: channels[i], order: i, forms: _tokenForms(channels[i].name)),
  ];
  if (candidates.isEmpty || teams.isEmpty) return const [];

  final chosen =
      <String, ({TeamChannelProposal proposal, (int, int, int) rank})>{};
  for (final team in teams) {
    final phrases = <({Set<String> tokens, String phrase})>[];
    for (final phrase in SportsChannelMatcher.teamPhrases(team)) {
      final tokens = orderedChannelTokens(phrase).toSet();
      if (tokens.isEmpty) continue;
      phrases.add((tokens: tokens, phrase: phrase.trim()));
    }
    if (phrases.isEmpty) continue;
    for (final candidate in candidates) {
      final match = _matchPhrase(candidate.forms, phrases);
      if (match == null) continue;
      // A one-word phrase ("49ers", "Rangers", "Panthers") needs the league or
      // the team named beside it, or two leagues' teams would claim the same
      // channel. Fail closed: no evidence, no proposal.
      if (match.tokens.length == 1 &&
          !_namesLeagueOrTeam(candidate.channel, league, team, playlistNames)) {
        continue;
      }
      final rank = (
        preferredPlaylistId != null &&
                candidate.channel.playlistId == preferredPlaylistId
            ? 0
            : 1,
        _namesStandardDefinition(candidate.channel.name) ? 1 : 0,
        candidate.order,
      );
      final existing = chosen[team.id];
      if (existing != null && !_ranksBefore(rank, existing.rank)) continue;
      chosen[team.id] = (
        proposal: TeamChannelProposal(
            team: team, channel: candidate.channel, phrase: match.phrase),
        rank: rank,
      );
    }
  }
  return [
    for (final team in teams)
      if (chosen[team.id] case final picked?) picked.proposal,
  ];
}

bool _ranksBefore((int, int, int) a, (int, int, int) b) {
  if (a.$1 != b.$1) return a.$1 < b.$1;
  if (a.$2 != b.$2) return a.$2 < b.$2;
  return a.$3 < b.$3;
}

/// A channel name's tokens as written, then with one and then two trailing
/// provider decorations dropped — every form it may equal a phrase as.
List<List<String>> _tokenForms(String name) {
  final forms = <List<String>>[];
  var tokens = orderedChannelTokens(name);
  forms.add(tokens);
  for (var drop = 0; drop < 2; drop++) {
    if (tokens.isEmpty || !_isDecoration(tokens.last)) break;
    tokens = tokens.sublist(0, tokens.length - 1);
    forms.add(tokens);
  }
  return forms;
}

/// The first phrase any of [forms] equals as a token set, unstripped first.
({Set<String> tokens, String phrase})? _matchPhrase(
    List<List<String>> forms, List<({Set<String> tokens, String phrase})> phrases) {
  for (final form in forms) {
    final tokens = form.toSet();
    for (final phrase in phrases) {
      if (tokens.length == phrase.tokens.length &&
          tokens.containsAll(phrase.tokens)) {
        return phrase;
      }
    }
  }
  return null;
}

/// A closed word set plus pure numbers — the provider's usual "2", "24/7"
/// markers. Nothing else counts: `Live`, `Plus` and `Feed` name a different
/// feed and stop the match, which is what keeps `San Francisco 49ers Live`
/// out of the team's mapping.
bool _isDecoration(String token) =>
    teamChannelDecorations.contains(token) || _pureNumber.hasMatch(token);

final _pureNumber = RegExp(r'^\d+$');

/// True when the channel's category, or the playlist it came from, names the
/// league or the team — the evidence a one-word phrase needs.
bool _namesLeagueOrTeam(Channel channel, SportsLeague league, SportsTeam team,
    Map<String, String> playlistNames) {
  final hay = '${channel.group} ${playlistNames[channel.playlistId] ?? ''} '
      .toUpperCase();
  for (final key in <String>[
    league.shortName,
    league.name,
    team.shortName,
    team.abbreviation,
  ]) {
    final needle = key.trim().toUpperCase();
    if (needle.length >= 2 && hay.contains(needle)) return true;
  }
  return false;
}

/// SD in the name as written; the quality token is stripped from the token set,
/// so this has to read the raw name.
bool _namesStandardDefinition(String name) =>
    RegExp(r'(^|[^A-Za-z0-9])SD([^A-Za-z0-9]|$)', caseSensitive: false)
        .hasMatch(name);
