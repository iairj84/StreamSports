import 'dart:convert';

import '../models/channel.dart';

/// What one live category holds, as a short comparable string.
///
/// Count plus a hash of every `rawId` and name in the category: a channel the
/// provider adds during the day changes it, as does a rename or a removal,
/// while the order the panel happens to list them in does not.
String liveCategorySignature(Iterable<Channel> channels) {
  final rows = [
    for (final channel in channels) '${channel.rawId}\u0000${channel.name}',
  ]..sort();
  var hash = 0x811c9dc5;
  void mix(int unit) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }

  for (final row in rows) {
    for (final unit in row.codeUnits) {
      mix(unit);
    }
    mix(0x1f);
  }
  return '${rows.length}:${hash.toRadixString(16)}';
}

/// One cheap question to an Xtream panel: the live category list as it stands,
/// plus the channels of a single category.
class LiveProbeRequest {
  const LiveProbeRequest({required this.categoryId, required this.categoryNames});

  /// The category whose channels are wanted.
  final String categoryId;

  /// Category id -> display name, from the same answer, so a newly added or
  /// renamed category is visible next to the channels.
  final Map<String, String> categoryNames;
}

/// The panel's answer to [LiveProbeRequest].
class LiveProbeAnswer {
  const LiveProbeAnswer({
    required this.categoryId,
    required this.categoryNames,
    required this.channels,
  });

  final String categoryId;
  final Map<String, String> categoryNames;
  final List<Channel> channels;
}

/// What a probe found. `null` from the probe itself means nothing was asked;
/// a result with nothing changed is the ordinary case.
class LiveCategoryProbeResult {
  const LiveCategoryProbeResult({
    required this.categoryName,
    this.added = 0,
    this.removed = 0,
    this.categoriesChanged = false,
  });

  final String categoryName;

  /// Channels the merged category gained and lost.
  final int added;
  final int removed;

  /// The category list itself moved — a category was added, removed or
  /// renamed. One category's channels cannot cover that, so the caller
  /// fetches the live list the ordinary way.
  final bool categoriesChanged;

  bool get changed => added > 0 || removed > 0;
}

/// State the scoped probe keeps between ticks.
///
/// [cursor] is which live category the next probe asks, so every category in a
/// panel gets a turn without one tick ever downloading the whole list.
/// [signatures] is what the app held for a category the last time it looked,
/// keyed by the provider's category id (two categories can share a display
/// name). [names] is the id -> name map those signatures were taken against,
/// which is what tells a category-level change apart from a channel one.
class LiveProbeIndex {
  LiveProbeIndex({
    this.cursor = 0,
    Map<String, String>? signatures,
    Map<String, String>? names,
  })  : signatures = signatures ?? <String, String>{},
        names = names ?? <String, String>{};

  int cursor;
  final Map<String, String> signatures;
  final Map<String, String> names;

  /// Null when [raw] is not an index this version wrote, so a corrupt or older
  /// file is rebuilt from the next sync instead of failing the probe.
  static LiveProbeIndex? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final signatures = decoded['signatures'];
      final names = decoded['names'];
      if (signatures is! Map || names is! Map) return null;
      final cursor = decoded['cursor'];
      return LiveProbeIndex(
        cursor: cursor is int && cursor >= 0 ? cursor : 0,
        signatures: {
          for (final entry in signatures.entries) '${entry.key}': '${entry.value}',
        },
        names: {
          for (final entry in names.entries) '${entry.key}': '${entry.value}',
        },
      );
    } catch (_) {
      return null;
    }
  }

  String encode() =>
      jsonEncode({'cursor': cursor, 'signatures': signatures, 'names': names});
}
