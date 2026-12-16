// Talks to a real store, not a mock. Start one first:
//
//   cd worker && npm run migrate && npm run dev
//   SYNC_BASE=http://127.0.0.1:8799 flutter test test/sync_client_test.dart
//
// Without SYNC_BASE the live group is skipped, so the default suite stays
// hermetic and CI needs no server.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nox_iptv/services/sync_client.dart';
import 'package:nox_iptv/services/sync_crypto.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/utils/constants.dart';

const _empty = SyncSnapshot(values: <String, Object?>{});

String _device() {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final random = Random.secure();
  return List.generate(16, (_) => alphabet[random.nextInt(alphabet.length)])
      .join();
}

SyncSnapshot _favourites(List<String> values) =>
    SyncSnapshot(values: {AppConstants.keyFavorites: values});

/// A client whose first snapshot write runs another TV's full sync first, so
/// the conditional write it is about to make is already stale. That is the 412
/// path, produced on purpose instead of hoped for in a race.
class _Interleaved extends http.BaseClient {
  _Interleaved(this._inner, this._onFirstWrite);

  final http.Client _inner;
  final Future<void> Function() _onFirstWrite;
  bool _fired = false;
  int writes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'PUT' && request.url.path.contains('/api/sync/')) {
      writes += 1;
      if (!_fired) {
        _fired = true;
        await _onFirstWrite();
      }
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  test('a sealed name opens only on the slot it names', () async {
    expect(slotPrefixOf('abcdef0123456789'), matches(RegExp(r'^[0-9a-f]{12}$')));
    final keys = await SyncKeys.generate();
    final sealed = await SyncSlotName.seal(
      slot: 'aaaaaaaaaaaa',
      name: 'Office TV',
      key: keys.key,
    );

    expect(
      await SyncSlotName.open(
          slot: 'aaaaaaaaaaaa', sealed: sealed, key: keys.key),
      'Office TV',
    );
    expect(
      await SyncSlotName.open(
          slot: 'bbbbbbbbbbbb', sealed: sealed, key: keys.key),
      isNull,
      reason: 'a blob moved onto another slot must not open there',
    );
    final other = await SyncKeys.generate();
    expect(
      await SyncSlotName.open(
          slot: 'aaaaaaaaaaaa', sealed: sealed, key: other.key),
      isNull,
      reason: 'another household cannot read the name',
    );
    expect(
      await SyncSlotName.open(
          slot: 'aaaaaaaaaaaa', sealed: 'not-a-blob', key: keys.key),
      isNull,
    );
  });

  test('sync writes carry the current protocol header', () async {
    final keys = await SyncKeys.generate();
    http.Request? write;
    final client = SyncClient(
      base: 'http://example.test',
      httpClient: MockClient((request) async {
        if (request.method == 'GET') return http.Response('', 404);
        write = request;
        return http.Response('', 204, headers: {'etag': '"1"'});
      }),
    );
    await client.sync(
      keys: keys,
      deviceId: _device(),
      local: _favourites(['tsn']),
      base: _empty,
    );
    client.close();
    expect(write?.headers['x-sync-protocol'], '${SyncClient.protocol}');
  });

  test('a 426 asks for an app update', () async {
    final keys = await SyncKeys.generate();
    final client = SyncClient(
      base: 'http://example.test',
      httpClient: MockClient((request) async {
        if (request.method == 'GET') return http.Response('', 404);
        return http.Response('', 426, headers: {'x-sync-error': 'upgrade'});
      }),
    );
    await expectLater(
      client.sync(
        keys: keys,
        deviceId: _device(),
        local: _favourites(['tsn']),
        base: _empty,
      ),
      throwsA(isA<SyncException>()
          .having((e) => e.failure, 'failure', SyncFailure.upgrade)),
    );
    client.close();
  });

  final base = Platform.environment['SYNC_BASE'];
  final store = base ?? '';

  group('against a local worker', () {
    late SyncClient client;

    setUp(() => client = SyncClient(base: store));
    tearDown(() => client.close());

    test('a name travels with a normal sync round', () async {
      final keys = await SyncKeys.generate();
      final one = _device();
      final two = _device();
      await client.sync(
        keys: keys,
        deviceId: one,
        local: _favourites(['tsn']),
        base: _empty,
        deviceName: 'Office TV',
      );

      // The first device did nothing but sync: no list, no Sync screen.
      final seen = await client.devices(keys: keys, deviceId: two);
      final named = seen.where((slot) => slot.name == 'Office TV');
      expect(named, hasLength(1),
          reason: 'the round published the name on its own slot');
      expect(named.single.you, isFalse);

      await client.sync(
        keys: keys,
        deviceId: two,
        local: _empty,
        base: _empty,
        deviceName: 'Kitchen tablet',
      );
      final both = await client.devices(keys: keys, deviceId: one);
      expect(both.map((slot) => slot.name).toSet(),
          {'Office TV', 'Kitchen tablet'});
    });

    test('a name typed on one device is locked against its owner', () async {
      final keys = await SyncKeys.generate();
      final one = _device();
      final two = _device();
      await client.sync(
        keys: keys,
        deviceId: one,
        local: _favourites(['tsn']),
        base: _empty,
        deviceName: 'Spare TV',
      );
      await client.sync(
        keys: keys,
        deviceId: two,
        local: _empty,
        base: _empty,
        deviceName: 'Kitchen tablet',
      );

      final seen = await client.devices(keys: keys, deviceId: two);
      final oneRow = seen.firstWhere((slot) => !slot.you);
      expect(oneRow.name, 'Spare TV');

      // The other device renames it.
      await client.nameDevice(
        keys: keys,
        deviceId: two,
        slot: oneRow.slot,
        name: 'Office TV',
      );

      // Its own device reports its own name on the next round; the typed one wins.
      await client.sync(
        keys: keys,
        deviceId: one,
        local: _favourites(['tsn', 'cbcs']),
        base: _favourites(['tsn']),
        deviceName: 'Spare TV',
      );
      final locked = await client.devices(keys: keys, deviceId: two);
      expect(locked.firstWhere((slot) => !slot.you).name, 'Office TV',
          reason: 'the typed name is locked, not overwritten by its device');

      // Naming it again replaces it, from any device.
      await client.nameDevice(
        keys: keys,
        deviceId: two,
        slot: oneRow.slot,
        name: 'Spare TV',
      );
      final renamed = await client.devices(keys: keys, deviceId: two);
      expect(renamed.firstWhere((slot) => !slot.you).name, 'Spare TV');
    });

    test('the pencil renames this device and the others read the new name', () async {
      final keys = await SyncKeys.generate();
      final one = _device();
      final two = _device();
      await client.sync(
        keys: keys,
        deviceId: one,
        local: _favourites(['tsn']),
        base: _empty,
      );
      await client.sync(
        keys: keys,
        deviceId: two,
        local: _empty,
        base: _empty,
        deviceName: 'Kitchen tablet',
      );

      final before = await client.devices(keys: keys, deviceId: two);
      final own = before.firstWhere((slot) => slot.you);
      expect(own.name, 'Kitchen tablet');

      await client.nameDevice(
        keys: keys,
        deviceId: two,
        slot: own.slot,
        name: 'Office TV',
      );

      final after = await client.devices(keys: keys, deviceId: one);
      expect(after.where((slot) => slot.name == 'Office TV'), hasLength(1));
      expect(after.where((slot) => slot.name == 'Kitchen tablet'), isEmpty,
          reason: 'a rename replaces the name, it does not add a row');
    });

    test('the first push creates the sync and a second TV reads it back', () async {
      final keys = await SyncKeys.generate();
      final first = await client.sync(
        keys: keys,
        deviceId: _device(),
        local: _favourites(['tsn', 'cbcs']),
        base: _empty,
      );

      expect(first.uploaded, isTrue);
      expect(first.version, 1);
      expect(first.changed, isFalse,
          reason: 'this TV already holds what it uploaded');

      final second = await client.sync(
        keys: keys,
        deviceId: _device(),
        local: _empty, // a TV that has never seen this sync
        base: _empty,
      );

      expect(second.changed, isTrue);
      expect(second.uploaded, isFalse,
          reason: 'a joining TV with nothing of its own only reads');
      expect(second.merged.values[AppConstants.keyFavorites], ['tsn', 'cbcs']);
    });

    test('a snapshot both sides already agree on costs no write and no body', () async {
      final keys = await SyncKeys.generate();
      final device = _device();
      final local = _favourites(['tsn']);
      final run = await client.sync(
          keys: keys, deviceId: device, local: local, base: _empty);

      final again = await client.sync(
        keys: keys,
        deviceId: device,
        local: local,
        base: local,
        version: run.version,
      );

      expect(again.uploaded, isFalse);
      expect(again.changed, isFalse);
      expect(again.version, run.version);
    });

    test('a stale write re-reads, re-merges and keeps both sides', () async {
      final keys = await SyncKeys.generate();
      final deviceA = _device();
      final initial = await client.sync(
        keys: keys,
        deviceId: deviceA,
        local: _favourites(['a']),
        base: _empty,
      );
      expect(initial.version, 1);

      // A adds 'b' from version 1; B adds 'c' from the same version and wins
      // the race. Without the retry, A's write would be refused and its
      // favourite lost.
      var raced = false;
      final racing = _Interleaved(http.Client(), () async {
        raced = true;
        final other = SyncClient(base: store);
        try {
          final run = await other.sync(
            keys: keys,
            deviceId: _device(),
            local: _favourites(['a', 'c']),
            base: _favourites(['a']),
            version: 1,
          );
          expect(run.version, 2);
        } finally {
          other.close();
        }
      });

      final clientA = SyncClient(base: store, httpClient: racing);
      try {
        final run = await clientA.sync(
          keys: keys,
          deviceId: deviceA,
          local: _favourites(['a', 'b']),
          base: _favourites(['a']),
          version: 1,
        );
        expect(raced, isTrue);
        expect(racing.writes, 2, reason: 'one 412, then the retry');
        expect(run.uploaded, isTrue);
        expect(run.version, 3);
      } finally {
        clientA.close();
      }

      final stored = await client.fetch(keys: keys, deviceId: _device());
      final favourites =
          (stored.payload!.values[AppConstants.keyFavorites]! as List).cast<String>();
      expect(favourites, containsAll(['a', 'b', 'c']),
          reason: 'the TV that lost the race keeps its own edit as well');
    });

    test('a sync that was never written is missing, not an error', () async {
      final keys = await SyncKeys.generate();
      final remote = await client.fetch(keys: keys, deviceId: _device());
      expect(remote.exists, isFalse);
      expect(remote.version, 0);
    });

    test('a link code hands the secret over once', () async {
      final keys = await SyncKeys.generate();
      final link = await SyncLink.create();

      await client.putLink(link, await link.seal(keys.secret));

      final sealed = await client.fetchLink(link);
      expect(sealed, isNotNull);
      expect(await link.open(sealed!), keys.secret);
      expect(await client.fetchLink(link), isNull,
          reason: 'single use: a second TV typing the same code gets nothing');

      final restored = await SyncKeys.fromSecret(keys.secret);
      expect(restored!.id, keys.id, reason: 'the joining TV reaches the same sync');
    });

    test('a pickup stages digits once for the other end to collect', () async {
      final pickupId = newPickupId();
      const code = '1234567890123456';

      await client.putPickup(pickupId: pickupId, code: code);
      expect(await client.fetchPickup(pickupId: pickupId), code);
      expect(await client.fetchPickup(pickupId: pickupId), isNull,
          reason: 'single use: the TV collects the digits once');
    });

    test('an unknown pickup id is null, not an error', () async {
      expect(await client.fetchPickup(pickupId: newPickupId()), isNull);
    });

    test('a non-digit pickup is a named failure, not a hang', () async {
      await expectLater(
        client.putPickup(pickupId: newPickupId(), code: 'not-digits'),
        throwsA(isA<SyncException>().having(
            (e) => e.failure, 'failure', SyncFailure.server)),
      );
    });

    test('the tenth TV is admitted and the eleventh is told the sync is full', () async {
      final keys = await SyncKeys.generate();
      final first = _device();
      await client.sync(
          keys: keys, deviceId: first, local: _favourites(['x']), base: _empty);

      for (var i = 0; i < 9; i += 1) {
        final remote = await client.fetch(keys: keys, deviceId: _device());
        expect(remote.exists, isTrue);
      }

      await expectLater(
        client.fetch(keys: keys, deviceId: _device()),
        throwsA(isA<SyncException>().having(
            (e) => e.failure, 'failure', SyncFailure.deviceLimit)),
      );

      final slots = await client.devices(keys: keys, deviceId: first);
      expect(slots.length, 10);
      expect(slots.where((slot) => slot.you).length, 1);
    });

    test('a reset from another TV stops this one with words', () async {
      final keys = await SyncKeys.generate();
      final device = _device();
      final run = await client.sync(
          keys: keys, deviceId: device, local: _favourites(['x']), base: _empty);

      await client.reset(keys: keys, deviceId: device, version: run.version);

      await expectLater(
        client.fetch(keys: keys, deviceId: device),
        throwsA(isA<SyncException>().having(
            (e) => e.failure, 'failure', SyncFailure.revoked)),
      );
    });

    test('a snapshot over 4 MB is refused here, before it is sent', () async {
      final keys = await SyncKeys.generate();
      // Incompressible text: gzip has nothing to fold, so the sealed envelope
      // stays over the store's 4 MB as well.
      final random = Random(7);
      const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
      final blob = String.fromCharCodes(List.generate(
          12 * 1024 * 1024,
          (_) => alphabet.codeUnitAt(random.nextInt(alphabet.length))));

      await expectLater(
        client.sync(
          keys: keys,
          deviceId: _device(),
          local: SyncSnapshot(values: {AppConstants.keyFavorites: [blob]}),
          base: _empty,
        ),
        throwsA(isA<SyncException>()
            .having((e) => e.failure, 'failure', SyncFailure.tooLarge)),
      );
    });

    test('an unreachable store is a named failure, not a hang', () async {
      final offline = SyncClient(
          base: 'http://127.0.0.1:9', timeout: const Duration(seconds: 2));
      final keys = await SyncKeys.generate();
      await expectLater(
        offline.fetch(keys: keys, deviceId: _device()),
        throwsA(isA<SyncException>()
            .having((e) => e.failure, 'failure', SyncFailure.unreachable)),
      );
      offline.close();
    });
  }, skip: base == null
      ? 'set SYNC_BASE (cd worker && npm run dev) to run the store tests'
      : null);

  group('pickup ids', () {
    test('are 26 lowercase base32 characters', () {
      expect(newPickupId(), matches(RegExp(r'^[a-z2-7]{26}$')));
    });

    test('two calls differ', () {
      expect(newPickupId(), isNot(newPickupId()));
    });
  });
}
