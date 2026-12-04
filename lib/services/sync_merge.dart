import 'dart:convert';

import '../utils/constants.dart';
import 'settings_bundle.dart' show transferBaseKey;

/// How a preference merges when both devices changed it. Chosen per key, because
/// "favourites" and "group order" both look like lists of strings until one of
/// them means something by its order.
enum SyncKeyKind {
  /// A set: union with removals honoured. Favourites, hidden channels.
  setOfStrings,

  /// A list whose order *is* the value: group order, My Teams. Both sides
  /// changed → the newer edit wins whole, because interleaving two orders
  /// produces an order neither viewer chose.
  orderedList,

  /// A JSON list of objects carrying `id`: playlists. Merged per id.
  jsonById,

  /// A JSON object of entries (`{events: {...}, teams: {...}}`): the sports
  /// channel picks. Merged per entry, `rejected` never travels.
  jsonEntries,

  /// One value: theme, clock, filters. Newest stamp wins.
  scalar,
}

/// One device's view of the synced preferences.
class SyncSnapshot {
  const SyncSnapshot({required this.values, this.stamps = const {}});

  /// Preference key → raw value, exactly as `StorageService.rawPreferences`
  /// returns it (strings, bools, numbers and string lists).
  final Map<String, Object?> values;

  /// Key → milliseconds since epoch when this device last changed it. Only
  /// breaks ties between two edits to the same key.
  final Map<String, int> stamps;

  bool get isEmpty => values.isEmpty;
}

class SyncMergeResult {
  const SyncMergeResult({
    required this.values,
    required this.stamps,
    required this.conflicts,
  });

  final Map<String, Object?> values;
  final Map<String, int> stamps;

  /// Keys both sides changed in a way that could not be combined. The values
  /// above are still usable; this exists so the Sync screen can say which
  /// choices were decided for the viewer instead of silently swapping them.
  final List<String> conflicts;
}

/// Merge [theirs] (the store's snapshot) into [ours], given the [base] this
/// device last agreed with. Nothing here touches storage, the network or a
/// clock: it is a pure function so the rules can be tested exhaustively.
SyncMergeResult mergeSyncSnapshots({
  required SyncSnapshot base,
  required SyncSnapshot ours,
  required SyncSnapshot theirs,
  SyncKeyKind Function(String key)? kindOf,
}) {
  final resolve = kindOf ?? defaultSyncKeyKind;
  final keys = <String>{
    ...base.values.keys,
    ...ours.values.keys,
    ...theirs.values.keys,
  };
  final values = <String, Object?>{};
  final stamps = <String, int>{};
  final conflicts = <String>[];

  for (final key in keys) {
    final inBase = base.values.containsKey(key);
    final inOurs = ours.values.containsKey(key);
    final inTheirs = theirs.values.containsKey(key);
    if (!inOurs && !inTheirs) continue; // removed on both sides

    final b = base.values[key];
    final o = ours.values[key];
    final t = theirs.values[key];
    final oStamp = ours.stamps[key] ?? 0;
    final tStamp = theirs.stamps[key] ?? 0;

    // A side that removed the key while the other left it alone wins.
    if (!inTheirs && inBase && inOurs && _same(o, b)) continue;
    if (!inOurs && inBase && inTheirs && _same(t, b)) continue;

    if (inOurs && inTheirs) {
      if (_same(o, t)) {
        values[key] = o;
        stamps[key] = oStamp > tStamp ? oStamp : tStamp;
        continue;
      }
      if (inBase && _same(o, b)) {
        values[key] = t;
        stamps[key] = tStamp;
        continue;
      }
      if (inBase && _same(t, b)) {
        values[key] = o;
        stamps[key] = oStamp;
        continue;
      }
      final merged = _mergeKind(resolve(key), b, o, t,
          oursNewer: oStamp > tStamp, theirsNewer: tStamp > oStamp);
      if (merged == null) continue;
      if (merged.conflict) conflicts.add(key);
      values[key] = merged.value;
      stamps[key] = oStamp > tStamp ? oStamp : tStamp;
      continue;
    }

    // One side removed the key while the other changed it. Keep the change and
    // say so: losing a whole section silently is the one outcome worse than a
    // report line.
    if (inOurs) {
      values[key] = o;
      stamps[key] = oStamp;
    } else {
      values[key] = t;
      stamps[key] = tStamp;
    }
    conflicts.add(key);
  }

  return SyncMergeResult(values: values, stamps: stamps, conflicts: conflicts);
}

