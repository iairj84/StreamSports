import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/sports_browse_cache.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/sports_match_session.dart';

class _Picks implements SportsMatchPicks {
  @override
  String? channelIdFor(SportsGame game) => null;
}

void main() {
  final now = DateTime(2026, 10, 26, 10);
  final channel = Channel(
      id: 'one',
      rawId: 'one',
      playlistId: 'p',
      name: 'Event feed',
      group: 'Sports',
      url: 'https://example.invalid/secret-stream');
  final picks = _Picks();
  final programme = EpgProgram(
      channelId: 'one',
      title: 'Everton v Leeds',
      start: now,
      stop: now.add(const Duration(minutes: 30)));
  SportsGame fixture(
          {String id = 'one',
          DateTime? start,
          DateTime? end,
          DateTime? listingEnd}) =>
      SportsGame(
        id: id,
        league: sportsLeagueById('eng.1')!,
        start: start ?? now,
        end: end,
        state: GameState.live,
        statusText: 'Live',
        home: const SportsTeam(
            id: 'h',
            name: 'Everton',
            shortName: 'Everton',
            abbreviation: 'EVE',
            score: '1'),
        away: const SportsTeam(
            id: 'a',
            name: 'Leeds',
            shortName: 'Leeds',
            abbreviation: 'LEE',
            score: '0'),
        onlineBroadcasts: listingEnd == null
            ? const []
            : [
                SportsBroadcast('Sky', source: 'listing', expiresAt: listingEnd)
              ],
      );
  SportsGame guideGame({DateTime? start, DateTime? end, String id = 'guide-1'}) =>
      SportsGame(
        id: id,
        league: sportsLeagueById('eng.1')!.withGuideCard(),
        start: start ?? now,
        end: end ?? now.add(const Duration(minutes: 30)),
        state: GameState.live,
        statusText: 'Live · guide',
        home: const SportsTeam(
            id: '', name: 'Guide title', shortName: 'Guide title', abbreviation: ''),
        away: const SportsTeam(
            id: '', name: 'Guide title', shortName: 'Guide title', abbreviation: ''),
        source: 'Channel guide',
        event: const SportsEventInfo(title: 'Everton v Leeds'),
        guideProgrammes: [programme],
      );
  SportsBoardDiskKey key({int catalogue = 42, DateTime? guideUpdatedAt}) =>
      SportsBoardDiskKey(
        day: '2026-10-26',
        viewerId: 'viewer',
        onlineExtras: false,
        catalogueFingerprint: catalogue,
        guideUpdatedAt: guideUpdatedAt ?? DateTime(2026, 10, 26, 9),
      );
  SportsMatchSession completed(List<SportsGame> games) {
    final session = SportsMatchSession()
      ..updateInputs(games, picks, 1, now);
    final rows = {
      for (final game in games)
        SportsChannelPicks.eventKey(game): [
          ChannelMatch(channel, MatchReason.guide, 500, programme: programme)
        ]
    };
    session.apply(rows, session.identities, 1, now, complete: true);
    return session;
  }

  late Directory temp;
  late String path;
  late SportsBrowseCache cache;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('sports-board-');
    path = '${temp.path}${Platform.pathSeparator}board.json';
    cache = SportsBrowseCache()..enableDisk(path: path);
  });
  tearDown(() async {
    cache.disableDisk();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('completed board, guide discovery and games round-trip to disk', () async {
    final match = fixture();
    final guide = guideGame();
    final session = completed([match, guide]);
    final diskKey = key();
    cache.save('memory', session, [guide], 'signature', now,
        games: [match, guide],
        guideDiscovery: ('rev', 1),
        guideDiscoveryUntil: now.add(const Duration(minutes: 10)),
        guideVersion: ('rev', 1),
        diskKey: diskKey);
    await cache.diskWritten;
    expect(File(path).existsSync(), isTrue);
    final raw = File(path).readAsStringSync();
    expect(raw.contains('secret-stream'), isFalse,
        reason: 'No stream URL belongs in the derived board file');
    expect(raw.contains('Everton'), isTrue,
        reason: 'The board keeps its matched game data');

    final restored = await cache.restoreFromDisk(
        key: diskKey,
        now: now.add(const Duration(minutes: 1)),
        channelById: (id) => id == 'one' ? channel : null,
        catalogue: 7);
    expect(restored, isNotNull);
    expect(restored!.boardGames, hasLength(2));
    expect(restored.guideGames, hasLength(1));
    expect(restored.guideGames.single.isGuideEvent, isTrue);
    expect(restored.guideGames.single.league.kind, SportsKind.broadcast);
    expect(restored.guideDiscovery, isNotNull);
    expect(restored.guideUpdatedAt, diskKey.guideUpdatedAt);
    final sessionRestored = restored.restoreSession(
        at: now.add(const Duration(minutes: 1)), catalogue: 7);
    expect(sessionRestored.matches.values.expand((m) => m), hasLength(2));
    expect(sessionRestored.matches.values.first.single.channel, same(channel));
    expect(sessionRestored.wasCompleted('eng.1:one'), isTrue);
    expect(sessionRestored.checked, isEmpty,
        reason: 'A restored answer still owes its background recheck');
    expect(sessionRestored.recheckingCount, 2);

    // Fresh inputs keep the restored rows while the silent pass is pending.
    sessionRestored.updateInputs(
        [match, guide], picks, 7, now.add(const Duration(minutes: 1)),
        evidenceVersion: ('rev', 2));
    expect(sessionRestored.matches.values.expand((m) => m), hasLength(2));
    expect(sessionRestored.checked, isEmpty);
    sessionRestored.apply({
      'eng.1:one': sessionRestored.matches['eng.1:one']!,
      'eng.1:guide-1': sessionRestored.matches['eng.1:guide-1']!,
    }, sessionRestored.identities, 7, now.add(const Duration(minutes: 1)),
        complete: true);
    expect(sessionRestored.checked, hasLength(2));
  });

  test('only completed boards write disk, and partial saves keep the old file',
      () async {
    final game = fixture();
    final session = SportsMatchSession()..updateInputs([game], picks, 1, now);
    session.apply({
      'eng.1:one': [ChannelMatch(channel, MatchReason.guide, 500, programme: programme)]
    }, session.identities, 1, now, complete: true);
    cache.save('memory', session, [], null, now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(File(path).existsSync(), isFalse,
        reason: 'A partial pass must not fill the disk slot');

    cache.save('memory', session, [], 'signature', now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(File(path).existsSync(), isTrue);
    cache.save('memory', SportsMatchSession(), [], null, now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(File(path).existsSync(), isTrue);
    expect(
        await cache.restoreFromDisk(
            key: key(),
            now: now,
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNotNull);
  });

  test('guide refresh and playlist change clear the saved board', () async {
    final game = fixture();
    final session = completed([game]);
    cache.save('memory', session, [], 'signature', now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(File(path).existsSync(), isTrue);

    expect(
        await cache.restoreFromDisk(
            key: key(guideUpdatedAt: DateTime(2026, 10, 26, 9, 5)),
            now: now,
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse,
        reason: 'A guide refresh invalidates the old file');

    cache.save('memory', session, [], 'signature', now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(
        await cache.restoreFromDisk(
            key: key(catalogue: 43),
            now: now,
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse,
        reason: 'A playlist catalogue change clears the old file');

    cache.save('memory', session, [], 'signature', now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(
        await cache.restoreFromDisk(
            key: SportsBoardDiskKey(
                day: '2026-10-27',
                viewerId: 'viewer',
                onlineExtras: false,
                catalogueFingerprint: 42,
                guideUpdatedAt: DateTime(2026, 10, 26, 9)),
            now: now,
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse, reason: 'A new day clears it');
  });

  test('event boundaries prune expired guide cards and matches', () async {
    final match = fixture(listingEnd: now.add(const Duration(minutes: 10)));
    final ended = fixture(id: 'ended', end: now.add(const Duration(minutes: 5)));
    final guide = guideGame(end: now.add(const Duration(minutes: 5)));
    final session = completed([match, ended, guide]);
    cache.save('memory', session, [guide], 'signature', now,
        games: [match, ended, guide],
        guideDiscovery: 'marker',
        guideDiscoveryUntil: now.add(const Duration(minutes: 10)),
        diskKey: key());
    await cache.diskWritten;

    final later = now.add(const Duration(minutes: 6));
    final early = await cache.restoreFromDisk(
        key: key(),
        now: later,
        channelById: (id) => id == 'one' ? channel : null,
        catalogue: 1);
    expect(early, isNotNull);
    expect(early!.guideGames, isEmpty,
        reason: 'The guide card ended at its programme boundary');
    expect(early.boardGames.map((g) => g.id), isNot(contains('ended')),
        reason: 'An ended fixture card is pruned at its boundary');
    expect(early.boardGames.map((g) => g.id), contains('one'));
    final earlySession =
        early.restoreSession(at: later, catalogue: 1);
    expect(earlySession.matches.containsKey('eng.1:one'), isTrue,
        reason: 'The still-current fixture keeps its answer');
    expect(earlySession.matches.containsKey('eng.1:guide-1'), isFalse);

    final afterListing = now.add(const Duration(minutes: 11));
    final expired = await cache.restoreFromDisk(
        key: key(),
        now: afterListing,
        channelById: (id) => id == 'one' ? channel : null,
        catalogue: 1);
    // The listing boundary has not reached the snapshot's retention window,
    // but no guide discovery remains and the fixture boundary has passed.
    expect(expired, isNotNull);
    expect(expired!.guideDiscovery, isNull,
        reason: 'The discovery window also ended');
    expect(expired.restoreSession(at: afterListing, catalogue: 1).matches, isEmpty);

    expect(
        await cache.restoreFromDisk(
            key: key(),
            now: now.add(SportsBrowseCache.retention),
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse,
        reason: 'A snapshot past its retention window is cleared');
  });

  test('a missing channel or damaged file clears the snapshot', () async {
    final game = fixture();
    cache.save('memory', completed([game]), [], 'signature', now,
        games: [game], diskKey: key());
    await cache.diskWritten;
    expect(
        await cache.restoreFromDisk(
            key: key(),
            now: now,
            channelById: (_) => null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse,
        reason: 'A playlist change that removed a channel clears it');

    File(path).writeAsStringSync('{not json');
    expect(
        await cache.restoreFromDisk(
            key: key(),
            now: now,
            channelById: (id) => id == 'one' ? channel : null,
            catalogue: 1),
        isNull);
    expect(File(path).existsSync(), isFalse);
  });
}
