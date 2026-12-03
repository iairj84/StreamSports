import '../models/channel.dart';

/// Collapses a station's member rows into the one row that represents it.
///
/// [stationOfChannel] maps every member's channel id to its station id;
/// [rowChannelOfStation] names the member that station shows. Channels outside
/// a station pass through untouched, and the surviving row keeps the position
/// the merged list gave it — so a station appears in the group of the member
/// that represents it, never twice, and no row is invented.
///
/// A station with fewer than two members actually present is left alone: a
/// group filter that hides the chosen member must not hide the whole station.
/// When the chosen member is filtered out but siblings are not, the first
/// sibling present keeps the row, which is why this takes the merged list
/// rather than deciding rows up front.
///
/// Pure: the manager owns the caches and the coverage answer.
List<Channel> collapseStationRows({
  required List<Channel> merged,
  required Map<String, String> stationOfChannel,
  required Map<String, String> rowChannelOfStation,
}) {
  if (merged.isEmpty || stationOfChannel.isEmpty) return merged;

  final counts = <String, int>{};
  for (final channel in merged) {
    final station = stationOfChannel[channel.id];
    if (station == null) continue;
    counts[station] = (counts[station] ?? 0) + 1;
  }

  final kept = <String, String>{};
  for (final channel in merged) {
    final station = stationOfChannel[channel.id];
    if (station == null || (counts[station] ?? 0) < 2) continue;
    final wanted = rowChannelOfStation[station];
    if (wanted != null && channel.id == wanted) {
      kept[station] = wanted;
    } else {
      kept.putIfAbsent(station, () => channel.id);
    }
  }

  if (kept.isEmpty) return merged;
  final rows = <Channel>[];
  for (final channel in merged) {
    final station = stationOfChannel[channel.id];
    final keep = station == null ? null : kept[station];
    if (keep != null && keep != channel.id) continue;
    rows.add(channel);
  }
  return rows;
}
