import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// Everything secret about a household's sync is derived from one 16-byte
/// secret: the store's id, the write token and the AES-256-GCM key. The store
/// sees only the id and a hash of the token, so it can neither read a list nor
/// forge a write.
///
/// The derivation is fixed text — `streamsports-vault-v1` — so a second
/// implementation (a self-hosted relay, a future app) reproduces the same three
/// values from the same secret.
const String kSyncLabel = 'streamsports-vault-v1';

/// Bytes a 16-byte secret produces in one HKDF expand: 10 for the id, 16 for the
/// token, 32 for the key.
const int _keyMaterialBytes = 10 + 16 + 32;

/// 16 bytes of secret, from the OS cryptographic source.
Uint8List newSyncSecret() {
  final random = Random.secure();
  return Uint8List.fromList(
      List<int>.generate(SyncKeys.secretBytes, (_) => random.nextInt(256)));
}

/// The three values a paired TV needs. Holds the secret so it can be shown as a
/// recovery code or handed to a new TV through a link code.
class SyncKeys {
  const SyncKeys({
    required this.secret,
    required this.id,
    required this.token,
    required this.key,
  });

  static const int secretBytes = 16;

  final Uint8List secret;

  /// The store's id for this household: 16 lowercase base32 characters.
  final String id;

  /// The write token: 32 lowercase hex characters.
  ///
  /// Hex rather than base64url because the store requires 32–128 characters,
  /// and a raw 16-byte value in base64url is 22.
  final String token;

  final SecretKey key;

  /// The secret as 26 Crockford base32 characters — the "recovery code".
  String get recoveryCode => SyncRecoveryCode.encode(secret);

  /// Null when [secret] is not exactly 16 bytes.
  static Future<SyncKeys?> fromSecret(List<int> secret) async {
    if (secret.length != secretBytes) return null;
    final bytes = Uint8List.fromList(secret);
    final material = await _hkdf(bytes, _keyMaterialBytes, 'keys');
    return SyncKeys(
      secret: bytes,
      id: syncIdOf(material.sublist(0, 10)),
      token: _hex(material.sublist(10, 26)),
      key: SecretKey(material.sublist(26, _keyMaterialBytes)),
    );
  }

  /// First device on a sync: invent the secret and derive everything from it.
  static Future<SyncKeys> generate() async =>
      (await fromSecret(newSyncSecret()))!;

  /// A new device pairing from a recovery code. Null when the code is not one.
  static Future<SyncKeys?> fromRecoveryCode(String typed) async {
    final secret = SyncRecoveryCode.decode(typed);
    return secret == null ? null : fromSecret(secret);
  }
}

/// HKDF-SHA256 with the label space as salt and a purpose in `info`, so the id,
/// token, key and link values never share bytes.
Future<Uint8List> _hkdf(Uint8List secret, int length, String purpose) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: length);
  final derived = await hkdf.deriveKey(
    secretKey: SecretKey(secret),
    nonce: utf8.encode(kSyncLabel),
    info: utf8.encode('$kSyncLabel $purpose'),
  );
  return Uint8List.fromList(await derived.extractBytes());
}

/// RFC 4648 base32, lowercase. 10 bytes is exactly 16 characters, which is the
/// shortest id the store accepts and reads as a word rather than a hash.
String syncIdOf(List<int> bytes) {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final byte in bytes) {
    buffer = (buffer << 8) | (byte & 0xff);
    bits += 8;
    while (bits >= 5) {
      out.write(alphabet[(buffer >> (bits - 5)) & 0x1f]);
      bits -= 5;
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) out.write(alphabet[(buffer << (5 - bits)) & 0x1f]);
  return out.toString();
}

String _hex(List<int> bytes) => [
      for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
    ].join();

/// The recovery code: the secret in Crockford base32, 26 characters for 16
/// bytes. Crockford's alphabet drops I, L, O and U so a code read off a TV and
/// typed on a phone cannot pick the wrong character.
class SyncRecoveryCode {
  static const String alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const int length = 26;

  static String encode(List<int> secret) {
    if (secret.length != SyncKeys.secretBytes) {
      throw ArgumentError.value(secret.length, 'secret', 'must be 16 bytes');
    }
    // 128 bits into 26 five-bit groups: two leading zero bits.
    final bits = StringBuffer()..write('00');
    for (final byte in secret) {
      bits.write(byte.toRadixString(2).padLeft(8, '0'));
    }
    final text = bits.toString();
    final out = StringBuffer();
    for (var i = 0; i < text.length; i += 5) {
      out.write(alphabet[int.parse(text.substring(i, i + 5), radix: 2)]);
    }
    return out.toString();
  }

