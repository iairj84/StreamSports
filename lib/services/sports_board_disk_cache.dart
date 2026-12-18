import '../models/channel.dart';
import '../models/epg_program.dart';
import '../models/sports.dart';
import 'sports_channel_matcher.dart';

/// JSON shapes for the completed Sports board cache. Channels are stored by
/// id only and resolved against the current catalogue on read; stream URLs
/// and other provider details never reach the disk file.
Map<String, Object?> encodeChannelMatch(ChannelMatch match) => {
      'id': match.channel.id,
      'reason': match.reason.name,
      'score': match.score,
      if (match.detail != null) 'detail': match.detail,
      if (match.supportingBroadcasts.isNotEmpty)
        'support': match.supportingBroadcasts,
      if (match.programme != null) 'programme': encodeProgramme(match.programme!),
    };

ChannelMatch? decodeChannelMatch(
    Object? value, Channel? Function(String id) channelById) {
  try {
    final map = value as Map;
    final channel = channelById(map['id'] as String);
    if (channel == null) return null;
    final programme = map['programme'];
    return ChannelMatch(
      channel,
      MatchReason.values.byName(map['reason'] as String),
      (map['score'] as num).toInt(),
      detail: map['detail'] as String?,
      programme:
          programme == null ? null : decodeProgramme(programme)!,
      supportingBroadcasts:
          (map['support'] as List? ?? const []).cast<String>(),
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> encodeProgramme(EpgProgram p) => {
      'id': p.channelId,
      'title': p.title,
      'description': p.description,
      'start': p.start.millisecondsSinceEpoch,
      'stop': p.stop.millisecondsSinceEpoch,
      'live': p.isLive,
    };

EpgProgram? decodeProgramme(Object? value) {
  try {
    final map = value as Map;
    return EpgProgram(
      channelId: map['id'] as String,
      title: map['title'] as String,
      description: map['description'] as String?,
      start: DateTime.fromMillisecondsSinceEpoch((map['start'] as num).toInt()),
      stop: DateTime.fromMillisecondsSinceEpoch((map['stop'] as num).toInt()),
      isLive: map['live'] == true,
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> encodeSportsGame(SportsGame g) => {
      'id': g.id,
      'league': _encodeLeague(g.league),
      'start': g.start.millisecondsSinceEpoch,
      if (g.end != null) 'end': g.end!.millisecondsSinceEpoch,
      'state': g.state.name,
      'status': g.statusText,
      'home': _encodeTeam(g.home),
      'away': _encodeTeam(g.away),
      if (g.broadcasts.isNotEmpty) 'broadcasts': g.broadcasts,
      if (g.scoreboardBroadcasts.isNotEmpty)
        'scoreboardBroadcasts':
            g.scoreboardBroadcasts.map(_encodeBroadcast).toList(),
      if (g.event != null) 'event': _encodeEvent(g.event!),
      if (g.leaders.isNotEmpty)
        'leaders': g.leaders.map(_encodeLeader).toList(),
      if (g.situation != null) 'situation': _encodeSituation(g.situation!),
      if (g.odds != null) 'odds': _encodeOdds(g.odds!),
      'source': g.source,
      if (g.venue != null) 'venue': g.venue,
      if (g.onlineBroadcasts.isNotEmpty)
        'onlineBroadcasts':
            g.onlineBroadcasts.map(_encodeBroadcast).toList(),
      if (g.guideProgrammes.isNotEmpty)
        'guideProgrammes':
            g.guideProgrammes.map(encodeProgramme).toList(),
    };

SportsGame? decodeSportsGame(Object? value) {
  try {
    final map = value as Map;
    final league = _decodeLeague(map['league']);
    if (league == null) return null;
    final start = DateTime.fromMillisecondsSinceEpoch(
        (map['start'] as num).toInt());
    final end = map['end'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((map['end'] as num).toInt());
    final event = map['event'] == null ? null : _decodeEvent(map['event']);
    if (map['event'] != null && event == null) return null;
    return SportsGame(
      id: map['id'] as String,
      league: league,
      start: start,
      end: end,
      state: GameState.values.byName(map['state'] as String),
      statusText: map['status'] as String? ?? '',
      home: _decodeTeam(map['home']),
      away: _decodeTeam(map['away']),
      broadcasts: (map['broadcasts'] as List? ?? const []).cast<String>(),
      scoreboardBroadcasts: _decodeBroadcasts(map['scoreboardBroadcasts']),
      event: event,
      leaders: [
        for (final row in map['leaders'] as List? ?? const [])
          _decodeLeader(row)
      ],
      situation: map['situation'] == null
          ? null
          : _decodeSituation(map['situation']),
      odds: map['odds'] == null ? null : _decodeOdds(map['odds']),
      source: map['source'] as String? ?? 'ESPN',
      venue: map['venue'] as String?,
      onlineBroadcasts: _decodeBroadcasts(map['onlineBroadcasts']),
      guideProgrammes: [
        for (final row in map['guideProgrammes'] as List? ?? const [])
          if (decodeProgramme(row) case final programme?) programme,
      ],
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> _encodeLeague(SportsLeague l) => {
      'id': l.id,
      'espnPath': l.espnPath,
      'name': l.name,
      'shortName': l.shortName,
      'logoUrl': l.logoUrl,
      'soccer': l.soccer,
      if (l.region != null) 'region': l.region,
      'hasStandings': l.hasStandings,
      'kind': l.kind.name,
      if (l.seriesPhrases.isNotEmpty) 'seriesPhrases': l.seriesPhrases,
      'source': l.source,
      'allowSportOnlySuggestions': l.allowSportOnlySuggestions,
      'enabledByDefault': l.enabledByDefault,
      if (l.espnGroup != null) 'espnGroup': l.espnGroup,
      'rankedOnly': l.rankedOnly,
    };

SportsLeague? _decodeLeague(Object? value) {
  try {
    final map = value as Map;
    final kind = SportsKind.values.where((k) => k.name == map['kind']);
    return SportsLeague(
      id: map['id'] as String,
      espnPath: map['espnPath'] as String,
      name: map['name'] as String,
      shortName: map['shortName'] as String,
      logoUrl: map['logoUrl'] as String? ?? '',
      soccer: map['soccer'] == true,
      region: map['region'] as String?,
      hasStandings: map['hasStandings'] != false,
      kind: kind.isEmpty ? SportsKind.team : kind.first,
      seriesPhrases:
          (map['seriesPhrases'] as List? ?? const []).cast<String>(),
      source: map['source'] as String? ?? 'ESPN',
      allowSportOnlySuggestions: map['allowSportOnlySuggestions'] != false,
      enabledByDefault: map['enabledByDefault'] != false,
      espnGroup: map['espnGroup'] as String?,
      rankedOnly: map['rankedOnly'] == true,
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> _encodeTeam(SportsTeam t) => {
      'id': t.id,
      'name': t.name,
      'shortName': t.shortName,
      'abbreviation': t.abbreviation,
      if (t.location != null) 'location': t.location,
      if (t.logoUrl != null) 'logoUrl': t.logoUrl,
      if (t.color != null) 'color': t.color,
      if (t.record != null) 'record': t.record,
      if (t.score != null) 'score': t.score,
      if (t.rank != null) 'rank': t.rank,
    };

SportsTeam _decodeTeam(Object? value) {
  final map = value as Map;
  return SportsTeam(
    id: map['id'] as String? ?? '',
    name: map['name'] as String? ?? '',
    shortName: map['shortName'] as String? ?? '',
    abbreviation: map['abbreviation'] as String? ?? '',
    location: map['location'] as String?,
    logoUrl: map['logoUrl'] as String?,
    color: map['color'] as String?,
    record: map['record'] as String?,
    score: map['score'] as String?,
    rank: (map['rank'] as num?)?.toInt(),
  );
}

Map<String, Object?> _encodeBroadcast(SportsBroadcast b) => {
      'name': b.name,
      'source': b.source,
      if (b.country.isNotEmpty) 'country': b.country,
      if (b.requiresGuide) 'requiresGuide': true,
      if (b.medium.isNotEmpty) 'medium': b.medium,
      if (b.market.isNotEmpty) 'market': b.market,
      if (b.language.isNotEmpty) 'language': b.language,
      if (b.tournamentOnly) 'tournamentOnly': true,
      if (b.programme != null) 'programme': encodeProgramme(b.programme!),
      if (b.expiresAt != null)
        'expiresAt': b.expiresAt!.millisecondsSinceEpoch,
    };

List<SportsBroadcast> _decodeBroadcasts(Object? value) => [
      for (final row in value as List? ?? const [])
        if (_decodeBroadcast(row) case final broadcast?) broadcast
    ];

SportsBroadcast? _decodeBroadcast(Object? value) {
  try {
    final map = value as Map;
    return SportsBroadcast(
      map['name'] as String,
      source: map['source'] as String,
      country: map['country'] as String? ?? '',
      requiresGuide: map['requiresGuide'] == true,
      medium: map['medium'] as String? ?? '',
      market: map['market'] as String? ?? '',
      language: map['language'] as String? ?? '',
      tournamentOnly: map['tournamentOnly'] == true,
      programme: map['programme'] == null
          ? null
          : decodeProgramme(map['programme']),
      expiresAt: map['expiresAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (map['expiresAt'] as num).toInt()),
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> _encodeEvent(SportsEventInfo e) => {
      'title': e.title,
      if (e.session != null) 'session': e.session,
      if (e.venue != null) 'venue': e.venue,
      if (e.matchingNames.isNotEmpty) 'matchingNames': e.matchingNames,
      if (e.court != null) 'court': e.court,
      if (e.leaders.isNotEmpty)
        'leaders': [
          for (final entry in e.leaders)
            {
              'position': entry.position,
              'name': entry.name,
              if (entry.flagUrl != null) 'flagUrl': entry.flagUrl,
              if (entry.value != null) 'value': entry.value,
            }
        ],
      'playActive': e.playActive,
      if (e.participantIds.isNotEmpty) 'participantIds': e.participantIds,
      if (e.participantNames.isNotEmpty)
        'participantNames': e.participantNames,
    };

SportsEventInfo? _decodeEvent(Object? value) {
  try {
    final map = value as Map;
    return SportsEventInfo(
      title: map['title'] as String,
      session: map['session'] as String?,
      venue: map['venue'] as String?,
      matchingNames:
          (map['matchingNames'] as List? ?? const []).cast<String>(),
      court: map['court'] as String?,
      leaders: [
        for (final row in map['leaders'] as List? ?? const [])
          SportsEventEntry(
            position: row['position'] as String,
            name: row['name'] as String,
            flagUrl: row['flagUrl'] as String?,
            value: row['value'] as String?,
          )
      ],
      playActive: map['playActive'] != false,
      participantIds:
          (map['participantIds'] as List? ?? const []).cast<String>(),
      participantNames: Map<String, String>.from(
          map['participantNames'] as Map? ?? const {}),
    );
  } catch (_) {
    return null;
  }
}

Map<String, Object?> _encodeLeader(SportsLeader l) => {
      'stat': l.stat,
      'name': l.name,
      'value': l.value,
      if (l.teamId != null) 'teamId': l.teamId,
      if (l.position != null) 'position': l.position,
    };

SportsLeader _decodeLeader(Object? value) {
  final map = value as Map;
  return SportsLeader(
    stat: map['stat'] as String,
    name: map['name'] as String,
    value: map['value'] as String,
    teamId: map['teamId'] as String?,
    position: map['position'] as String?,
  );
}

Map<String, Object?> _encodeSituation(SportsSituation s) => {
      if (s.text != null) 'text': s.text,
      if (s.possessionTeamId != null)
        'possessionTeamId': s.possessionTeamId,
      if (s.redZone) 'redZone': true,
      if (s.lastPlay != null) 'lastPlay': s.lastPlay,
    };

SportsSituation _decodeSituation(Object? value) {
  final map = value as Map;
  return SportsSituation(
    text: map['text'] as String?,
    possessionTeamId: map['possessionTeamId'] as String?,
    redZone: map['redZone'] == true,
    lastPlay: map['lastPlay'] as String?,
  );
}

Map<String, Object?> _encodeOdds(SportsOdds o) => {
      if (o.provider.isNotEmpty) 'provider': o.provider,
      if (o.details.isNotEmpty) 'details': o.details,
      if (o.overUnder != null) 'overUnder': o.overUnder,
      if (o.homeMoneyLine != null) 'homeMoneyLine': o.homeMoneyLine,
      if (o.awayMoneyLine != null) 'awayMoneyLine': o.awayMoneyLine,
      if (o.drawMoneyLine != null) 'drawMoneyLine': o.drawMoneyLine,
    };

SportsOdds _decodeOdds(Object? value) {
  final map = value as Map;
  return SportsOdds(
    provider: map['provider'] as String? ?? '',
    details: map['details'] as String? ?? '',
    overUnder: (map['overUnder'] as num?)?.toDouble(),
    homeMoneyLine: map['homeMoneyLine'] as String?,
    awayMoneyLine: map['awayMoneyLine'] as String?,
    drawMoneyLine: map['drawMoneyLine'] as String?,
  );
}
