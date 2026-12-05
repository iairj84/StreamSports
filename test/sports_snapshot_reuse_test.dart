import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/models/sports_progress.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/storage_service.dart';

class _Guide extends EpgService {
  _Guide(super.storage);
  final current = <String, EpgProgram>{}, next = <String, EpgProgram>{};
  final schedule = <EpgProgram>[];
  int queries = 0;
  @override
  int get currentGuideRevision => guideRowsLoaded.value;
  @override
  EpgProgram? getCurrentProgram(String id) => current[id];
  @override
  EpgProgram? getNextProgram(String id) => next[id];
  @override
  Future<List<EpgProgram>> findProgrammesByTitle(
      DateTime from, DateTime to, List<String> terms,
      {List<String>? channelIds}) async {
    queries++;
    return schedule
        .where((p) =>
            p.start.isBefore(to) &&
            p.stop.isAfter(from) &&
            terms.any(p.title.toLowerCase().contains))
        .toList();
  }
}

/// The same guide, served through the store's slice read the way a real one is,
/// so a snapshot can be warmed rather than read from memory alone. Kept apart
/// from [_Guide] so the memory-only tests above keep their path.
class _SlicedGuide extends _Guide {
  _SlicedGuide(super.storage);

  /// Reads the matcher made through the store — what a warmed snapshot saves.
  int slices = 0;

  @override
  Future<Map<String, List<EpgProgram>>> sportsGuideSlice(
      Iterable<String> channelIds) async {
    slices++;
    final rows = <String, List<EpgProgram>>{};
    for (final id in channelIds) {
      final found = [
        if (current[id] case final p?) p,
        if (next[id] case final p?) p,
        for (final p in schedule)
          if (p.channelId == id) p,
      ];
      if (found.isNotEmpty) rows[id] = found;
    }
    return rows;
  }
}

/// A store-backed guide whose first read is held open, so one full pass can
/// occupy the worker while later requests queue behind it.
class _GatedGuide extends _SlicedGuide {
  _GatedGuide(super.storage, this.gate);

  final Completer<void> gate;
  final started = Completer<void>();

