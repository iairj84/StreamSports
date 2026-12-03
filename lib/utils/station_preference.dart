import '../models/channel.dart';
import '../models/station.dart';

/// Chooses which member of a station the guide shows as its one row.
///
/// The rest of stage 2 (the collapsed guide row) is the caller: the row's
/// programme data is the chosen member's `epgId`, so choosing the row also
/// chooses the guide data. That is why guide coverage is weighed before plain
/// playlist order — a feed the guide knows nothing about is the one that draws
/// a row with no timeline, which the station exists to prevent.
///
/// The coverage check is a set lookup supplied by the caller (`hasPrograms` is
/// an in-memory set in `EpgService`), and a row is resolved once per station
/// and memoised by `PlaylistManager`, never per frame.
///
/// See docs/superpowers/specs/2026-12-03-station-view-design.md, "Which feed
/// plays".
class StationPreference {
  const StationPreference._();

  /// [members] are the station's playable members in stored order.
  /// [preferred] is the viewer's explicit pick, if any.
  /// [preferredPlaylistId] is the viewer's preferred playlist, if any.
  static Channel? rowFor({
    required List<Channel> members,
    StationMember? preferred,
    String? preferredPlaylistId,
    required bool Function(String epgId) hasPrograms,
  }) {
    if (members.isEmpty) return null;

    // 1. The viewer's own pick outranks every automatic rule while it is still
    //    a member.
    if (preferred != null) {
      for (final member in members) {
        if (member.id == preferred.channelId) return member;
      }
    }

    // 2. The preferred playlist's member, when the guide has data for it.
    if (preferredPlaylistId != null) {
      for (final member in members) {
        if (member.playlistId == preferredPlaylistId && hasPrograms(member.epgId)) {
          return member;
        }
      }
    }

    // 3. Any member the guide has data for, in stored order.
    for (final member in members) {
      if (hasPrograms(member.epgId)) return member;
    }

    // 4. Nothing has data: the preferred playlist, then stored order.
    if (preferredPlaylistId != null) {
      for (final member in members) {
        if (member.playlistId == preferredPlaylistId) return member;
      }
    }
    return members.first;
  }
}
