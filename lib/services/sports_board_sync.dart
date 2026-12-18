import 'dart:convert';

import '../models/channel.dart';
import '../models/sports.dart';
import 'sports_board_disk_cache.dart';
import 'sports_channel_matcher.dart';
import 'sports_match_inputs.dart';
import 'storage_service.dart';

/// A per-day Sports Hub mapping that travels through household sync.
///
/// Only the event key, fixture identity and compact channel rows are shared.
/// Scores, descriptions, stream URLs and provider details stay local. Channel
/// IDs resolve against the receiving device's catalogue, with raw channel ID,
/// EPG ID and exact name as fallbacks for a separately added playlist.
class SportsBoardSync {
  SportsBoardSync._();

  static String dayKey(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  static Map<String, Object?> _decodeRoot(String? raw) {
    if (raw == null || raw.trim().isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is Map)
            entry.key as String: {
              for (final row in (entry.value as Map).entries)
                if (row.key is String && row.value is Map)
                  row.key as String: {
                    for (final field in (row.value as Map).entries)
                      '${field.key}': field.value,
                  },
            },
        };
    } catch (_) {
      return {};
    }
  }

  static DateTime? _entryExpiry(Object? value) {
    if (value is! Map) return null;
    final raw = value['x'];
    if (raw is! num) return null;
    return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  }

  static Map<String, Object?> _encodeMatch(ChannelMatch match) => {
        ...encodeChannelMatch(match),
        'raw': match.channel.rawId,
        if (match.channel.epgId.isNotEmpty) 'epg': match.channel.epgId,
        'name': match.channel.name,
      };

  static DateTime _expiryFor(SportsGame game, DateTime now) {
    final end = game.end;
    if (end != null && end.isAfter(now)) return end;
    if (game.start.isAfter(now)) {
      return game.start.add(const Duration(hours: 6));
    }
    return now.add(const Duration(hours: 6));
  }

  /// Update the household mapping with this device's completed answers for
  /// [day]. Other days and events not on this board are kept while current;
  /// expired rows and old days are pruned. Returns true when the stored value
  /// changed.
  static Future<bool> write(
    StorageService storage, {
    required DateTime day,
    required List<SportsGame> games,
    required Map<String, List<ChannelMatch>> matches,
    required SportsMatchPicks picks,
    required DateTime now,
  }) async {
    if (games.isEmpty || matches.isEmpty) return false;
    final root = _decodeRoot(storage.getSportsBoardMap());
    final keepDays = {
      dayKey(day.subtract(const Duration(days: 1))),
      dayKey(day),
      dayKey(day.add(const Duration(days: 1))),
    };
    final pruned = <String, Map<String, Object?>>{};
    for (final entry in root.entries) {
      if (!keepDays.contains(entry.key)) continue;
      final rows = <String, Object?>{};
      final dayRows = entry.value as Map<String, Object?>;
      for (final item in dayRows.entries) {
        final expiry = _entryExpiry(item.value);
        if (expiry != null && expiry.isAfter(now)) rows[item.key] = item.value;
      }
      if (rows.isNotEmpty) pruned[entry.key] = rows;
    }
    final today = pruned[dayKey(day)] ?? <String, Object?>{};
    for (final game in games) {
      final key = SportsChannelPicks.eventKey(game);
      final rows = matches[key];
      if (rows == null || rows.isEmpty) continue;
      final expiry = _expiryFor(game, now);
      if (!expiry.isAfter(now)) continue;
      today[key] = {
        'f': SportsChannelMatcher.matchingIdentity(game, picks),
        'x': expiry.millisecondsSinceEpoch,
        'm': rows.take(8).map(_encodeMatch).toList(),
      };
    }
    if (today.isNotEmpty) pruned[dayKey(day)] = today;
    if (pruned.isEmpty) return false;
    final encoded = jsonEncode({
      for (final key in pruned.keys.toList()..sort()) key: pruned[key],
    });
    if (encoded == storage.getSportsBoardMap()) return false;
    await storage.setSportsBoardMap(encoded);
    return true;
  }

  /// Resolve the shared mapping for [games] from [storage]. Entries with a
  /// different fixture identity, an expired horizon or no live channel are
  /// skipped so the normal background pass can replace them.
  static Map<String, List<ChannelMatch>> matchesFor(
    StorageService storage, {
    required DateTime day,
    required List<SportsGame> games,
    required SportsMatchPicks picks,
    required DateTime now,
    required Channel? Function(String id) channelById,
    required Iterable<Channel> channels,
  }) {
    final dayRows = _decodeRoot(storage.getSportsBoardMap())[dayKey(day)];
    if (dayRows is! Map || dayRows.isEmpty) return const {};
    final byRaw = <String, List<Channel>>{};
    final byEpg = <String, List<Channel>>{};
    final byName = <String, List<Channel>>{};
    for (final channel in channels) {
      final raw = channel.rawId;
      if (raw.isNotEmpty) (byRaw[raw] ??= []).add(channel);
      final epg = channel.epgId.trim().toLowerCase();
      if (epg.isNotEmpty) (byEpg[epg] ??= []).add(channel);
      final name = channel.name.trim().toLowerCase();
      if (name.isNotEmpty) (byName[name] ??= []).add(channel);
    }
    Channel? resolve(Map row) {
      final id = row['id'];
      if (id is! String || id.isEmpty) return null;
      final exact = channelById(id);
      if (exact != null) return exact;
      final sep = id.indexOf('::');
      final raw = sep >= 0 ? id.substring(sep + 2) : id;
      final byRawMatch = byRaw[raw];
      if (byRawMatch != null && byRawMatch.length == 1) return byRawMatch.single;
      final epg = row['epg'];
      if (epg is String && epg.trim().isNotEmpty) {
        final epgMatch = byEpg[epg.trim().toLowerCase()];
        if (epgMatch != null && epgMatch.length == 1) return epgMatch.single;
      }
      final name = row['name'];
      if (name is String && name.trim().isNotEmpty) {
        final nameMatch = byName[name.trim().toLowerCase()];
        if (nameMatch != null && nameMatch.length == 1) return nameMatch.single;
      }
      return null;
    }

    final result = <String, List<ChannelMatch>>{};
    for (final game in games) {
      final key = SportsChannelPicks.eventKey(game);
      final entry = dayRows[key];
      if (entry is! Map) continue;
      final expiry = _entryExpiry(entry);
      if (expiry == null || !expiry.isAfter(now)) continue;
      if (entry['f'] != SportsChannelMatcher.matchingIdentity(game, picks)) {
        continue;
      }
      final rows = entry['m'];
      if (rows is! List) continue;
      final resolved = <ChannelMatch>[];
      for (final raw in rows) {
        if (raw is! Map) continue;
        final channel = resolve(raw);
        if (channel == null) continue;
        try {
          final reason = MatchReason.values.byName(raw['reason'] as String);
          final programme = raw['programme'];
          final match = ChannelMatch(
            channel,
            reason,
            (raw['score'] as num).toInt(),
            detail: raw['detail'] as String?,
            programme:
                programme == null ? null : decodeProgramme(programme),
            supportingBroadcasts:
                (raw['support'] as List? ?? const []).cast<String>(),
          );
          resolved.add(match);
        } catch (_) {
          // Skip one malformed row; the rest of the event still applies.
        }
      }
      if (resolved.isNotEmpty) result[key] = resolved;
    }
    return result;
  }
}
