import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/backup_service.dart';
import 'package:nox_iptv/services/cloud_sync_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/sync_client.dart';
import 'package:nox_iptv/services/sync_crypto.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/utils/constants.dart';

class _Stored {
  const _Stored(this.version, this.body);
  final int version;
  final Uint8List body;
}

/// The smallest in-memory store that speaks the sync protocol: GET/PUT
/// `/api/sync/<id>` with ETag and If-Match. No Worker process is needed.
class _Store {
  _Store._(this._server);

  final HttpServer _server;
  final Map<String, _Stored> _snapshots = {};

  /// Every GET's `If-None-Match`, in order, so a test can prove a routine
  /// idle poll was conditional rather than a full download.
  final List<String?> getIfNoneMatch = [];
  int puts = 0;

  /// Holds a GET open so a test can make a local edit mid-round.
  Duration getDelay = Duration.zero;

  String get base => 'http://127.0.0.1:${_server.port}';

  static Future<_Store> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final store = _Store._(server);
    server.listen((request) async {
      await store._handle(request);
    });
    return store;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final match = RegExp(r'^/api/sync/([^/]+)$').firstMatch(request.uri.path);
    if (match == null) {
      request.response.statusCode = 404;
      await request.response.close();
      return;
    }
    final id = match.group(1)!;
    if (request.method == 'GET') {
      if (getDelay > Duration.zero) await Future<void>.delayed(getDelay);
      final snapshot = _snapshots[id];
      if (snapshot == null) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      final known = request.headers.value('if-none-match');
      getIfNoneMatch.add(known);
      request.response.headers.set('etag', '"${snapshot.version}"');
      if (known == '"${snapshot.version}"') {
        request.response.statusCode = 304;
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.add(snapshot.body);
      await request.response.close();
      return;
    }
    if (request.method == 'PUT') {
      final chunks = <int>[];
      await for (final chunk in request) {
        chunks.addAll(chunk);
      }
      final current = _snapshots[id];
      final expected = current?.version ?? 0;
      final ifMatch = request.headers.value('if-match');
      if (ifMatch != null && ifMatch != '"$expected"') {
        request.response.statusCode = 412;
        await request.response.close();
        return;
      }
      final version = expected + 1;
      puts += 1;
      _snapshots[id] = _Stored(version, Uint8List.fromList(chunks));
      request.response.statusCode = 204;
      request.response.headers.set('etag', '"$version"');
      await request.response.close();
      return;
    }
    request.response.statusCode = 404;
    await request.response.close();
  }
}

Future<StorageService> _storage() async {
  SharedPreferences.setMockInitialValues({});
  final storage = StorageService();
  await storage.init();
  return storage;
}

/// Storage whose first preference replacement waits on a gate, so a startup
/// sync can time out while its write is still in flight.
class _GatedWriteStorage extends StorageService {
  final Completer<void> writeEntered = Completer<void>();
  final Completer<void> releaseWrite = Completer<void>();

  @override
  Future<bool> replaceRawPreferences(
    Map<String, Object?> values, {
    required Iterable<String> remove,
    bool Function()? isCancelled,
  }) async {
    if (!writeEntered.isCompleted) writeEntered.complete();
    await releaseWrite.future;
    return super.replaceRawPreferences(values,
        remove: remove, isCancelled: isCancelled);
  }
}

Future<SyncKeys> _link(StorageService storage, String server) async {
  final keys = await SyncKeys.generate();
  await storage.setSyncSecret(base64Encode(keys.secret));
  await storage.setSyncServer(server);
  return keys;
}

/// An address that refuses connections, for a failed startup pull.
Future<String> _deadServer() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return 'http://127.0.0.1:$port';
}

SyncSnapshot _favs(List<String> values) =>
    SyncSnapshot(values: {AppConstants.keyFavorites: values});

String _playlistsJson(List<String> names) => jsonEncode([
      for (var i = 0; i < names.length; i += 1)
        {
          'id': 'p${i + 1}',
          'name': names[i],
          'mode': 'm3u',
          'm3uUrl': 'https://example.test/p${i + 1}.m3u',
          'sortOrder': i,
          'createdAt': '2026-01-01T00:00:00.000',
        },
    ]);

Future<SyncRemote> _read(SyncKeys keys, String server) async {
  final client = SyncClient(base: server);
  try {
    return await client.fetch(keys: keys, deviceId: 'test-read-device');
  } finally {
    client.close();
  }
}