  /// Null on a wrong length or a character that is not in the alphabet. Case,
  /// spaces and dashes are forgiven, as are the letters Crockford merges.
  static Uint8List? decode(String typed) {
    var text = typed.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
    text = text
        .replaceAll('I', '1')
        .replaceAll('L', '1')
        .replaceAll('O', '0');
    if (text.length != length) return null;
    final bits = StringBuffer();
    for (final char in text.split('')) {
      final value = alphabet.indexOf(char);
      if (value < 0) return null;
      bits.write(value.toRadixString(2).padLeft(5, '0'));
    }
    // Drop the two padding bits; the last 128 are the secret.
    final all = bits.toString();
    final body = all.substring(all.length - SyncKeys.secretBytes * 8);
    return Uint8List.fromList([
      for (var i = 0; i < body.length; i += 8)
        int.parse(body.substring(i, i + 8), radix: 2),
    ]);
  }
}

/// A one-time pairing code and the slot it opens.
///
/// A TV that is typing has nothing but the 16 digits, so the code *is* the
/// address: the store's link slot and the sealing key are both derived from it.
/// The slot holds the household's 16-byte secret, sealed; the first fetch
/// consumes it.
class SyncLink {
  SyncLink._(this.slot, this.code, this.key);

  static const int digits = 16;
  static const int linkBytes = 10 + 32;

  /// The store's slot for this code: 16 base32 characters from the code.
  final String slot;

  /// The 16 digits, without spaces and dashes.
  final String code;

  final SecretKey key;

  /// Grouped for reading off a screen: `1234 5678 9012 3456`.
  String get display => [
        for (var i = 0; i < code.length; i += 4) code.substring(i, i + 4),
      ].join(' ');

  /// A fresh code, to be shown on the already-paired TV for ten minutes.
  static Future<SyncLink> create() async {
    final random = Random.secure();
    final value = List<int>.generate(digits, (_) => random.nextInt(10)).join();
    return _forCode(value);
  }

  /// Null when the viewer typed something that is not a 16-digit code.
  ///
  /// Forgiving about pastes: a full `.../pair/copy#1234...` URL, grouped
  /// `1234 5678 9012 3456`, or OCR text around the digits all resolve to the
  /// first 16-digit run bounded by non-digits. A 17-digit run is still
  /// refused so a mistyped code cannot join the wrong household.
  static Future<SyncLink?> fromCode(String typed) async {
    final cleaned = typed.replaceAll(RegExp(r'[\s-]'), '');
    final match = RegExp(r'(?<!\d)\d{16}(?!\d)').firstMatch(cleaned);
    if (match == null) return null;
    return _forCode(match.group(0)!);
  }

  static Future<SyncLink> _forCode(String value) async {
    // The 16 digits go through HKDF as text, so the slot and the sealing key
    // move together: a code that addresses the wrong slot cannot open it, and
    // a slot's contents cannot be read with a different code.
    final material = await _hkdf(
      Uint8List.fromList(utf8.encode(value)),
      linkBytes,
      'link',
    );
    return SyncLink._(
      syncIdOf(material.sublist(0, 10)),
      value,
      SecretKey(material.sublist(10, linkBytes)),
    );
  }

  /// The household secret, sealed for the store's link slot.
  Future<Uint8List> seal(List<int> secret) =>
      SyncEnvelope.seal(Uint8List.fromList(secret), key: key);

  /// Null on a wrong code, an edited payload or anything that is not a secret.
  Future<Uint8List?> open(Uint8List sealed) async {
    final secret = await SyncEnvelope.open(sealed, key: key);
    if (secret == null || secret.length != SyncKeys.secretBytes) return null;
    return secret;
  }
}

/// A pickup session id: 16 CSPRNG bytes as 26 lowercase base32 characters.
///
/// Opaque on both ends — no HKDF, no derivation from anything household. The
/// store accepts 16–64 `[A-Za-z0-9_-]`, so these 26 characters fit; the link
/// code's crypto is untouched.
String newPickupId() {
  final random = Random.secure();
  final bytes = Uint8List.fromList(
      List<int>.generate(16, (_) => random.nextInt(256)));
  return syncIdOf(bytes);
}

/// The store's prefix for a device id: the first 12 hex characters of its
/// SHA-256, which is what `GET .../devices` shows as `slot`. Computed here so a
/// device can seal its own name before it has read the list once.
String slotPrefixOf(String deviceId) =>
    crypto.sha256.convert(utf8.encode(deviceId)).toString().substring(0, 12);

/// One device's name, sealed for the store.
///
/// The store keeps these bytes next to the device's slot and holds no key, so a
/// name like "Office TV" is as unreadable there as the snapshot. The slot prefix
/// is inside the sealed text, so a blob moved onto another slot opens into a
/// name that slot refuses.
class SyncSlotName {
  static const int nonceBytes = SyncEnvelope.nonceBytes;
  static const int tagBytes = SyncEnvelope.tagBytes;

  /// What a name may be. `DeviceTypeService.transferName` already caps at 40.
  static const int maxChars = 40;