  @override
  Future<Map<String, List<EpgProgram>>> sportsGuideSlice(
      Iterable<String> channelIds) async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    return super.sportsGuideSlice(channelIds);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  late _Guide guide;
  late SportsChannelMatcher worker;
  late SportsChannelPicks picks;
  late DateTime now;
  late SportsGame game;
  late List<Channel> channels;
  final stages = <SportsWorkStage>[];
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    now = DateTime.utc(2026, 10, 31, 12, 10);
    guide = _Guide(storage)..lastUpdated = now;
    worker = SportsChannelMatcher.background(guide, clock: () => now);
    picks = SportsChannelPicks.load(storage);
    channels = [
      for (final id in ['1', '2', '3'])
        Channel(
            id: 'p::$id',
            rawId: id,
            playlistId: 'p',
            name: 'Local Channel $id',
            group: 'General',
            url: 'https://example.invalid/$id',
            epgIdOverride: id)
    ];
    game = SportsGame(
        id: 'fixture',
        league: sportsLeagueById('nhl')!,
        start: now.subtract(const Duration(minutes: 10)),
        state: GameState.live,
        statusText: 'Live',
        home: const SportsTeam(
            id: 'h',
            name: 'Boston Bruins',
            shortName: 'Bruins',
            abbreviation: 'BOS'),
        away: const SportsTeam(
            id: 'a',
            name: 'Toronto Maple Leafs',
            shortName: 'Maple Leafs',
            abbreviation: 'TOR'));
    await worker.prepare(channels);
    stages.clear();
  });
  tearDown(() {
    worker.dispose();
    guide.dispose();
  });
  EpgProgram programme(String id, String title, {String? description}) =>
      EpgProgram(
          channelId: id,
          title: title,
          description: description,
          start: game.start,
          stop: game.start.add(const Duration(hours: 2)));
  Future<Map<String, List<ChannelMatch>>> match() async {
    stages.clear();
    return worker.matchDay([game], picks,
        includePossible: true, onStatus: (s) => stages.add(s.stage));
  }

  Object signature(Map<String, List<ChannelMatch>> rows) => {
        for (final e in rows.entries)
          e.key: [
            for (final m in e.value)
              [
                m.channel.id,
                m.reason,
                m.score,
                m.isConfident,
                m.detail,
                m.programme?.title,
                m.programme?.description,
                m.programme?.start,
                m.programme?.stop
              ]
          ]
      };
  Future<void> equalsFresh(Map<String, List<ChannelMatch>> result) async {
    final fresh = SportsChannelMatcher(guide, clock: () => now);
    addTearDown(fresh.dispose);
    await fresh.prepare(channels);
    expect(signature(result),
        signature(await fresh.matchDay([game], picks, includePossible: true)));
  }

  void seed() {
    final p = programme('1', 'NHL: Boston Bruins vs Toronto Maple Leafs');
    guide.current['1'] = p;
    guide.schedule.add(p);
    guide.current['2'] =
        programme('2', 'Evening News', description: 'Headlines and weather.');
  }

  test('the hub\'s first pass reuses the snapshot the warm-up read', () async {
    // A clean matcher on a store-backed guide, so the warm-up has something to
    // read and the first pass has something to reuse.
    final sliced = _SlicedGuide(storage)..lastUpdated = now;
    addTearDown(sliced.dispose);
    final warm = SportsChannelMatcher.background(sliced, clock: () => now);
    addTearDown(warm.dispose);
    final p = programme('1', 'NHL: Boston Bruins vs Toronto Maple Leafs');
    sliced.current['1'] = p;
    sliced.schedule.add(p);
    // What startup now does while the viewer is still on Live TV: index, then
    // discovery and the guide snapshot, with no screen to report progress to.
    await warm.prepare(channels, discover: true);
    await warm.primeGuide();
    // Discovery starts alongside the index and is deliberately not awaited; let
    // it finish so its read cannot be mistaken for the first pass reading.
    await pumpEventQueue();
    final warmed = sliced.slices;
    expect(warmed, greaterThan(0),
        reason: 'the warm-up is what reads the guide in the first place');
    final first =
        await warm.matchDay([game], picks, includePossible: true);
    expect(sliced.slices, warmed,
        reason: 'The hub\'s first pass must match on the warmed snapshot');
    expect(first.values.single.first.channel.id, 'p::1');
  });

  test('a name-only pass does not build the now/next snapshot', () async {
    final sliced = _SlicedGuide(storage)..lastUpdated = now;
    addTearDown(sliced.dispose);
    final runner = SportsChannelMatcher.background(sliced, clock: () => now);
    addTearDown(runner.dispose);
    final named = Channel(
        id: 'p::named',
        rawId: 'named',
        playlistId: 'p',
        name: 'Boston Bruins vs Toronto Maple Leafs',
        group: 'Sports',
        url: 'https://example.invalid/named',
        epgIdOverride: 'named');
    await runner.prepare([named]);
    // The hub's live pass: names and broadcasters only, published while the
    // viewer waits, so the full-catalogue snapshot is not worth its cost here.
    final hinted = await runner.matchDay([game], picks,
        includeGuide: false, includePossible: true);
    expect(sliced.slices, 0,
        reason: 'A pass with no guide may not read the store for a snapshot '
            'it cannot use');
    expect(hinted.values.single.map((m) => m.channel.id), contains('p::named'),
        reason: 'Skipping the snapshot must not cost the name match');
    await runner.matchDay([game], picks, includePossible: true);
    expect(sliced.slices, 1,
        reason: 'The full pass that follows still reads the guide once');
  });

  test('the hub\'s live pass jumps the warm-up queued behind it', () async {
    final gate = Completer<void>();
    final sliced = _GatedGuide(storage, gate)..lastUpdated = now;
    addTearDown(sliced.dispose);
    final runner = SportsChannelMatcher.background(sliced, clock: () => now);
    addTearDown(runner.dispose);
    final p = programme('1', 'NHL: Boston Bruins vs Toronto Maple Leafs');
    sliced.current['1'] = p;
    sliced.schedule.add(p);
    await runner.prepare(channels);
    final order = <String>[];
    // A full pass holds the worker, the way startup's guided work does.
    final busy = runner.matchDay([game], picks, includePossible: true);
    await sliced.started.future;
    final warm = runner.primeGuide(
        onStatus: (update) => order.add('warm:${update.stage.name}'));
    final live = runner.matchDay([game], picks,
        interactive: true,
        includeGuide: false,
        includePossible: true,
        onStatus: (update) => order.add('live:${update.stage.name}'));
    gate.complete();
    await Future.wait([busy, warm, live]);
    expect(order, contains('live:matching'));
    expect(order.indexOf('live:matching'),
        lessThan(order.indexOf('warm:guideSnapshot')));
  });

  test('discovery is an explicit switch, not a side effect of a sink',
      () async {
    // Discovery is skipped for small catalogues (a second scan would cost more
    // than it saves), so the switch is only observable on a provider-sized one.
    final many = [
      for (var i = 0; i < 4096; i++)
        Channel(
            id: 'p::$i',
            rawId: '$i',
            playlistId: 'p',
            name: 'Channel $i',
            group: 'General',
            url: 'https://example.invalid/$i',
            epgIdOverride: 'e$i'),
    ];
    Future<int> indexReads({required bool discover}) async {
      final sliced = _SlicedGuide(storage)..lastUpdated = now;
      addTearDown(sliced.dispose);
      final runner = SportsChannelMatcher.background(sliced, clock: () => now);
      addTearDown(runner.dispose);
      await runner.prepare(many, discover: discover);
      await pumpEventQueue();
      return sliced.slices;
    }

    final quiet = await indexReads(discover: false);
    final eager = await indexReads(discover: true);
    expect(quiet, 0, reason: 'Indexing channels reads no guide evidence');
    expect(eager, greaterThan(0),
        reason: 'discover asks for guide events with nobody to report to');
  });

  test(
      'unrelated snapshot turnover preserves completed matching and original expiry',
      () async {
    seed();
    final first = await match();
    expect(first.values.single.first.channel.id, 'p::1');
    guide.current['2'] =
        programme('2', 'Local Weather', description: 'Forecast for tomorrow.');
    guide.guideRowsLoaded.value++;
    final retained = await match();
    expect(signature(retained), signature(first));
    expect(stages, isNot(contains(SportsWorkStage.programmes)),
        reason: 'No programme index or rescoring for unrelated evidence');
    await equalsFresh(retained);
    now = now.add(const Duration(minutes: 5, seconds: 1));
    await match();
    expect(stages, contains(SportsWorkStage.programmes),
        reason: 'Reuse must not renew the original five-minute expiry');
  });
  for (final change in ['current', 'next', 'removed']) {
    test('consulted channel $change change is rechecked', () async {
      seed();
      await match();
      if (change == 'current') {
        guide.current['1'] = programme('1', 'WTA Tennis');
      } else if (change == 'next') {
        guide.next['1'] = programme('1', 'WTA Tennis');
      } else {
        guide.current.remove('1');
      }
      guide.guideRowsLoaded.value++;
      final result = await match();
      expect(stages, contains(SportsWorkStage.programmes));
      await equalsFresh(result);
      if (change == 'current') {
        expect(result.values.single, isEmpty);
      }
    });
  }
  test('new synopsis match on a previously unrelated channel is not missed',
      () async {
    guide.current['3'] = programme('3', 'Live NHL');
    expect((await match()).values.single, isEmpty);
    guide.current['3'] = programme('3', 'Live NHL',
        description: 'Boston Bruins vs Toronto Maple Leafs. Live ice hockey.');
    guide.guideRowsLoaded.value++;
    final result = await match();
    expect(stages, contains(SportsWorkStage.programmes));
    expect(result.values.single.first.channel.id, 'p::3');
    expect(result.values.single.first.isConfident, true);
    await equalsFresh(result);
  });
  test('underlying guide refresh invalidates queries and dependencies together',
      () async {
    seed();
    await match();
    final queries = guide.queries;
    guide.current.clear();
    guide.schedule.clear();
    guide.notifyListeners();
    final result = await match();
    expect(guide.queries, greaterThan(queries));
    expect(result.values.single, isEmpty);
    await equalsFresh(result);
  });
  test('a changed tennis feed does not rescore an independent hockey batch',
      () async {
    seed();
    final tennis = SportsGame(
        id: 'tennis',
        league: sportsLeagueById('tennis.atp')!,
        start: game.start,
        state: GameState.live,
        statusText: 'Live',
        home: const SportsTeam(
            id: 's',
            name: 'Jannik Sinner',
            shortName: 'Sinner',
            abbreviation: ''),
        away: const SportsTeam(
            id: 'a',
            name: 'Carlos Alcaraz',
            shortName: 'Alcaraz',
            abbreviation: ''),
        event: const SportsEventInfo(title: 'Paris Masters'));
    final p =
        programme('3', 'ATP Paris Masters: Jannik Sinner vs Carlos Alcaraz');
    guide.current['3'] = p;
    guide.schedule.add(p);
    final hockey = await match();
    final first = await worker.matchDay([tennis], picks, includePossible: true);
    expect(first.values.single.first.channel.id, 'p::3');
    guide.current['3'] = programme('3', 'NHL Hockey');
    guide.guideRowsLoaded.value++;
    expect(signature(await match()), signature(hockey));
    expect(stages, isNot(contains(SportsWorkStage.programmes)));
    final result =
        await worker.matchDay([tennis], picks, includePossible: true);
    expect(result.values.single, isEmpty);
  });
}