/// Which merge a preference key needs. Unknown keys are scalars, which is the
/// safest default: they never lose an entry, only an order.
SyncKeyKind defaultSyncKeyKind(String key) {
  final base = transferBaseKey(key);
  if (base == AppConstants.keyGroupOrder ||
      base == AppConstants.keySportsFollowedTeams) {
    return SyncKeyKind.orderedList;
  }
  if (base == AppConstants.keySportsChannelPicks) return SyncKeyKind.jsonEntries;
  if (base.startsWith('${AppConstants.keyChannelNames}_')) {
    return SyncKeyKind.jsonEntries;
  }
  if (base == AppConstants.keyPlaylists) return SyncKeyKind.jsonById;
  const sets = <String>{
    AppConstants.keyFavorites,
    AppConstants.keyFavoriteSeries,
    AppConstants.keyHiddenGroups,
    AppConstants.keyShownGroups,
    AppConstants.keyHiddenChannels,
    AppConstants.keyFavoritedGroups,
    AppConstants.keyEpgIdOverrides,
    AppConstants.keyChannelLinks,
    AppConstants.keyAutoPairedChannelLinks,
    AppConstants.keyAutoPairedEpgOverrides,
  };
  return sets.contains(base) ? SyncKeyKind.setOfStrings : SyncKeyKind.scalar;
}

class _Merged {
  const _Merged(this.value, {this.conflict = false});
  final Object? value;
  final bool conflict;
}

/// Null means "keep nothing" (the key was removed on the winning side).
_Merged? _mergeKind(
  SyncKeyKind kind,
  Object? base,
  Object? ours,
  Object? theirs, {
  required bool oursNewer,
  required bool theirsNewer,
}) {
  switch (kind) {
    case SyncKeyKind.setOfStrings:
      return _Merged(_mergeSet(base, ours, theirs));
    case SyncKeyKind.orderedList:
      // Both sides reordered: one of them has to lose, and the viewer is told.
      if (oursNewer) return _Merged(ours, conflict: true);
      if (theirsNewer) return _Merged(theirs, conflict: true);
      return _Merged(theirs, conflict: true);
    case SyncKeyKind.jsonById:
      final merged = _mergeById(base, ours, theirs, theirsWins: !oursNewer);
      return _Merged(merged.value, conflict: merged.conflict);
    case SyncKeyKind.jsonEntries:
      final merged = _mergeEntries(base, ours, theirs, theirsWins: !oursNewer);
      return _Merged(merged.value, conflict: merged.conflict);
    case SyncKeyKind.scalar:
      // Two values cannot both survive; the newer wins and the Sync screen says
      // which setting was settled for the viewer.
      if (oursNewer) return _Merged(ours, conflict: true);
      if (theirsNewer) return _Merged(theirs, conflict: true);
      return _Merged(theirs, conflict: true);
  }
}

/// Union of both sides with removals honoured: what is gone on one side and
/// untouched on the other stays gone, and an addition from either side lands.
Object? _mergeSet(Object? base, Object? ours, Object? theirs) {
  final before = _stringList(base) ?? const <String>[];
  final oursSet = _stringList(ours);
  final theirsSet = _stringList(theirs);
  if (oursSet == null || theirsSet == null) return theirs;
  final result = <String>[];
  for (final value in before) {
    final removedHere = !oursSet.contains(value);
    final removedThere = !theirsSet.contains(value);
    if (removedHere || removedThere) continue;
    result.add(value);
  }
  for (final value in oursSet) {
    if (!result.contains(value) && !before.contains(value)) result.add(value);
  }
  for (final value in theirsSet) {
    if (!result.contains(value) && !before.contains(value)) result.add(value);
  }
  return _encodeLike(ours, result);
}

class _EntryMerge {
  const _EntryMerge(this.value, this.conflict);
  final Object? value;
  final bool conflict;
}

/// A JSON list of objects with `id`, merged per id. An entry only one side
/// touched wins; an entry both touched goes to the newer side whole.
_EntryMerge _mergeById(
  Object? base,
  Object? ours,
  Object? theirs, {
  required bool theirsWins,
}) {
  final oursList = _objectList(ours);
  final theirsList = _objectList(theirs);
  if (oursList == null || theirsList == null) return _EntryMerge(theirs, false);
  final baseById = _byId(_objectList(base));
  final oursById = _byId(oursList);
  final theirsById = _byId(theirsList);

  final order = <String>[
    for (final entry in oursList)
      if (entry['id'] != null) '${entry['id']}',
    for (final entry in theirsList)
      if (entry['id'] != null && !oursById.containsKey('${entry['id']}'))
        '${entry['id']}',
  ];
  var conflict = false;
  final out = <Map<String, Object?>>[];
  for (final id in order) {
    final inOurs = oursById.containsKey(id);
    final inTheirs = theirsById.containsKey(id);
    if (!inOurs && !inTheirs) continue;
    final b = baseById[id];
    if (!inTheirs) {
      // Only we have it: unless they removed something we never touched.
      if (b != null && _same(oursById[id], b)) continue;
      out.add(oursById[id]!);
      continue;
    }
    if (!inOurs) {
      if (b != null && _same(theirsById[id], b)) continue;
      out.add(theirsById[id]!);
      continue;
    }
    final ov = oursById[id]!;
    final tv = theirsById[id]!;
    if (_same(ov, tv)) {
      out.add(ov);
    } else if (b != null && _same(ov, b)) {
      out.add(tv);
    } else if (b != null && _same(tv, b)) {
      out.add(ov);
    } else {
      out.add(theirsWins ? tv : ov);
      conflict = true;
    }
  }
  return _EntryMerge(_encodeLike(ours, out), conflict);
}