  /// The store's ceiling for one sealed name: a nonce, a tag and a short text.
  static const int maxSealedChars = 400;

  /// Sealed: `nonce (12) || ciphertext || tag (16)`, base64url without padding.
  /// No gzip — a name is a few bytes.
  static Future<String> seal({
    required String slot,
    required String name,
    required SecretKey key,
  }) async {
    final plain = utf8.encode(jsonEncode({'slot': slot, 'name': name.trim()}));
    final random = Random.secure();
    final nonce = List<int>.generate(nonceBytes, (_) => random.nextInt(256));
    final box = await AesGcm.with256bits()
        .encrypt(plain, secretKey: key, nonce: nonce);
    final sealed = Uint8List.fromList(
        [...box.nonce, ...box.cipherText, ...box.mac.bytes]);
    return base64Url.encode(sealed).replaceAll('=', '');
  }

  /// Null when the text does not open: damaged, sealed with another key, or
  /// naming another slot. A name that does not open reads as absent.
  static Future<String?> open({
    required String slot,
    required String sealed,
    required SecretKey key,
  }) async {
    final text = sealed.trim();
    if (text.isEmpty || text.length > maxSealedChars) return null;
    try {
      final bytes = base64Url.decode(base64Url.normalize(text));
      if (bytes.length <= nonceBytes + tagBytes) return null;
      final macStart = bytes.length - tagBytes;
      final box = SecretBox(
        bytes.sublist(nonceBytes, macStart),
        nonce: bytes.sublist(0, nonceBytes),
        mac: Mac(bytes.sublist(macStart)),
      );
      final plain = await AesGcm.with256bits().decrypt(box, secretKey: key);
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) return null;
      if (decoded['slot'] != slot) return null;
      final name = decoded['name'];
      if (name is! String) return null;
      final trimmed = name.trim();
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }
}

/// The wire envelope: gzip, then AES-256-GCM, laid out as
/// `nonce (12) || ciphertext || tag (16)`.
///
/// Raw bytes rather than the design's base64: the store transports bytes
/// unchanged, and its 4 MB cap then buys the whole 4 MB instead of three
/// quarters of it.
class SyncEnvelope {
  static const int nonceBytes = 12;
  static const int tagBytes = 16;

  /// What the store accepts in one PUT.
  static const int maxSealedBytes = 4 * 1024 * 1024;

  /// What this side will inflate before calling it a decompression bomb. A real
  /// snapshot is well under this; a payload that claims to be is refused rather
  /// than allocated.
  static const int maxPlainBytes = 12 * 1024 * 1024;

  static Future<Uint8List> seal(
    List<int> plain, {
    required SecretKey key,
  }) async {
    final random = Random.secure();
    final nonce =
        List<int>.generate(nonceBytes, (_) => random.nextInt(256));
    final compressed = Uint8List.fromList(gzip.encode(plain));
    final box = await AesGcm.with256bits().encrypt(
      compressed,
      secretKey: key,
      nonce: nonce,
    );
    return Uint8List.fromList(
        [...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Null on a truncated payload, a bit flip, a wrong key or a failed inflate.
  /// Never a partial result.
  static Future<Uint8List?> open(
    Uint8List sealed, {
    required SecretKey key,
  }) async {
    if (sealed.length <= nonceBytes + tagBytes ||
        sealed.length > maxSealedBytes) {
      return null;
    }
    try {
      final nonce = sealed.sublist(0, nonceBytes);
      final macStart = sealed.length - tagBytes;
      final box = SecretBox(
        sealed.sublist(nonceBytes, macStart),
        nonce: nonce,
        mac: Mac(sealed.sublist(macStart)),
      );
      final compressed =
          await AesGcm.with256bits().decrypt(box, secretKey: key);
      return _inflate(Uint8List.fromList(compressed), maxPlainBytes);
    } catch (_) {
      return null;
    }
  }

  /// gzip with a ceiling. `gzip.decode` would allocate whatever the payload
  /// claims, including a few megabytes that expand to gigabytes.
  static Uint8List? _inflate(Uint8List compressed, int limit) {
    try {
      final out = BytesBuilder(copy: false);
      var total = 0;
      final sink = gzip.decoder.startChunkedConversion(
        _LimitSink(limit, (chunk) {
          total += chunk.length;
          out.add(chunk);
        }),
      );
      sink.add(compressed);
      sink.close();
      if (total == 0) return null;
      return out.takeBytes();
    } catch (_) {
      return null;
    }
  }
}

class _LimitSink implements Sink<List<int>> {
  _LimitSink(this.limit, this.onChunk);

  final int limit;
  final void Function(List<int>) onChunk;
  int _total = 0;

  @override
  void add(List<int> data) {
    _total += data.length;
    if (_total > limit) {
      throw StateError('sync payload inflated past $limit bytes');
    }
    onChunk(data);
  }

  @override
  void close() {}
}
