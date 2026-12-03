import '../models/channel.dart';
import '../models/m3u_group.dart';

/// Merges the same category title carried by several playlists into one row.
///
/// [perPlaylist] is one list per enabled playlist, in the viewer's order. A
/// title only one playlist has keeps that playlist's own row untouched, so a
/// provider's group identity (its hidden/favourited/reordered state) does not
/// change; a title two or more playlists carry becomes one row under
/// [allPlaylistsGroupId], with their channels unioned in playlist order and
/// hidden only when every copy is.
///
/// Titles match on trimmed lower case because providers capitalise freely
/// ("Sports" / "SPORTS"); the row shows the first copy's own spelling, so no
/// name is invented.
///
/// Pure: the manager owns the caching and the per-playlist group getters.
List<M3uGroup> mergeCategories(List<List<M3uGroup>> perPlaylist) {
  final carriers = <String, List<M3uGroup>>{};
  final order = <String>[];
  for (final groups in perPlaylist) {
    for (final group in groups) {
      final key = group.title.trim().toLowerCase();
      final existing = carriers[key];
      if (existing == null) {
        carriers[key] = [group];
        order.add(key);
        continue;
      }
      if (existing.any((other) => other.playlistId == group.playlistId)) {
        // One playlist cannot contribute the same title twice; keep the first.
        continue;
      }
      existing.add(group);
    }
  }

  final merged = <M3uGroup>[];
  for (final key in order) {
    final carriersOfTitle = carriers[key]!;
    if (carriersOfTitle.length < 2) {
      merged.add(carriersOfTitle.first);
      continue;
    }
    final channels = <Channel>[];
    final seen = <String>{};
    for (final group in carriersOfTitle) {
      for (final channel in group.channels) {
        if (seen.add(channel.id)) channels.add(channel);
      }
    }
    merged.add(M3uGroup(
      title: carriersOfTitle.first.title,
      playlistId: allPlaylistsGroupId,
      channels: List.unmodifiable(channels),
      isHidden: carriersOfTitle.every((group) => group.isHidden),
    ));
  }
  return merged;
}
