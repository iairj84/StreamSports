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
/// Zero-width and format characters (BOMs, joiners, bidi controls, soft
/// hyphens) and repeated whitespace never survive rendering, so they never
/// block a merge either: two rows that *look* the same merge even when the
/// provider's bytes differ. Anything visible — letters, digits, punctuation,
/// emoji — still keeps rows apart.
///
/// Pure: the manager owns the caching and the per-playlist group getters.
final _invisibleForMerge =
    RegExp('[\u200b-\u200d\ufeff\u00ad\u202a-\u202e\u2060]');
final _whitespaceRun = RegExp(r'\s+');
String mergeKey(String title) => title
    .toLowerCase()
    .replaceAll(_invisibleForMerge, '')
    .replaceAll(_whitespaceRun, ' ')
    .trim();
/// [singleColumn] marks *every* row as standing for all playlists, shared
/// title or not. The organised category tree is built per playlist id, so a
/// column of per-playlist rows would keep producing one "Sports" folder (and
/// one guide row) per playlist even when their raw titles match; giving the
/// whole column one id is what lets it become a single tree. Hidden still
/// means "hidden in every copy": the row's own playlist's flag for a title only
/// one playlist carries.
List<M3uGroup> mergeCategories(List<List<M3uGroup>> perPlaylist,
    {bool singleColumn = false}) {
  String? markAsMerged(M3uGroup group) =>
      singleColumn ? allPlaylistsGroupId : null;
  final carriers = <String, List<M3uGroup>>{};
  final order = <String>[];
  for (final groups in perPlaylist) {
    for (final group in groups) {
      final key = mergeKey(group.title);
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
      final only = carriersOfTitle.first;
      final id = markAsMerged(only);
      merged.add(id == null
          ? only
          : M3uGroup(
              title: only.title,
              playlistId: id,
              channels: only.channels,
              isHidden: only.isHidden));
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
