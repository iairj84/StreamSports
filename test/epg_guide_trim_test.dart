import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nox_iptv/services/epg_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hour = 3600000;

  List<EpgRow> guide(List<String> channels, int fromHour, int toHour) => [
        for (final channel in channels)
          for (var h = fromHour; h < toHour; h++)
            (
              channelId: channel,
              startMs: h * hour,
              stopMs: (h + 1) * hour,
              title: '$channel $h',
              description: null,
              isLive: false
            ),
      ];

  Future<Database> openTestDb() async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 4, onCreate: (db, _) async {
      await db.execute('''
        CREATE TABLE programme (
          channel_id TEXT NOT NULL,
          start INTEGER NOT NULL,
          stop INTEGER NOT NULL,
          title TEXT NOT NULL,
          descr TEXT,
          live INTEGER NOT NULL DEFAULT 0,
          source_url TEXT NOT NULL,
          gen INTEGER NOT NULL,
          PRIMARY KEY (channel_id, start)
        ) WITHOUT ROWID
      ''');
      await db.execute('CREATE INDEX idx_programme_stop ON programme(stop)');
      await db.execute(
          'CREATE INDEX idx_programme_source ON programme(source_url, gen)');
    }));
    addTearDown(db.close);
    return db;
  }

  test('trim keeps exactly what one sweep kept, and repeats cleanly', () async {
    final connection = await openTestDb();
    final epg = EpgDatabase.withConnection(connection);
    final channels = [for (var i = 0; i < 90; i++) 'ch$i'];
    await epg.insertBatch(guide(channels, 0, 100), 'src', 1);
    const cut = 90 * hour + 1;
    Future<List<String>> left() async => [
          for (final r in await connection.rawQuery(
              'SELECT channel_id, start FROM programme '
              'ORDER BY channel_id, start'))
            '${r['channel_id']} ${(r['start'] as int) ~/ hour}',
        ];

    final expected = [
      for (final r in await connection.rawQuery('SELECT channel_id, start, stop '
          'FROM programme ORDER BY channel_id, start'))
        if ((r['stop'] as int) >= cut)
          '${r['channel_id']} ${(r['start'] as int) ~/ hour}',
    ];
    await epg.deleteEndedBefore(cut);
    expect(await left(), expected);
    expect(expected.length, 900);

    await epg.deleteEndedBefore(cut);
    expect(await left(), expected, reason: 'Nothing left to remove');
  });

  test('trim list comes from the stop index, never the whole table', () async {
    final connection = await openTestDb();
    final plan = await connection
        .rawQuery('EXPLAIN QUERY PLAN ${EpgDatabase.trimSql}', [hour]);
    final text = plan.map((r) => r['detail']).join(' | ');
    expect(text, contains('stop<?'));
    expect(text, isNot(contains('SCAN programme')));
  });

  test('stale deletes search by channel key, not the source index', () async {
    final connection = await openTestDb();
    final plan = await connection.rawQuery(
        'EXPLAIN QUERY PLAN DELETE FROM programme '
        'WHERE channel_id IN (?, ?) AND ${EpgDatabase.staleDeleteWhere}',
        ['ch0', 'ch1', 'u', 2]);
    final text = plan.map((r) => r['detail']).join(' | ');
    expect(text, contains('PRIMARY KEY'), reason: text);
    expect(text, isNot(contains('idx_programme_source')));
  });

  test('a guide that drops many channels and rows deletes only its own rows',
      () async {
    final connection = await openTestDb();
    final epg = EpgDatabase.withConnection(connection);
    final channels = [for (var i = 0; i < 64; i++) 'ch$i'];
    await epg.insertBatch(guide(channels, 0, 30), 'u', 1);
    await epg.insertBatch(guide(['x'], 0, 5), 'other', 1);
    await epg.insertBatch(guide(channels.sublist(0, 20), 0, 10), 'u', 2);

    final changed = await epg.deleteStaleFromSourceTrackingChanges('u', 2);

    expect(changed, channels.toSet());
    final rows = await connection.rawQuery(
        'SELECT channel_id, COUNT(*) AS n FROM programme GROUP BY channel_id');
    final counts = {for (final r in rows) r['channel_id']: r['n'] as int};
    expect(counts.length, 21);
    expect(counts['x'], 5, reason: 'Another source stays untouched');
    for (var i = 0; i < 20; i++) {
      expect(counts['ch$i'], 10);
    }

    await epg.insertBatch(guide(['ch0'], 20, 25), 'u', 3);
    await epg.deleteStaleFromSource('u', 3);
    final remaining = await connection.rawQuery(
        'SELECT COUNT(*) AS n FROM programme WHERE source_url = ?', ['u']);
    expect(remaining.single['n'], 5);
  });
}