Map<String, Map<String, Object?>> _byId(List<Map<String, Object?>>? list) => {
      for (final entry in list ?? const <Map<String, Object?>>[])
        if (entry['id'] != null) '${entry['id']}': entry,
    };

/// A JSON object of entry maps (the picks blob): merged per entry, without
/// stamps because the entries carry none. `rejected` is device-local — a
/// 12-hour record of what *this* viewer declined while browsing on *this* TV —
/// so it is dropped from the upload and never merged back from elsewhere.
_EntryMerge _mergeEntries(
  Object? base,
  Object? ours,
  Object? theirs, {
  required bool theirsWins,
}) {
  final baseMap = _entryMap(base);
  final oursMap = _entryMap(ours);
  final theirsMap = _entryMap(theirs);
  if (oursMap == null || theirsMap == null) {
    return _EntryMerge(theirs, false);
  }
  const local = {'rejected'};
  var conflict = false;
  final layers = <String>{
    ...?baseMap?.keys,
    ...oursMap.keys,
    ...theirsMap.keys,
  };

  final out = <String, Object?>{};
  for (final layer in layers) {
    if (local.contains(layer)) {
      if (oursMap.containsKey(layer)) out[layer] = oursMap[layer];
      continue;
    }
    final b = _entryMap(baseMap?[layer]);
    final o = _entryMap(oursMap[layer]);
    final t = _entryMap(theirsMap[layer]);
    if (o == null && t == null) continue;
    final merged = <String, Object?>{};
    final ids = <String>{...?b?.keys, ...?o?.keys, ...?t?.keys};
    for (final id in ids) {
      final inBase = b?.containsKey(id) ?? false;
      final inOurs = o?.containsKey(id) ?? false;
      final inTheirs = t?.containsKey(id) ?? false;
      if (!inOurs && !inTheirs) continue;
      final ov = o?[id];
      final tv = t?[id];
      if (!inTheirs) {
        if (!(inBase && _same(ov, b![id]))) merged[id] = ov;
        continue;
      }
      if (!inOurs) {
        if (!(inBase && _same(tv, b![id]))) merged[id] = tv;
        continue;
      }
      if (_same(ov, tv)) {
        merged[id] = ov;
      } else if (inBase && _same(ov, b![id])) {
        merged[id] = tv;
      } else if (inBase && _same(tv, b![id])) {
        merged[id] = ov;
      } else {
        merged[id] = theirsWins ? tv : ov;
        conflict = true;
      }
    }
    out[layer] = merged;
  }
  return _EntryMerge(_encodeLike(ours, out), conflict);
}

// ---------------------------------------------------------------- value shapes

/// Preferences hold lists either natively or as a JSON string, depending on the
/// key's age; both shapes are accepted so a merge never depends on that choice.
List<String>? _stringList(Object? value) {
  final decoded = _decodeJson(value);
  if (decoded is! List) return null;
  return [for (final entry in decoded) if (entry is String) entry];
}

List<Map<String, Object?>>? _objectList(Object? value) {
  final decoded = _decodeJson(value);
  if (decoded is! List) return null;
  return [
    for (final entry in decoded)
      if (entry is Map) entry.cast<String, Object?>(),
  ];
}

Map<String, Object?>? _entryMap(Object? value) {
  final decoded = _decodeJson(value);
  if (decoded is! Map) return null;
  return decoded.cast<String, Object?>();
}

Object? _decodeJson(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return null;
    try {
      return jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
  }
  return value;
}

/// Keep the shape the key arrived in: a JSON string stays a JSON string.
Object? _encodeLike(Object? original, Object merged) =>
    original is String ? jsonEncode(merged) : merged;

bool _same(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i += 1) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_same(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}
