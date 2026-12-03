import '../models/channel.dart';
import '../models/station.dart';
import 'channel_name_matching.dart';
import 'stable_hash.dart';

/// Works out which live channels are the same service across playlists, and
/// returns the station list that should replace [existing].
///
/// Three naming facts, all token rules rather than fuzzy matching, because a
/// wrong merge hides a channel:
///
/// * `canonicalChannelKeyWithoutBackup` collapses provider decoration — a
///   leading region tag (`SPT | ESPN`), a quality marker (`ESPN HD`), and a
///   trailing backup word (`ESPN BK`, `ESPN BACKUP`, `ESPN ALT`).
/// * A trailing decoration (`ESPN *`) is [hasTrailingNameMarker]; the
///   `channelNameCore` then matches the clean name.
/// * Anything else — two different `ESPN`s in one playlist, two marked copies,
///   a key that is ambiguous anywhere — merges with nothing at all, which is the
///   refusal `planAutoPairLinks` already makes.
///
/// [existing] manual stations are the viewer's decisions and come back as they
/// are (minus channels that left the catalogue); their members are never
/// absorbed into an automatic station. [blockedKeys] names pairs a viewer split
/// apart, and those pairs are never joined again — a group containing one is
/// refused whole rather than split by a guess, because a third copy that
/// matches both sides of a blocked pair says nothing about which side it
/// belongs to.
///
/// Pure and deterministic: the same catalogue, stations and blocks produce the
/// same station ids and the same member order, so seeding twice changes nothing.
List<Station> seedStations({
  required List<Channel> channels,
  required List<Station> existing,
  Set<String> blockedKeys = const {},
}) {
  final live = <String, Channel>{};
  for (final channel in channels) {
    if (channel.id.isEmpty || !Channel.isLiveId(channel.rawId)) continue;
    live[channel.id] = channel;
  }

  final manual = <Station>[];
  final takenByManual = <String>{};
  for (final station in existing.where((station) => station.manual)) {
    final members =
        station.members.where((m) => live.containsKey(m.channelId)).toList();
    if (members.isEmpty) continue;
    // A manual station of one member is what "split" produced, so it stays.
    final preferred =
        members.contains(station.preferred) ? station.preferred : null;
    manual.add(Station(
      id: station.id,
      members: members,
      preferred: preferred,
      manual: true,
      // Provenance, not membership: the Stations screen needs it to offer
      // putting the feeds back together. Nothing here reads it.
      splitFrom: station.splitFrom,
      blockedKeys: station.blockedKeys,
    ));
    takenByManual.addAll(members.map((member) => member.channelId));
  }

  // Blocks live on the manual stations that recorded them, so a dismissed
  // station's singletons keep working even though the station itself is gone.
  final blocked = <String>{
    ...blockedKeys,
    for (final station in existing) ...station.blockedKeys,
  };

  final byPlaylist = <String, List<Channel>>{};
  for (final channel in live.values) {
    if (takenByManual.contains(channel.id)) continue;
    (byPlaylist[channel.playlistId] ??= []).add(channel);
  }

  // A key that is ambiguous in one playlist merges with nothing, anywhere: a
  // playlist with two different "ESPN"s cannot be trusted to say which of them
  // the other playlist's "ESPN" is.
  final ambiguous = <String>{};
  final byKey = <String, List<Channel>>{};
  for (final channelsInPlaylist in byPlaylist.values) {
    final usable = _usableBuckets(channelsInPlaylist);
    for (final entry in usable.entries) {
      (byKey[entry.key] ??= []).addAll(entry.value);
    }
    for (final channel in channelsInPlaylist) {
      final key = _keyOf(channel);
      if (key.isNotEmpty && !usable.containsKey(key)) ambiguous.add(key);
    }
  }
  for (final key in ambiguous) {
    byKey.remove(key);
  }

  final parent = <String, String>{};
  String find(String id) {
    var root = id;
    while (parent[root] != root) {
      root = parent[root]!;
    }
    var walk = id;
    while (parent[walk] != root) {
      final next = parent[walk]!;
      parent[walk] = root;
      walk = next;
    }
    return root;
  }

  void join(Channel a, Channel b) {
    parent.putIfAbsent(a.id, () => a.id);
    parent.putIfAbsent(b.id, () => b.id);
    final first = find(a.id);
    final second = find(b.id);
    if (first != second) parent[second] = first;
  }

  // Blocked pairs are deliberately *not* removed edge by edge: the group is
  // built whole and then refused whole (see [_holdsBlockedPair]). Dropping only
  // the blocked edge would leave the third copy joined to one side of it, which
  // is a guess about which side it belongs to.
  for (final members in byKey.values) {
    if (members.length < 2) continue;
    final first = members.first;
    for (final other in members.skip(1)) {
      join(first, other);
    }
  }

  // Group in catalogue order, so members read in the order the viewer's
  // playlists do rather than in hash order.
  final grouped = <String, List<Channel>>{};
  for (final channel in live.values) {
    if (takenByManual.contains(channel.id)) continue;
    if (!parent.containsKey(channel.id)) continue;
    (grouped[find(channel.id)] ??= []).add(channel);
  }

  final autoIds = {
    for (final station in existing.where((station) => !station.manual))
      station.id: station,
  };
  final usedIds = {for (final station in manual) station.id};
  // A member -> station index, keeping the old scan's meaning: the earliest
  // stored automatic station that holds any member of a group wins. Built once
  // here instead of scanning every station per group, because a real catalogue
  // holds thousands of stations and the scan made each reseed quadratic — it
  // measured 643ms against 161ms for the same 4,300 stations, on the UI thread.
  final previousByMember = <String, Station>{};
  final previousOrder = <String, int>{};
  var order = 0;
  for (final station in autoIds.values) {
    previousOrder[station.id] = order++;
    for (final member in station.members) {
      previousByMember.putIfAbsent(member.channelId, () => station);
    }
  }
  final auto = <Station>[];
  for (final members in grouped.values) {
    if (members.length < 2) continue;
    if (_holdsBlockedPair(members, blocked)) continue;
    final refs = [for (final channel in members) _ref(channel)];
    Station? previous;
    var previousRank = previousOrder.length;
    for (final ref in refs) {
      final candidate = previousByMember[ref.channelId];
      if (candidate == null) continue;
      final rank = previousOrder[candidate.id] ?? previousRank;
      if (rank < previousRank) {
        previousRank = rank;
        previous = candidate;
      }
    }
    var id = previous?.id;
    if (id == null || usedIds.contains(id)) {
      final fingerprint = refs.map((ref) => ref.channelId).toList()..sort();
      id = 'auto:${StableHash.of(fingerprint).toRadixString(16)}';
    }
    if (!usedIds.add(id)) continue;
    final preferred =
        refs.contains(previous?.preferred) ? previous?.preferred : null;
    auto.add(Station(
      id: id,
      members: refs,
      preferred: preferred,
      blockedKeys: previous?.blockedKeys ?? const {},
    ));
  }

  final stations = [...manual, ...auto];
  stations.sort((a, b) => a.id.compareTo(b.id));
  return stations;
}

