import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nox_iptv/services/epg_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/storage_service.dart';

class _DeltaGuideDb extends EpgDatabase {
  Map<String, List<EpgRow>> rows = {};
  @override
  Future<void> open() async {}
  @override
  Future<void> clearAll() async {
    rows.clear();
  }

  @override
  Future<Map<String, List<EpgRow>>> programmesNowNext(int now) async {
    final until = now + const Duration(hours: 4).inMilliseconds;
    return {
      for (final entry in rows.entries)
        if (entry.value
            .where((r) => r.stopMs > now && r.startMs < until)
            .toList()
          case final kept when kept.isNotEmpty)
          entry.key: kept,
    };
  }

  @override
  Future<Map<String, List<EpgRow>>> programmesFor(
      List<String> ids, int from) async {
    return {
      for (final id in ids)
        if (rows[id] case final list?)
          id: list.where((r) => r.stopMs > from).toList(),
    };
  }

  @override
  Future<void> insertBatch(
      List<EpgRow> batch, String sourceId, int generation) async {
    for (final row in batch) {
      final channel = rows[row.channelId] ??= [];
      channel.removeWhere((r) => r.startMs == row.startMs);
      channel.add(row);
    }
  }

  @override
  Future<Set<String>> insertBatchTrackingChanges(
      List<EpgRow> batch, String sourceId, int generation) async {
    final changed = <String>{};
    for (final row in batch) {
      EpgRow? old;
      for (final candidate in rows[row.channelId] ?? const <EpgRow>[]) {
        if (candidate.startMs == row.startMs) old = candidate;
      }
      if (old == null ||
          old.stopMs != row.stopMs ||
          old.title != row.title ||
          old.description != row.description ||
          old.isLive != row.isLive) {
        changed.add(row.channelId);
      }
    }
    await insertBatch(batch, sourceId, generation);
    return changed;
  }

  @override
  Future<void> deleteStaleFromSource(String sourceId, int generation) async {}
  @override
  Future<Set<String>> deleteStaleFromSourceTrackingChanges(
      String sourceId, int generation) async {
    await deleteStaleFromSource(sourceId, generation);
    return const {};
  }

  @override
  Future<void> deleteEndedBefore(int cutoff) async {}
}

class _DeltaStorage extends StorageService {
  @override
  Future<void> deleteCacheFile(String name) async {}
}

