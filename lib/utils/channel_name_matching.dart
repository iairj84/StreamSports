/// Conservative cross-provider channel-name matching. Normalize region prefixes/suffixes and
/// quality markers, then require exact token sets to avoid merging distinct regional
/// channels.
library;

/// Pure quality/format markers — safe to discard when comparing names,
/// since they never distinguish one real channel from another the way a
/// region, city, or service-tier word does.
const Set<String> _qualityTokens = {
  'HD',
  'HEVC',
  'UHD',
  'FHD',
  'SD',
  'HDR',
  'H265',
  'H264',
  'RAW',
};

/// Splits off a leading region/category tag before the first `|`, `:`, or
/// ` - ` — whichever a given name actually uses (see this file's own doc
/// comment for the three real conventions this was built against).
/// Leaves the name untouched if none of them appear at all.
String _stripLeadingTag(String name) {
  var bestIndex = -1;
  var bestSepLength = 0;
  for (final sep in const ['|', ':', ' - ']) {
    final idx = name.indexOf(sep);
    if (idx > 0 && (bestIndex == -1 || idx < bestIndex)) {
      bestIndex = idx;
      bestSepLength = sep.length;
    }
  }
  if (bestIndex == -1) return name;
  return name.substring(bestIndex + bestSepLength);
}

/// The token set a channel name reduces to for matching — upper-cased,
/// punctuation-normalized words with the leading region/category tag and
/// any pure quality tokens removed. `+` is kept as part of a word (not
/// treated as punctuation to strip) specifically so `ESPN+` stays
/// distinct from `ESPN` rather than both collapsing to the same token.
Set<String> normalizedChannelTokens(String name) =>
    orderedChannelTokens(name).toSet();

/// [normalizedChannelTokens] in the order the name carries them, first copy of
/// a repeated word only. Set comparison never needs this; a caller deciding
/// whether a channel merely *ends* in a provider decoration does.
List<String> orderedChannelTokens(String name) {
  final withoutTag = _stripLeadingTag(name);
  final upper = withoutTag.toUpperCase();
  final tokens = <String>[];
  final seen = <String>{};
  var start = -1;
  // Preserve the existing ASCII \w/+ token rules after Unicode uppercasing,
  // without allocating a cleaned copy and a split list for every channel.
  for (var i = 0; i <= upper.length; i++) {
    final c = i < upper.length ? upper.codeUnitAt(i) : -1;
    final word =
        (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95 || c == 43;
    if (word) {
      if (start < 0) start = i;
    } else if (start >= 0) {
      final token = upper.substring(start, i);
      if (!_qualityTokens.contains(token) && seen.add(token)) tokens.add(token);
      start = -1;
    }
  }
  return tokens;
}

/// True only on an exact token-set match (both directions, so neither
/// name is missing something the other has) — see this file's own doc
/// comment for why this is exact rather than fuzzy.
bool channelNamesMatch(String a, String b) =>
    canonicalChannelKey(a).isNotEmpty &&
    canonicalChannelKey(a) == canonicalChannelKey(b);

final RegExp _nameCoreCharacter = RegExp(r'[\p{L}\p{N}+]', unicode: true);
final RegExp _nonNameCoreCharacter =
    RegExp(r'[^\p{L}\p{N}+]', unicode: true);

/// The letters, digits and `+` of [name], upper-cased — what two copies of one
/// channel share however the provider decorates a copy: "SPT | ESPN",
/// "SPT|ESPN*" and "SPT | ESPN *" all reduce to `SPTESPN`. `+` is kept because
/// it is part of a name ("ESPN+"), not decoration.
String channelNameCore(String name) =>
    name.toUpperCase().replaceAll(_nonNameCoreCharacter, '');

/// True when [name] ends in decoration rather than a letter, digit or `+` —
/// the provider's usual way of marking a duplicate feed ("ESPN*"). Only
/// meaningful next to another name with the same [channelNameCore]; a quality
/// variant ("ESPN HD") has a different core and is never mistaken for one.
bool hasTrailingNameMarker(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return false;
  return !_nameCoreCharacter.hasMatch(String.fromCharCode(trimmed.runes.last));
}

/// Words a provider appends to name an *alternative feed* of the channel before
/// them — "ESPN BK", "ESPN BACKUP", "ESPN ALT" — as opposed to a quality
/// marker ("ESPN HD"), which describes the same feed rather than a spare one.
const Set<String> backupFeedWords = {'BK', 'BACKUP', 'ALT'};

final RegExp _trailingWord = RegExp(r'([A-Za-z0-9+]+)\s*$');

/// The backup word [name] ends in, upper-cased, or null when it ends in a word.
/// Only the last word counts: a channel that happens to contain "BK" earlier
/// ("BK Racing") is not a backup feed.
String? trailingBackupWord(String name) {
  final match = _trailingWord.firstMatch(name);
  if (match == null) return null;
  final word = match.group(1)!.toUpperCase();
  return backupFeedWords.contains(word) ? word : null;
}

/// [canonicalChannelKey] with a trailing [backupFeedWords] word dropped, so
/// "ESPN BK" compares equal to "ESPN" the way "SPT | ESPN" already does. A
/// name with no backup word reduces to exactly [canonicalChannelKey].
String canonicalChannelKeyWithoutBackup(String name) {
  final match = _trailingWord.firstMatch(name);
  if (match != null &&
      backupFeedWords.contains(match.group(1)!.toUpperCase())) {
    final rest = name.substring(0, match.start).trim();
    if (rest.isNotEmpty) return canonicalChannelKey(rest);
  }
  return canonicalChannelKey(name);
}

/// [normalizedChannelTokens] collapsed into one comparable/hashable
/// `String` (sorted, so token order in the original name never matters)
/// — lets a bulk "auto-pair everything" operation bucket hundreds or
/// thousands of channels by this key once, up front, rather than
/// recomputing and comparing token sets pairwise for every candidate
/// (quadratic — noticeable on a real catalog this size, not just in
/// theory). Empty for a name that reduces to nothing (rare, but a title
/// that's *only* quality tokens isn't unheard of) — callers treat that as
/// "never matches anything", same as [channelNamesMatch] does.
String canonicalChannelKey(String name) {
  final tokens = normalizedChannelTokens(name).toList()..sort();
  return tokens.join('\u0000');
}
