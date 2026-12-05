import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';

/// Automatic suggestions, minus the channels of any playlist whose owner
/// turned Sports search off.
///
/// Applied where matches are consumed rather than while indexing, because the
/// same matcher index answers the picker's hand search: a switched-off
/// playlist must still be findable there. A saved pick always survives - it is
/// the viewer's own choice, not a suggestion - and so does everything from a
/// playlist that is searched.
Map<String, List<ChannelMatch>> automaticSportsMatches(
    Map<String, List<ChannelMatch>> rows, PlaylistManager playlist) {
  final off = playlist.sportsSearchExcludedPlaylistIds;
  if (off.isEmpty) return rows;
  bool keeps(ChannelMatch match) =>
      match.reason == MatchReason.pick ||
      // A Team mapping is the viewer's own choice, like a pick, so a
      // playlist-wide "no Sports search" never removes it from the board.
      match.reason == MatchReason.teamFeed ||
      !off.contains(match.channel.playlistId);
  if (rows.values.every((list) => list.every(keeps))) return rows;
  return {
    for (final entry in rows.entries)
      entry.key: [for (final match in entry.value) if (keeps(match)) match],
  };
}
