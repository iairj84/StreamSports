import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/sync_crypto.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/services/sync_payload.dart';
import 'package:nox_iptv/utils/constants.dart';

void main() {
  // No binding here on purpose: these tests are pure functions, and the live
  // tests beside them talk to a real socket.
  group('keys', () {
    test('one secret always derives the same id, token and key', () async {
      final first = await SyncKeys.generate();
      final again = await SyncKeys.fromSecret(first.secret);

      expect(again, isNotNull);
      expect(again!.id, first.id);
      expect(again.token, first.token);
      expect(await again.key.extractBytes(),
          await first.key.extractBytes());
    });

    test('the id and token fit what the store accepts', () async {
      final keys = await SyncKeys.generate();

      // The Worker rejects anything shorter: ID_RE is 16-64 characters.
      expect(keys.id.length, 16);
      expect(keys.id, matches(RegExp(r'^[A-Za-z0-9_-]{16,64}$')));
      // TOKEN_RE is 32-128, which is why the token is hex, not base64url.
      expect(keys.token.length, 32);
      expect(keys.token, matches(RegExp(r'^[A-Za-z0-9_-]{32,128}$')));
      expect((await keys.key.extractBytes()).length, 32);
    });

    test('two households never share an id', () async {
      final ids = <String>{};
      for (var i = 0; i < 20; i += 1) {
        ids.add((await SyncKeys.generate()).id);
      }
      expect(ids.length, 20);
    });

    test('a secret of the wrong length is refused', () async {
      expect(await SyncKeys.fromSecret(Uint8List(15)), isNull);
      expect(await SyncKeys.fromSecret(Uint8List(17)), isNull);
    });
  });

  group('recovery code', () {
    test('encodes 16 bytes as 26 Crockford characters and back', () async {
      final keys = await SyncKeys.generate();
      final code = keys.recoveryCode;

      expect(code.length, SyncRecoveryCode.length);
      expect(code, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{26}$')));
      expect(SyncRecoveryCode.decode(code), keys.secret);
    });

    test('survives how a viewer actually types it', () async {
      final keys = await SyncKeys.generate();
      final code = keys.recoveryCode;
      final messy =
          ' ${code.substring(0, 4)}-${code.substring(4, 10).toLowerCase()} '
          '${code.substring(10)} ';

      final back = await SyncKeys.fromRecoveryCode(messy);
      expect(back, isNotNull);
      expect(back!.secret, keys.secret);
      expect(back.id, keys.id, reason: 'the recovery code restores the sync id');
    });

    test('reads the letters Crockford merges rather than rejecting them', () async {
      final keys = await SyncKeys.generate();
      final lookalike =
          keys.recoveryCode.replaceAll('0', 'O').replaceAll('1', 'I');
      expect(SyncRecoveryCode.decode(lookalike), keys.secret);
    });

    test('refuses a short code, a foreign character and an empty string', () async {
      expect(SyncRecoveryCode.decode(''), isNull);
      expect(SyncRecoveryCode.decode('ABC'), isNull);
      expect(SyncRecoveryCode.decode('U' * SyncRecoveryCode.length), isNull);
    });
  });

  group('link code', () {
    test('is 16 digits, shown in groups of four, and addresses its own slot', () async {
      final link = await SyncLink.create();

      expect(link.code, matches(RegExp(r'^\d{16}$')));
      expect(link.display, matches(RegExp(r'^\d{4} \d{4} \d{4} \d{4}$')));
      expect(link.display.replaceAll(' ', ''), link.code);
      expect(link.slot, matches(RegExp(r'^[A-Za-z0-9_-]{16,64}$')));
    });

    test('carries the secret: the same digits open the same slot and nothing else', () async {
      final keys = await SyncKeys.generate();
      final link = await SyncLink.create();
      final sealed = await link.seal(keys.secret);

      final typed = await SyncLink.fromCode(link.display);
      expect(typed!.slot, link.slot);
      expect(await typed.open(sealed), keys.secret);

      final other = await SyncLink.fromCode('0000000000000000');
      expect(other!.slot, isNot(link.slot));
      expect(await other.open(sealed), isNull);
    });

    test('rejects anything that is not 16 digits', () async {
      expect(await SyncLink.fromCode(''), isNull);
      expect(await SyncLink.fromCode('1234'), isNull);
      expect(await SyncLink.fromCode('123456789012345a'), isNull);
      expect(await SyncLink.fromCode('12345678901234567'), isNull);
    });
  });

  group('envelope', () {
    test('round-trips a gzipped payload', () async {
      final keys = await SyncKeys.generate();
      final plain = utf8.encode(jsonEncode({
        'values': {AppConstants.keyFavorites: List.filled(5000, 'channel')},
      }));

      final sealed = await SyncEnvelope.seal(plain, key: keys.key);
      expect(sealed.length, lessThan(plain.length),
          reason: 'gzip before the cipher keeps the snapshot small');
      expect(await SyncEnvelope.open(sealed, key: keys.key), plain);
    });

    test('refuses a wrong key, a flipped byte and a truncated payload', () async {
      final keys = await SyncKeys.generate();
      final plain = utf8.encode('{"values":{"a":"b"}}');
      final sealed = await SyncEnvelope.seal(plain, key: keys.key);

      final stranger = await SyncKeys.generate();
      expect(await SyncEnvelope.open(sealed, key: stranger.key), isNull);

      final flipped = Uint8List.fromList(sealed);
      flipped[flipped.length ~/ 2] ^= 0x01;
      expect(await SyncEnvelope.open(flipped, key: keys.key), isNull);

      expect(
        await SyncEnvelope.open(
            Uint8List.fromList(sealed.sublist(0, sealed.length ~/ 2)),
            key: keys.key),
        isNull,
      );
      expect(await SyncEnvelope.open(Uint8List(0), key: keys.key), isNull);
    });

    test('refuses a payload that would inflate past the ceiling', () async {
      final keys = await SyncKeys.generate();
      // 20 MB of zeros compresses to a few kilobytes; opening it must stop at
      // the inflation ceiling instead of allocating 20 MB.
      final bomb = await SyncEnvelope.seal(Uint8List(20 * 1024 * 1024), key: keys.key);
      expect(await SyncEnvelope.open(bomb, key: keys.key), isNull);
    });
  });

  group('payload', () {
    test('drops device-only, local bookkeeping and rejected picks', () async {
      final picks = jsonEncode({
        'events': {
          'e1': {'c': 'chan-1', 't': 1},
        },
        'teams': {'nhl|mtl': 'tsn1'},
        'rejected': {
          'e1': {'chan-9': 1234},
        },
      });
      final snapshot = SyncSnapshot(
        values: {
          AppConstants.keyFavorites: ['tsn', 'cbcs'],
          AppConstants.keySportsChannelPicks: picks,
          AppConstants.keyLastChannelId: 'channel-1',
          'vesper_sync_base': 'https://example.test',
          'nox_last_position_1': '120',
        },
        stamps: {AppConstants.keyFavorites: 500},
      );

      final payload =
          SyncPayload.fromSnapshot(snapshot, syncId: 'abcdefghijklmnop');

      expect(payload.values[AppConstants.keyFavorites], ['tsn', 'cbcs']);
      expect(payload.values.containsKey(AppConstants.keyLastChannelId), isFalse,
          reason: 'resume/watch state is device-local');
      expect(payload.values.containsKey('vesper_sync_base'), isFalse,
          reason: 'the sync secret and settings never travel');
      expect(payload.values.containsKey('nox_last_position_1'), isFalse);
      expect(payload.stamps[AppConstants.keyFavorites], 500);

      final synced = jsonDecode(payload.values[AppConstants.keySportsChannelPicks] as String) as Map;
      expect(synced.containsKey('rejected'), isFalse,
          reason: 'rejected is what this viewer declined, not the household');
      expect(synced['teams']['nhl|mtl'], 'tsn1');
      expect(payload.contentString(), contains('teams'));
    });

    test('encodes and decodes back to the same values', () async {
      final keys = await SyncKeys.generate();
      final payload = SyncPayload.fromSnapshot(
        const SyncSnapshot(values: {
          AppConstants.keyLanguage: 'fr',
          AppConstants.keySportsShowOdds: true,
        }, stamps: {
          AppConstants.keyLanguage: 7,
        }),
        syncId: keys.id,
        appVersion: 'test',
      );

      final decoded = SyncPayload.decode(payload.encode());
      expect(decoded, isNotNull);
      expect(decoded!.syncId, keys.id);
      expect(decoded.values, payload.values);
      expect(decoded.stamps, payload.stamps);
    });

    test('refuses another format version or a payload without an id', () {
      expect(SyncPayload.fromJson({'v': 2, 'id': 'x', 'values': {}}), isNull);
      expect(SyncPayload.fromJson({'v': 1, 'values': {}}), isNull);
      expect(SyncPayload.fromJson({'v': 1, 'id': 'x'}), isNull);
      expect(
        SyncPayload.fromJson({
          'v': 1,
          'id': 'x',
          'values': {AppConstants.keyLanguage: <String, Object?>{}},
        }),
        isNull,
        reason: 'a value shape a preference can never hold means it is not ours',
      );
    });
  });
}