Future<void> _push(
  SyncKeys keys,
  String server,
  SyncSnapshot local, {
  required SyncSnapshot base,
  required int version,
}) async {
  final client = SyncClient(base: server);
  try {
    await client.sync(
      keys: keys,
      deviceId: 'test-other-device',
      local: local,
      base: base,
      version: version,
    );
  } finally {
    client.close();
  }
}

void main() {
  test('an idle running TV pulls remote changes with If-None-Match', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final storage = await _storage();
    final keys = await _link(storage, store.base);
    await _push(keys, store.base, _favs(['tsn']),
        base: const SyncSnapshot(values: <String, Object?>{}), version: 0);

    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();
    expect(storage.getFavorites(), {'tsn'});

    // Another TV edits the household after this one finished starting.
    final remote = await _read(keys, store.base);
    await _push(
      keys,
      store.base,
      SyncSnapshot(
        values: {
          ...remote.snapshot.values,
          AppConstants.keyFavorites: ['tsn', 'cbcs'],
        },
        stamps: {
          ...remote.snapshot.stamps,
          AppConstants.keyFavorites:
              DateTime.now().millisecondsSinceEpoch + 1000,
        },
      ),
      base: remote.snapshot,
      version: remote.version,
    );
    final putsBeforeIdle = store.puts;

    store.getIfNoneMatch.clear();
    await sync.tick();

    expect(store.getIfNoneMatch, ['"${remote.version}"'],
        reason: 'an idle poll asks only for changes since its version');
    expect(storage.getFavorites(), {'tsn', 'cbcs'},
        reason: 'the remote edit arrives without a restart or local edit');
    expect(store.puts, putsBeforeIdle,
        reason: 'an idle pull must not upload the snapshot back');

    store.getIfNoneMatch.clear();
    await sync.tick();
    expect(store.getIfNoneMatch, ['"${remote.version + 1}"']);
    expect(store.puts, putsBeforeIdle);
    expect(storage.getFavorites(), {'tsn', 'cbcs'});
    sync.stop();
  });

  test('startup timeout cancels a late preference write', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final keys = await SyncKeys.generate();
    await _push(
      keys,
      store.base,
      _favs(['remote']),
      base: const SyncSnapshot(values: <String, Object?>{}),
      version: 0,
    );

    SharedPreferences.setMockInitialValues({});
    final storage = _GatedWriteStorage();
    await storage.init();
    await storage.setSyncSecret(base64Encode(keys.secret));
    await storage.setSyncServer(store.base);
    await storage.setFavorites({'local'});

    final sync = CloudSyncService(storage);
    final runFuture = sync.syncBeforeLoad(
        budget: const Duration(milliseconds: 150));
    await storage.writeEntered.future.timeout(const Duration(seconds: 2));
    expect(await runFuture, isNull);

    // The response arrived before the deadline, but the write was still waiting
    // when the budget expired. Letting it through must not change anything.
    storage.releaseWrite.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(storage.getFavorites(), {'local'},
        reason: 'a late write after the startup budget is cancelled');
    expect(storage.getSyncCursor(), isNull);
    sync.stop();
  });

  test('a local edit keeps a fresh stamp and wins over a concurrent edit',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final storage = await _storage();
    final keys = await _link(storage, store.base);
    await storage.setLanguage('en');

    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();
    sync.stop();

    final remote = await _read(keys, store.base);
    final baseStamp = remote.snapshot.stamps[AppConstants.keyLanguage]!;
    expect(baseStamp, greaterThan(0),
        reason: 'the first upload stamps the key');

    // Another TV changes the same setting from the same base.
    await _push(
      keys,
      store.base,
      SyncSnapshot(
        values: {
          ...remote.snapshot.values,
          AppConstants.keyLanguage: 'de',
        },
        stamps: {
          ...remote.snapshot.stamps,
          AppConstants.keyLanguage: baseStamp + 1,
        },
      ),
      base: remote.snapshot,
      version: remote.version,
    );

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await storage.setLanguage('fr');
    await sync.flush();

    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keyLanguage], 'fr',
        reason: 'the newer local edit must not lose to the older remote one');
  });

  test('a local edit is not pushed back over a newer remote change', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final storage = await _storage();
    final keys = await _link(storage, store.base);
    await storage.setLanguage('en');

    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();
    await storage.setLanguage('fr');
    await sync.flush();

    final afterFr = await _read(keys, store.base);
    expect(afterFr.snapshot.values[AppConstants.keyLanguage], 'fr');

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await _push(
      keys,
      store.base,
      SyncSnapshot(
        values: {
          ...afterFr.snapshot.values,
          AppConstants.keyLanguage: 'de',
        },
        stamps: {
          ...afterFr.snapshot.stamps,
          AppConstants.keyLanguage: DateTime.now().millisecondsSinceEpoch,
        },
      ),
      base: afterFr.snapshot,
      version: afterFr.version,
    );

    // A change to another key makes this TV pull and merge the remote one.
    await storage.setFavorites({'tsn'});
    await sync.flush();
    sync.stop();

    // The next launch applies the deferred setting.
    final next = CloudSyncService(storage);
    await next.syncBeforeLoad();
    next.stop();

    expect(storage.rawPreferences()[AppConstants.keyLanguage], 'de',
        reason: 'the old local value must not overwrite the newer remote one');
  });

  test('joining mid-session applies live keys now and holds the rest',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final keys = await SyncKeys.generate();
    final remotePlaylists = jsonEncode([
      {
        'id': 'remote',
        'name': 'Household',
        'mode': 'm3u',
        'm3uUrl': 'https://example.test/household.m3u',
        'sortOrder': 0,
        'createdAt': '2026-01-01T00:00:00.000',
      },
    ]);
    final seed = SyncSnapshot(
      values: {
        AppConstants.keyFavorites: ['tsn'],
        AppConstants.keyLanguage: 'fr',
        AppConstants.keyPlaylists: remotePlaylists,
      },
      stamps: {
        AppConstants.keyFavorites: 100,
        AppConstants.keyLanguage: 100,
        AppConstants.keyPlaylists: 100,
      },
    );
    await _push(
      keys,
      store.base,
      seed,
      base: const SyncSnapshot(values: <String, Object?>{}),
      version: 0,
    );

    final storage = await _storage();
    await storage.setSyncSecret(base64Encode(keys.secret));
    await storage.setSyncServer(store.base);
    await storage.setFavorites({'local'});
    await storage.setLanguage('en');
    final localPlaylists = jsonEncode([
      {
        'id': 'local',
        'name': 'Mine',
        'mode': 'm3u',
        'm3uUrl': 'https://example.test/mine.m3u',
        'sortOrder': 0,
        'createdAt': '2026-01-01T00:00:00.000',
      },
    ]);
    await storage.replaceRawPreferences(
      {AppConstants.keyPlaylists: localPlaylists},
      remove: const [],
    );

    final sync = CloudSyncService(storage);
    await sync.joinHousehold();
    sync.stop();

    expect(storage.getFavorites(), containsAll(['local', 'tsn']),
        reason: 'live lists apply at once');
    expect(storage.rawPreferences()[AppConstants.keyLanguage], 'en',
        reason: 'a setting waits for the next launch');
    expect(storage.getPlaylists().map((p) => p.id), ['local'],
        reason: 'playlists wait for the next launch');

    // A running service still holds the old deferred value and saves it back.
    // That must not look like a fresh edit and overwrite the household.
    await storage.setLanguage('en');
    await sync.flush();
    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keyLanguage], 'fr',
        reason: 'the old in-memory value must not be pushed over the household');

    final next = CloudSyncService(storage);
    await next.syncBeforeLoad();
    next.stop();

    expect(storage.rawPreferences()[AppConstants.keyLanguage], 'fr');
    expect(storage.getPlaylists().map((p) => p.id),
        containsAll(['local', 'remote']));
  });

  test('a stale device does not overwrite a key missing from its cursor',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final keys = await SyncKeys.generate();
    await _push(
      keys,
      store.base,
      const SyncSnapshot(
        values: {AppConstants.keyLanguage: 'fr'},
        stamps: {AppConstants.keyLanguage: 100},
      ),
      base: const SyncSnapshot(values: <String, Object?>{}),
      version: 0,
    );
    final remote = await _read(keys, store.base);

    final storage = await _storage();
    await storage.setSyncSecret(base64Encode(keys.secret));
    await storage.setSyncServer(store.base);
    await storage.setLanguage('en');
    // An old cursor knows the version but has never agreed on the language key.
    await storage.setSyncCursor(jsonEncode({
      'version': remote.version,
      'values': <String, Object?>{},
      'stamps': <String, int>{},
      'applied': <String, String>{},
    }));

    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();
    sync.stop();

    expect(storage.rawPreferences()[AppConstants.keyLanguage], 'fr',
        reason: 'an unknown local value must not outrank the household');
    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keyLanguage], 'fr');
  });

  test('a backup restore on a linked TV replaces the household snapshot',
      () async {
    final temp = await Directory.systemTemp.createTemp('sync-restore-test');
    addTearDown(() => temp.delete(recursive: true));
    final store = await _Store.start();
    addTearDown(store.close);
    final storage = await _storage();
    final keys = await _link(storage, store.base);
    await storage.setLanguage('fr');
    final backup = await BackupService.create(storage, directory: temp);
    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();
    sync.stop();

    // The household moves on after the backup was taken.
    await storage.setLanguage('de');
    await sync.flush();

    // Restoring the backup and publishing it makes the restored copy the
    // household state instead of being reverted by the next pull.
    await BackupService.restore(storage, backup);
    await sync.pushLocalReplace();

    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keyLanguage], 'fr',
        reason: 'the restored snapshot must win over the older store value');
  });

  test('playlist connection metadata stays local and does not revert edits',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final storage = await _storage();
    final keys = await _link(storage, store.base);
    final localPlaylists = jsonEncode([
      {
        'id': 'p1',
        'name': 'Main',
        'mode': 'm3u',
        'm3uUrl': 'https://example.test/main.m3u',
        'sortOrder': 0,
        'createdAt': '2026-01-01T00:00:00.000',
        'activeConnections': 4,
        'lastWorkingServer': 'https://example.test',
      },
    ]);
    await storage.replaceRawPreferences(
      {AppConstants.keyPlaylists: localPlaylists},
      remove: const [],
    );

    final sync = CloudSyncService(storage);
    await sync.syncBeforeLoad();

    final remote = await _read(keys, store.base);
    final remoteList = jsonDecode(
        remote.snapshot.values[AppConstants.keyPlaylists] as String) as List;
    expect(remoteList.single.containsKey('activeConnections'), isFalse,
        reason: 'connection metadata never leaves this device');

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final renamed = jsonEncode([
      {
        'id': 'p1',
        'name': 'Living room',
        'mode': 'm3u',
        'm3uUrl': 'https://example.test/main.m3u',
        'sortOrder': 0,
        'createdAt': '2026-01-01T00:00:00.000',
      },
    ]);
    await _push(
      keys,
      store.base,
      SyncSnapshot(
        values: {
          ...remote.snapshot.values,
          AppConstants.keyPlaylists: renamed,
        },
        stamps: {
          ...remote.snapshot.stamps,
          AppConstants.keyPlaylists: DateTime.now().millisecondsSinceEpoch,
        },
      ),
      base: remote.snapshot,
      version: remote.version,
    );

    // This TV only refreshed its connection count.
    final refreshed = jsonEncode([
      {
        'id': 'p1',
        'name': 'Main',
        'mode': 'm3u',
        'm3uUrl': 'https://example.test/main.m3u',
        'sortOrder': 0,
        'createdAt': '2026-01-01T00:00:00.000',
        'activeConnections': 7,
        'lastWorkingServer': 'https://example.test',
      },
    ]);
    await storage.replaceRawPreferences(
      {AppConstants.keyPlaylists: refreshed},
      remove: const [],
    );
    await sync.flush();
    sync.stop();

    final next = CloudSyncService(storage);
    await next.syncBeforeLoad();
    next.stop();

    final saved = jsonDecode(
        storage.rawPreferences()[AppConstants.keyPlaylists] as String) as List;
    expect(saved.single['name'], 'Living room');
    expect(saved.single['activeConnections'], 7,
        reason: 'local connection metadata is kept when the remote edit lands');
    expect(saved.single['lastWorkingServer'], 'https://example.test');
  });

  test('Check now pulls a playlist added on another TV and applies it idle',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.replaceRawPreferences(
      {AppConstants.keyPlaylists: _playlistsJson(['Main'])},
      remove: const [],
    );
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.stop();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    var reloads = 0;
    syncB.attachLive(
      canApplyIdle: () => true,
      reloadPlaylists: () async => reloads += 1,
    );
    expect(b.getPlaylists().map((p) => p.id), ['p1']);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await a.replaceRawPreferences(
      {AppConstants.keyPlaylists: _playlistsJson(['Main', 'New'])},
      remove: const [],
    );
    await syncA.flush();
    syncA.stop();

    // TV B has no local edit of its own: Check now must still ask the store.
    await syncB.checkNow();
    expect(syncB.lastFailure, isNull);
    expect(b.getPlaylists().map((p) => p.id), ['p1', 'p2'],
        reason: 'the new playlist lands without restarting the app');
    expect(reloads, 1, reason: 'the playlist sessions reload from storage');
    syncB.stop();
  });

  test('a playlist that arrives while a stream runs applies once idle',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.replaceRawPreferences(
      {AppConstants.keyPlaylists: _playlistsJson(['Main'])},
      remove: const [],
    );
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    var playing = true;
    var reloads = 0;
    syncB.attachLive(
      canApplyIdle: () => !playing,
      reloadPlaylists: () async => reloads += 1,
    );

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await a.replaceRawPreferences(
      {AppConstants.keyPlaylists: _playlistsJson(['Main', 'New'])},
      remove: const [],
    );
    await syncA.flush();
    syncA.stop();

    await syncB.checkNow();
    expect(b.getPlaylists().map((p) => p.id), ['p1'],
        reason: 'a playlist list never swaps under a playing stream');
    expect(reloads, 0);

    playing = false;
    await syncB.flush();
    expect(b.getPlaylists().map((p) => p.id), ['p1', 'p2'],
        reason: 'once nothing plays, the agreed playlist list is written');
    expect(reloads, 1);
    syncB.stop();
  });

  test('joining a household while idle loads its playlists at once',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.replaceRawPreferences(
      {AppConstants.keyPlaylists: _playlistsJson(['Main', 'New'])},
      remove: const [],
    );
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.stop();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    var reloads = 0;
    syncB.attachLive(
      canApplyIdle: () => true,
      reloadPlaylists: () async => reloads += 1,
    );
    await syncB.joinHousehold();
    expect(b.getPlaylists().map((p) => p.id), ['p1', 'p2']);
    expect(reloads, 1);
    syncB.stop();
  });

  test('Check now applies settings and sports picks live when idle', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final prefs = AppPreferences(b);
    await prefs.init();
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    var settingsReloads = 0;
    var sportsReloads = 0;
    var playlistReloads = 0;
    syncB.attachLive(
      preferences: prefs,
      canApplyIdle: () => true,
      reloadPlaylists: () async => playlistReloads += 1,
      reloadSettings: () async {
        await prefs.reloadFromStorage();
        settingsReloads += 1;
      },
      reloadSports: () async => sportsReloads += 1,
    );
    expect(prefs.palette.id, isNot('ember'));

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await a.setPaletteId('ember');
    await a.setSportsChannelPicks(
        '{"teams":{"nfl:SF":"channel-1"},"events":{},"rejected":{}}');
    await a.setSportsFollowedTeams(['nfl|SF']);
    await syncA.flush();
    syncA.stop();

    await syncB.checkNow();
    expect(syncB.lastFailure, isNull);
    expect(b.getPaletteId(), 'ember');
    expect(prefs.palette.id, 'ember',
        reason: 'the setting reaches the running app without a restart');
    expect(b.getSportsChannelPicks(), contains('channel-1'));
    expect(b.getSportsFollowedTeams(), ['nfl|SF']);
    expect(settingsReloads, 1);
    expect(sportsReloads, 1);
    expect(playlistReloads, 0);
    syncB.stop();
  });

  test('sports picks and teams apply while a stream runs; settings wait until idle',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    var playing = true;
    var settingsReloads = 0;
    var sportsReloads = 0;
    syncB.attachLive(
      canApplyIdle: () => !playing,
      reloadSettings: () async => settingsReloads += 1,
      reloadSports: () async => sportsReloads += 1,
    );

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await a.setShowClock(false);
    await a.setSportsChannelPicks(
        '{"teams":{"nfl:SF":"channel-1"},"events":{},"rejected":{}}');
    await a.setSportsFollowedTeams(['nfl|SF']);
    await syncA.flush();
    syncA.stop();

    await syncB.checkNow();
    expect(b.getShowClock(), isTrue,
        reason: 'a setting never changes under a playing stream');
    expect(b.getSportsChannelPicks(), contains('channel-1'),
        reason: 'sports picks do not disturb playback and apply at once');
    expect(b.getSportsFollowedTeams(), ['nfl|SF']);
    expect(settingsReloads, 0);
    expect(sportsReloads, 1);

    playing = false;
    await syncB.flush();
    expect(b.getShowClock(), isFalse);
    expect(settingsReloads, 1);
    expect(sportsReloads, 1,
        reason: 'the sports keys were already applied');
    syncB.stop();
  });

  test('a league removed on one TV leaves the other TV mid-session', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.setSportsLeagues(['nfl', 'nba']);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    var reloadsA = 0;
    syncA.attachLive(
        canApplyIdle: () => true, reloadSports: () async => reloadsA += 1);

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    expect(b.getSportsLeagues(), ['nfl', 'nba']);
    syncB.attachLive(canApplyIdle: () => true);

    // TV B removes NFL.
    await b.setSportsLeagues(['nba']);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await syncB.flush();
    syncB.stop();

    // TV A checks now while idle.
    await syncA.checkNow();
    expect(a.getSportsLeagues(), ['nba']);
    expect(a.getSportsAllLeagues(), isFalse);
    expect(reloadsA, 1);
    syncA.stop();
  });

  test('concurrent league edits on two TVs both survive', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.setSportsLeagues(['nfl', 'nba']);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    syncB.attachLive(canApplyIdle: () => true);

    await a.setSportsLeagues(['nfl', 'nba', 'nhl']);
    await b.setSportsLeagues(['nba']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await syncA.flush();
    await syncB.flush();
    await syncA.checkNow();
    await syncB.checkNow();
    expect(a.getSportsLeagues(), ['nba', 'nhl']);
    expect(b.getSportsLeagues(), ['nba', 'nhl']);
    syncA.stop();
    syncB.stop();
  });

  test('a TV whose cursor lacks a key still uploads its fresh team favorites',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);

    // TV B creates the team list on the household store after TV A's last pull.
    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    await b.setSportsFollowedTeams(['nfl|SF']);
    await syncB.flush();
    syncB.stop();

    // TV A adds two of its own teams before its next tick.
    await a.setSportsFollowedTeams(['nfl|KC', 'nfl|BUF']);
    await syncA.flush();
    expect(a.getSportsFollowedTeams(), ['nfl|KC', 'nfl|BUF'],
        reason: 'the fresher local edit must not be replaced by the old list');
    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keySportsFollowedTeams],
        ['nfl|KC', 'nfl|BUF'],
        reason: 'a fresh edit from the running TV reaches the store');
    syncA.stop();
  });

  test('an edit made during an in-flight sync round is uploaded next tick',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await a.setSportsFollowedTeams(['nfl|SF']);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);

    store.getDelay = const Duration(milliseconds: 200);
    final tick = syncA.tick();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await a.setSportsFollowedTeams(['nfl|SF', 'nfl|KC']);
    await tick;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    store.getDelay = Duration.zero;
    await syncA.tick();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(a.getSportsFollowedTeams(), ['nfl|SF', 'nfl|KC'],
        reason: 'the round must not write its older value over the edit');
    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keySportsFollowedTeams],
        ['nfl|SF', 'nfl|KC'],
        reason: 'the edit made during a round is pushed by the next one');
    syncA.stop();
  });

  test('an edit is pushed by the next tick within the shorter timings',
      () async {
    expect(CloudSyncService.tickEvery,
        lessThanOrEqualTo(const Duration(seconds: 20)));
    expect(CloudSyncService.pushDebounce,
        lessThanOrEqualTo(const Duration(seconds: 10)));

    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);

    // No flush and no Check now: one routine tick finds the edit and sends it.
    await a.setSportsFollowedTeams(['nfl|KC', 'nfl|BUF']);
    await syncA.tick();
    var storedTeams = const <Object?>[];
    for (var i = 0; i < 80; i += 1) {
      final stored = await _read(keys, store.base);
      final value = stored.snapshot.values[AppConstants.keySportsFollowedTeams];
      storedTeams = value is List ? value : const [];
      if (storedTeams.isNotEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(storedTeams, ['nfl|KC', 'nfl|BUF'],
        reason: 'a local edit reaches the store from a routine tick');
    syncA.stop();
  });

  test('a fresh team list survives a failed startup round', () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    await _push(
      keys,
      store.base,
      SyncSnapshot(
        values: {
          AppConstants.keySportsFollowedTeams: ['nfl|SF'],
        },
        stamps: {
          AppConstants.keySportsFollowedTeams:
              DateTime.now().millisecondsSinceEpoch - 60000,
        },
      ),
      base: const SyncSnapshot(values: <String, Object?>{}),
      version: 0,
    );

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(await _deadServer());
    final syncB = CloudSyncService(b);
    expect(await syncB.syncBeforeLoad(budget: const Duration(seconds: 1)),
        isNull,
        reason: 'the store is unreachable at startup');

    await b.setSyncServer(store.base);
    syncB.attachLive(canApplyIdle: () => true);
    // The viewer adds teams before any round has completed on this launch.
    await b.setSportsFollowedTeams(['nfl|KC', 'nfl|BUF']);
    await syncB.flush();

    expect(b.getSportsFollowedTeams(), ['nfl|KC', 'nfl|BUF'],
        reason: 'the fresh edit must not lose to the older household list');
    final stored = await _read(keys, store.base);
    expect(stored.snapshot.values[AppConstants.keySportsFollowedTeams],
        ['nfl|KC', 'nfl|BUF'],
        reason: 'the fresh edit reaches the store');
    syncB.stop();
  });

  test('Check now and resume apply sports picks and teams while a stream runs',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(store.base);
    final syncB = CloudSyncService(b);
    await syncB.syncBeforeLoad();
    const playing = true;
    var sportsReloads = 0;
    var settingsReloads = 0;
    syncB.attachLive(
      canApplyIdle: () => !playing,
      reloadSettings: () async => settingsReloads += 1,
      reloadSports: () async => sportsReloads += 1,
    );

    await a.setSportsFollowedTeams(['nfl|SF']);
    await a.setSportsChannelPicks(
        '{"teams":{"nfl:SF":"channel-1"},"events":{},"rejected":{}}');
    await a.setShowClock(false);
    await syncA.flush();

    await syncB.checkNow();
    expect(b.getSportsFollowedTeams(), ['nfl|SF'],
        reason: 'Check now applies teams while a stream runs');
    expect(b.getSportsChannelPicks(), contains('channel-1'));
    expect(b.getShowClock(), isTrue,
        reason: 'a setting still waits while a stream runs');
    expect(sportsReloads, 1);
    expect(settingsReloads, 0);

    // TV A changes teams while TV B sits in the background.
    await a.setSportsFollowedTeams(['nfl|SF', 'nfl|KC']);
    await syncA.flush();

    await syncB.onResume();
    expect(b.getSportsFollowedTeams(), ['nfl|SF', 'nfl|KC'],
        reason: 'resume pulls and applies teams without waiting for a tick');
    expect(b.getShowClock(), isTrue);
    expect(sportsReloads, 2);
    expect(settingsReloads, 0);
    syncA.stop();
    syncB.stop();
  });

  test('a failed startup pull retries quickly once the services are attached',
      () async {
    final store = await _Store.start();
    addTearDown(store.close);
    final a = await _storage();
    final keys = await _link(a, store.base);
    final syncA = CloudSyncService(a);
    await syncA.syncBeforeLoad();
    syncA.attachLive(canApplyIdle: () => true);
    await a.setSportsFollowedTeams(['nfl|SF']);
    await syncA.flush();

    final b = await _storage();
    await b.setSyncSecret(base64Encode(keys.secret));
    await b.setSyncServer(await _deadServer());
    final syncB = CloudSyncService(b);
    expect(await syncB.syncBeforeLoad(budget: const Duration(seconds: 1)),
        isNull);
    await b.setSyncServer(store.base);
    var sportsReloads = 0;
    syncB.attachLive(
      canApplyIdle: () => true,
      reloadSports: () async => sportsReloads += 1,
    );

    // Runs far sooner than one 20-second tick.
    syncB.start(retryDelay: const Duration(milliseconds: 30));
    var arrived = false;
    for (var i = 0; i < 80; i += 1) {
      if (b.getSportsFollowedTeams().contains('nfl|SF') &&
          syncB.lastFailure == null) {
        arrived = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(arrived, isTrue,
        reason: 'the quick startup retry pulls the household team list');
    expect(syncB.lastFailure, isNull);
    expect(sportsReloads, greaterThanOrEqualTo(1));
    syncA.stop();
    syncB.stop();
  });
}