EpgRow _row(String id, String title, DateTime now) => (
      channelId: id,
      startMs: now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
      stopMs: now.add(const Duration(minutes: 55)).millisecondsSinceEpoch,
      title: title,
      description: null,
      isLive: false
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('guide deltas name changed channels and fall back for unknown changes',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _DeltaStorage();
    await storage.init();
    final now = DateTime.now();
    final db = _DeltaGuideDb()
      ..rows = {
        'a': [_row('a', 'Old A', now)],
        'b': [_row('b', 'Old B', now)],
      };
    final guide = EpgService(storage, database: db);
    addTearDown(guide.dispose);
    await guide.init();
    final start = (guide.changeRevision, guide.currentGuideRevision);
    expect(guide.guideChannelsChangedSince(start), isEmpty);

    guide.portalSources = () => [
          (
            id: 'portal',
            load: () async => [_row('a', 'New A', now)],
          ),
        ];
    await guide.refreshPortal('portal');
    expect(guide.guideChannelsChangedSince(start), {'a'});
    final afterRefresh =
        (guide.changeRevision, guide.currentGuideRevision);

    // On-demand full-row load: a changed current programme bumps the current
    // revision and records only that channel.
    final rowsLoaded = Completer<void>();
    guide.guideRowsLoaded.addListener(() {
      if (!rowsLoaded.isCompleted) rowsLoaded.complete();
    });
    db.rows['b'] = [_row('b', 'New B', now)];
    guide.getPrograms('b');
    await rowsLoaded.future;
    expect(guide.guideChannelsChangedSince(afterRefresh), {'b'});
    final afterLoad = (guide.changeRevision, guide.currentGuideRevision);
    expect(afterLoad.$2, afterRefresh.$2 + 1);

    // An untracked notify and an unknown starting version cannot be narrowed.
    guide.notifyListeners();
    expect(guide.guideChannelsChangedSince(afterLoad), isNull);
    expect(guide.guideChannelsChangedSince((0, 0)), isNull);
    expect(guide.guideChannelsChangedSince('other'), isNull);
  });

  test('a later programme change notifies and names its channel', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _DeltaStorage();
    await storage.init();
    final now = DateTime.now();
    final db = _DeltaGuideDb()
      ..rows = {
        'a': [_row('a', 'Old A', now)],
        'b': [_row('b', 'Old B', now)],
      };
    final guide = EpgService(storage, database: db);
    addTearDown(guide.dispose);
    await guide.init();
    final start = (guide.changeRevision, guide.currentGuideRevision);
    guide.portalSources = () => [
          (
            id: 'portal',
            load: () async => [
              _row('a', 'Old A', now),
              (
                channelId: 'b',
                startMs: now.add(const Duration(hours: 6)).millisecondsSinceEpoch,
                stopMs:
                    now.add(const Duration(hours: 7)).millisecondsSinceEpoch,
                title: 'Late B',
                description: null,
                isLive: false
              ),
            ],
          ),
        ];
    await guide.refreshPortal('portal');
    expect(guide.guideChannelsChangedSince(start), {'b'});
  });

  test('a later-only guide refresh drops cached full rows', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _DeltaStorage();
    await storage.init();
    final now = DateTime.now();
    final db = _DeltaGuideDb()
      ..rows = {
        'a': [_row('a', 'Old A', now)],
      };
    final guide = EpgService(storage, database: db);
    addTearDown(guide.dispose);
    await guide.init();
    var loaded = Completer<void>();
    guide.guideRowsLoaded.addListener(() {
      if (!loaded.isCompleted) loaded.complete();
    });
    guide.getPrograms('a');
    await loaded.future;
    expect(guide.getPrograms('a').map((p) => p.title), ['Old A']);

    final start = (guide.changeRevision, guide.currentGuideRevision);
    guide.portalSources = () => [
          (
            id: 'portal',
            load: () async => [
              _row('a', 'Old A', now),
              (
                channelId: 'a',
                startMs: now.add(const Duration(hours: 6)).millisecondsSinceEpoch,
                stopMs: now.add(const Duration(hours: 7)).millisecondsSinceEpoch,
                title: 'Late A',
                description: null,
                isLive: false
              ),
            ],
          ),
        ];
    await guide.refreshPortal('portal');
    expect(guide.guideChannelsChangedSince(start), {'a'});
    loaded = Completer<void>();
    guide.getPrograms('a');
    await loaded.future;
    expect(guide.getPrograms('a').map((p) => p.title),
        containsAll(['Old A', 'Late A']));
  });

  test('multiple guide deltas accumulate between syncs', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _DeltaStorage();
    await storage.init();
    final now = DateTime.now();
    final db = _DeltaGuideDb()
      ..rows = {
        'a': [_row('a', 'Old A', now)],
        'b': [_row('b', 'Old B', now)],
        'c': [_row('c', 'Old C', now)],
      };
    final guide = EpgService(storage, database: db);
    addTearDown(guide.dispose);
    await guide.init();
    final start = (guide.changeRevision, guide.currentGuideRevision);
    guide.portalSources = () => [
          (
            id: 'portal',
            load: () async => [
              _row('a', 'New A', now),
              _row('b', 'Old B', now),
              _row('c', 'Old C', now),
            ],
          ),
        ];
    await guide.refreshPortal('portal');
    guide.portalSources = () => [
          (
            id: 'portal',
            load: () async => [
              _row('a', 'New A', now),
              _row('b', 'New B', now),
              _row('c', 'Old C', now),
            ],
          ),
        ];
    await guide.refreshPortal('portal');
    expect(guide.guideChannelsChangedSince(start), {'a', 'b'});
  });

  test('refresh row tracking reports inserted, changed and deleted channels',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final connection =
        await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(connection.close);
    await connection.execute('CREATE TABLE programme ('
        'channel_id TEXT, start INTEGER, stop INTEGER, title TEXT, '
        'descr TEXT, live INTEGER, source_url TEXT, gen INTEGER, '
        'PRIMARY KEY (channel_id, start))');
    final db = EpgDatabase.withConnection(connection);
    EpgRow row(String channel, int start, String title) => (
          channelId: channel,
          startMs: start,
          stopMs: start + 3600000,
          title: title,
          description: null,
          isLive: false
        );
    expect(
        await db.insertBatchTrackingChanges(
            [row('a', 1000, 'A'), row('b', 1000, 'B')], 'src', 1),
        {'a', 'b'});
    expect(
        await db.insertBatchTrackingChanges(
            [row('a', 1000, 'A'), row('b', 1000, 'B')], 'src', 2),
        isEmpty);
    expect(
        await db.insertBatchTrackingChanges([row('a', 1000, 'A2')], 'src', 3),
        {'a'});
    expect(await db.deleteStaleFromSourceTrackingChanges('src', 3), {'b'});
  });
}
