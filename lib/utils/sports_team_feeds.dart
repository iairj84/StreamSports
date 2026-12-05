import '../models/channel.dart';
import '../models/sports.dart';
import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';

/// Both sides of a fixture mapped to their own live channel, home first.
///
/// Null unless both sides resolve to different live channels: a single mapped
/// side has nothing to choose between, and a mapping whose channel has left the
/// playlists falls back to ordinary matching. The caller decides whether a saved
/// pick answers the fixture already — a pick outranks team feeds everywhere
/// `channelIdFor` is read.
({Channel home, Channel away})? mappedTeamFeeds(
    SportsGame game, SportsChannelPicks picks, PlaylistManager playlist) {
  final homeId = picks.teamFeedFor(game, game.home);
  final awayId = picks.teamFeedFor(game, game.away);
  final home = homeId == null ? null : playlist.liveChannelById(homeId);
  final away = awayId == null ? null : playlist.liveChannelById(awayId);
  if (home == null || away == null || home.id == away.id) return null;
  return (home: home, away: away);
}
