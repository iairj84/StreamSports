import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/sports_board_sync.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/utils/constants.dart';

class _Picks implements SportsMatchPicks {
  @override
  String? channelIdFor(SportsGame game) => null;
}

SportsGame _game({String id = 'one', DateTime? end}) => SportsGame(
      id: id,
      league: sportsLeagueById('eng.1')!,
      start: DateTime(2026, 12, 18, 18),
      end: end ?? DateTime(2026, 12, 18, 20),
      state: GameState.live,
      statusText: 'Live',
      home: const SportsTeam(
          id: 'h', name: 'Everton', shortName: 'Everton', abbreviation: 'EVE'),
      away: const SportsTeam(
          id: 'a', name: 'Leeds', shortName: 'Leeds', abbreviation: 'LEE'),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  late _Picks picks;
  final now = DateTime(2026, 12, 18, 19);
  Channel phoneChannel = Channel(
      id: 'phone::101',
      rawId: '101',
      playlistId: 'phone',
      name: 'Event Feed HD',
      group: 'Sports',
      url: 'https://example.invalid/secret');
  Channel tvChannel = Channel(
      id: 'tv::999',
      rawId: '999',
      playlistId: 'tv',
      name: 'Event Feed HD',
      group: 'Sports',
      url: 'https://example.invalid/other');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    picks = _Picks();
  });

  test('a shared day mapping resolves a channel on another playlist by raw id',
      () async {
    final game = _game();
    final key = SportsChannelPicks.eventKey(game);
    final match = ChannelMatch(phoneChannel, MatchReason.guide, 500);
    await SportsBoardSync.write(storage,
        day: now,
        games: [game],
        matches: {
          key: [match]
        },
        picks: picks,
        now: now);
    final raw = storage.getSportsBoardMap();
    expect(raw, isNotNull);
    expect(raw!, isNot(contains('secret')));
    expect(raw, isNot(contains('example.invalid')));

    // Different playlist id but the provider raw id is the same: fall back.
    final sameRaw = Channel(
        id: 'tv::101',
        rawId: '101',
        playlistId: 'tv',
        name: 'Different name',
        group: 'Sports',
        url: 'https://example.invalid/tv');
    final resolved = SportsBoardSync.matchesFor(storage,
        day: now,
        games: [game],
        picks: picks,
        now: now,
        channelById: (_) => null,
        channels: [sameRaw]);
    expect(resolved[key]!.single.channel.id, 'tv::101');
    expect(resolved[key]!.single.reason, MatchReason.guide);

    // Exact channel ID wins when the synced playlist matches.
    final exact = SportsBoardSync.matchesFor(storage,
        day: now,
        games: [game],
        picks: picks,
        now: now,
        channelById: (id) => id == 'phone::101' ? phoneChannel : null,
        channels: [tvChannel]);
    expect(exact[key]!.single.channel.id, 'phone::101');
  });

  test('expired entries and old days are pruned', () async {
    final short = _game(end: DateTime(2026, 12, 18, 19, 30));
    final key = SportsChannelPicks.eventKey(short);
    await SportsBoardSync.write(storage,
        day: now,
        games: [short],
        matches: {
          key: [ChannelMatch(phoneChannel, MatchReason.guide, 500)]
        },
        picks: picks,
        now: now);
    final later = DateTime(2026, 12, 18, 19, 31);
    expect(
        SportsBoardSync.matchesFor(storage,
            day: now,
            games: [short],
            picks: picks,
            now: later,
            channelById: (_) => phoneChannel,
            channels: [phoneChannel]),
        isEmpty,
        reason: 'An ended event mapping is not reused');

    final nextDay = DateTime(2026, 12, 21, 19);
    await SportsBoardSync.write(storage,
        day: nextDay,
        games: [_game(id: 'other', end: DateTime(2026, 12, 21, 20))],
        matches: {
          'eng.1:other': [ChannelMatch(phoneChannel, MatchReason.guide, 500)]
        },
        picks: picks,
        now: nextDay);
    final decoded =
        (jsonDecode(storage.getSportsBoardMap()!) as Map).keys.toList();
    expect(decoded, ['2026-12-21']);
  });

  test('household sync merges day mappings per event', () {
    const key = AppConstants.keySportsBoardMap;
    expect(defaultSyncKeyKind(key), SyncKeyKind.jsonEntries);
    final base = jsonEncode({
      '2026-12-18': {
        'eng.1:a': {'f': 'fa', 'm': []}
      }
    });
    final ours = jsonEncode({
      '2026-12-18': {
        'eng.1:a': {'f': 'fa', 'm': []},
        'eng.1:ours': {'f': 'fo', 'm': []}
      },
      '2026-12-19': {
        'eng.1:next': {'f': 'fn', 'm': []}
      }
    });
    final theirs = jsonEncode({
      '2026-12-18': {
        'eng.1:a': {'f': 'fa', 'm': []},
        'eng.1:theirs': {'f': 'ft', 'm': []}
      }
    });
    final merged = mergeSyncSnapshots(
      base: SyncSnapshot(values: {key: base}),
      ours: SyncSnapshot(values: {key: ours}, stamps: {key: 200}),
      theirs: SyncSnapshot(values: {key: theirs}, stamps: {key: 100}),
    );
    final decoded =
        jsonDecode(merged.values[key]! as String) as Map<String, dynamic>;
    expect((decoded['2026-12-18'] as Map).keys,
        containsAll(['eng.1:a', 'eng.1:ours', 'eng.1:theirs']));
    expect((decoded['2026-12-19'] as Map).keys, contains('eng.1:next'));
  });
}
