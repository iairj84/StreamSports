// The wiring, against a real store: run `cd worker && npm run dev` first,
// then SYNC_BASE=http://127.0.0.1:8799 flutter test test/cloud_sync_service_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/services/cloud_sync_service.dart';
import 'package:nox_iptv/services/settings_bundle.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/sync_client.dart';
import 'package:nox_iptv/services/sync_crypto.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/utils/constants.dart';

Future<StorageService> _storage() async {
  SharedPreferences.setMockInitialValues({});
  final storage = StorageService();
  await storage.init();
  return storage;
}

Future<SyncKeys> _link(StorageService storage, String server) async {
  final keys = await SyncKeys.generate();
  await storage.setSyncSecret(base64Encode(keys.secret));
  await storage.setSyncServer(server);
  return keys;
}

SyncSnapshot _favs(List<String> values) =>
    SyncSnapshot(values: {AppConstants.keyFavorites: values});

/// Push [local] from an [empty] base through the real client, like a TV that
/// just paired and sends what it has.
Future<void> _pushed(SyncKeys keys, String server, SyncSnapshot local,
    {SyncSnapshot base = const SyncSnapshot(values: <String, Object?>{}),
    int? version,
    String device = 'test-seed-device'}) async {
  final client = SyncClient(base: server);
  try {
    await client.sync(
      keys: keys,
      deviceId: device,
      local: local,
      base: base,
      version: version,
    );
  } finally {
    client.close();
  }
}

Future<SyncRemote> _read(SyncKeys keys, String server,
    {String device = 'test-read-device'}) async {
  final client = SyncClient(base: server);
  try {
    return await client.fetch(keys: keys, deviceId: device);
  } finally {
    client.close();
  }
}

void main() {
  final server = Platform.environment['SYNC_BASE'];
  final store = server ?? '';

  group('cloud sync wiring', () {
    test('the sync keys never travel in a device transfer', () {
      expect(transferSectionOf(AppConstants.keySyncSecret), isNull);
      expect(transferSectionOf(AppConstants.keySyncDevice), isNull);
      expect(transferSectionOf(AppConstants.keySyncCursor), isNull);
    });

    test('an unlinked TV starts up with its own preferences untouched',
        () async {
      final storage = await _storage();
      await storage.setFavorites({'only-here'});
      final sync = CloudSyncService(storage);

      expect(sync.isLinked, isFalse);
      expect(await sync.syncBeforeLoad(), isNull);
      expect(storage.getFavorites(), {'only-here'});
      sync.stop();
    });

    test('startup pulls another TV in and adopts its scalars, not defaults',
        () async {
      final storage = await _storage();
      final keys = await _link(storage, store);
      await _pushed(
          keys,
          store,
          const SyncSnapshot(values: {
            AppConstants.keyFavorites: ['tsn', 'cbcs'],
            AppConstants.keyPaletteId: 'oled',
          }, stamps: {
            AppConstants.keyFavorites: 100,
            AppConstants.keyPaletteId: 100,
          }));

      final sync = CloudSyncService(storage);
      final run = await sync.syncBeforeLoad();
      sync.stop();

      expect(run, isNotNull);
      // Version 2: the joining TV contributes what only it has (its other
      // defaults), but its factory palette is stamped "age unknown" and loses
      // to the household's choice instead of resetting every other TV.
      expect(run!.version, 2);
      expect(storage.getFavorites(), {'tsn', 'cbcs'});
      expect(storage.getPaletteId(), 'oled');
      final stored = await _read(keys, store);
      expect(stored.payload!.values[AppConstants.keyPaletteId], 'oled');
    });

    test('mid-session pulls apply lists at once and hold settings for launch',
        () async {
      final storage = await _storage();
      final keys = await _link(storage, store);
      final first = CloudSyncService(storage);
      await first.syncBeforeLoad();
      first.stop();

      // The other TV changes a list and a setting after we looked away.
      final head = await _read(keys, store);
      await _pushed(
        keys,
        store,
        SyncSnapshot(values: {
          ...head.snapshot.values,
          AppConstants.keyFavorites: ['tsn', 'cbcs'],
          AppConstants.keyLanguage: 'fr',
        }, stamps: {
          ...head.snapshot.stamps,
          AppConstants.keyFavorites: DateTime.now().millisecondsSinceEpoch,
          AppConstants.keyLanguage: DateTime.now().millisecondsSinceEpoch,
        }),
        base: head.snapshot,
        version: head.version,
        device: 'test-remote-device',
      );

      final second = CloudSyncService(storage);
      await second.flush();
      second.stop();

      expect(storage.getFavorites(), {'tsn', 'cbcs'},
          reason: 'live keys land while the app runs');
      expect(storage.rawPreferences()[AppConstants.keyLanguage], isNot('fr'),
          reason: 'a setting waits for the next launch');

      // The next launch writes what the session held.
      final next = CloudSyncService(storage);
      await next.syncBeforeLoad();
      next.stop();
      expect(storage.rawPreferences()[AppConstants.keyLanguage], 'fr');
    });

    test('a session that changed nothing sends nothing back', () async {
      final storage = await _storage();
      final keys = await _link(storage, store);
      await _pushed(keys, store, _favs(['tsn']));
      final sync = CloudSyncService(storage);
      await sync.syncBeforeLoad();

      final version = (await _read(keys, store)).version;
      await sync.flush();
      sync.stop();

      expect((await _read(keys, store)).version, version,
          reason: 'an idle session must not rewrite the snapshot it adopted');
    });

    test('two sessions editing at once converge on the union', () async {
      final storageA = await _storage();
      final keys = await _link(storageA, store);
      final syncA = CloudSyncService(storageA);
      await syncA.syncBeforeLoad();

      // A second TV joins from the same secret: same household, own device.
      final storageB = await _storage();
      await storageB.setSyncSecret(base64Encode(keys.secret));
      await storageB.setSyncServer(store);
      final syncB = CloudSyncService(storageB);
      await syncB.syncBeforeLoad();

      await storageA.setFavorites({'tsn', 'cbcs', 'a-side'});
      await storageB.setFavorites({'tsn', 'cbcs', 'b-side'});
      await Future.wait([syncA.flush(), syncB.flush()]);
      syncA.stop();
      syncB.stop();

      final remote = await _read(keys, store);
      final favourites =
          (remote.payload!.values[AppConstants.keyFavorites]! as List)
              .cast<String>();
      expect(favourites, containsAll(['tsn', 'cbcs', 'a-side', 'b-side']));
    });

    test('a store that accepts and never answers never blocks the splash',
        () async {
      final storage = await _storage();
      await _link(storage, store);
      final blackhole =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blackhole.close);
      await storage.setSyncServer('http://127.0.0.1:${blackhole.port}');
      await storage.setFavorites({'only-here'});

      final sync = CloudSyncService(storage);
      final stopwatch = Stopwatch()..start();
      expect(await sync.syncBeforeLoad(budget: const Duration(seconds: 1)),
          isNull);
      stopwatch.stop();
      sync.stop();

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(storage.getFavorites(), {'only-here'},
          reason: 'local data wins a slow store');
    });
  }, skip: server == null
      ? 'set SYNC_BASE (cd worker && npm run dev) to run the wiring tests'
      : null);
}