StationMember _ref(Channel channel) =>
    StationMember(playlistId: channel.playlistId, rawId: channel.rawId);

String _keyOf(Channel channel) => canonicalChannelKeyWithoutBackup(channel.name);

/// True when a name is decorated rather than a differently-named channel: a
/// trailing marker (`ESPN *`) or a trailing backup word (`ESPN BK`).
bool _isMarked(Channel channel) =>
    hasTrailingNameMarker(channel.name) ||
    trailingBackupWord(channel.name) != null;

/// True when two of these channels are a pair the viewer split apart. Such a
/// group produces no station at all: a third copy that matches both sides
/// cannot be assigned to either without guessing, and guessing is how a
/// viewer's split gets silently undone.
bool _holdsBlockedPair(List<Channel> members, Set<String> blocked) {
  if (blocked.isEmpty || members.length < 2) return false;
  for (var i = 0; i < members.length; i++) {
    for (var j = i + 1; j < members.length; j++) {
      if (blocked.contains(stationPairKey(_ref(members[i]), _ref(members[j])))) {
        return true;
      }
    }
  }
  return false;
}

/// This playlist's channels grouped by [_keyOf], keeping only keys that can be
/// merged safely: a single channel, or exactly one marked channel beside
/// exactly one clean one. Two clean copies, two marked ones, or three of any
/// kind are ambiguous and stay out.
Map<String, List<Channel>> _usableBuckets(List<Channel> channels) {
  final buckets = <String, List<Channel>>{};
  for (final channel in channels) {
    final key = _keyOf(channel);
    if (key.isEmpty) continue;
    (buckets[key] ??= []).add(channel);
  }
  final usable = <String, List<Channel>>{};
  for (final entry in buckets.entries) {
    final list = entry.value;
    final marked = list.where(_isMarked).length;
    if (list.length == 1 || (list.length == 2 && marked == 1)) {
      usable[entry.key] = list;
    }
  }
  return usable;
}
