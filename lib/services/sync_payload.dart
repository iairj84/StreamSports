import 'dart:convert';
import 'dart:typed_data';

import '../utils/constants.dart';
import 'settings_bundle.dart' show transferBaseKey, transferSectionOf;
import 'sync_merge.dart';

/// Keys that belong to this TV's sync machinery rather than the household's
/// preferences: the pairing secret, this device's cursor. They are never
/// uploaded, and a payload naming one is dropped like any device-only key.
bool isSyncLocalKey(String key) =>
    transferBaseKey(key).startsWith('vesper_sync_');

/// Whether a preference travels with sync at all. It must have a section in the
/// transfer contract (which already excludes resume positions, update checks,
/// caches and the playback history) and must not be sync bookkeeping.
bool isSyncedPreference(String key) =>
    !isSyncLocalKey(key) && transferSectionOf(key) != null;

/// The plaintext inside the envelope: the merged preferences, plus the stamp for
/// each key that breaks a tie between two edits of the same setting, plus the id
/// it belongs to.
///
/// Carrying the id is what stops a payload from one household being replayed
/// into another: the key differs anyway, but the check names the failure
/// instead of reporting "corrupt".
class SyncPayload {
  const SyncPayload({
    required this.syncId,
    required this.values,
    required this.stamps,
    this.appVersion = '',
    this.capturedAt,
  });

  /// Bumped only when this JSON shape changes incompatibly.
  static const int format = 1;

  /// The uncompressed JSON ceiling. A real snapshot is a few hundred kilobytes;
  /// this exists so a hostile payload cannot be inflated and decoded for free.
  static const int maxJsonBytes = 12 * 1024 * 1024;

  final String syncId;
  final Map<String, Object?> values;
  final Map<String, int> stamps;
  final String appVersion;
  final DateTime? capturedAt;

  SyncSnapshot get snapshot => SyncSnapshot(values: values, stamps: stamps);

  /// Everything this device would sync from [snapshot], minus the local parts
  /// that must never leave it.
  static SyncPayload fromSnapshot(
    SyncSnapshot snapshot, {
    required String syncId,
    String appVersion = '',
  }) {
    final values = <String, Object?>{};
    final stamps = <String, int>{};
    for (final entry in snapshot.values.entries) {
      if (!isSyncedPreference(entry.key)) continue;
      values[entry.key] = normalizeSyncedValue(
          entry.key, _withoutLocalParts(entry.key, entry.value));
    }
    for (final entry in snapshot.stamps.entries) {
      if (values.containsKey(entry.key)) stamps[entry.key] = entry.value;
    }
    return SyncPayload(
      syncId: syncId,
      values: values,
      stamps: stamps,
      appVersion: appVersion,
      capturedAt: DateTime.now(),
    );
  }

  Map<String, Object?> toJson() => {
        'v': format,
        'id': syncId,
        'app': appVersion,
        if (capturedAt != null)
          'at': capturedAt!.toUtc().toIso8601String(),
        'values': values,
        'stamps': stamps,
      };

  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  /// The preference content alone, with keys sorted, for deciding whether a
  /// round would actually change anything. Stamps are bookkeeping: two devices
  /// that agree on every value have nothing to send.
  String contentString() {
    final keys = values.keys.toList()..sort();
    return jsonEncode({
      for (final key in keys) key: values[key],
    });
  }

  /// Null when [json] is not a payload this build understands.
  static SyncPayload? fromJson(Object? json) {
    if (json is! Map) return null;
    if (json['v'] != format) return null;
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final raw = json['values'];
    if (raw is! Map) return null;
    final values = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String || key.isEmpty || key.length > 200) return null;
      if (!isSyncedPreference(key)) continue;
      final value = entry.value;
      if (!_validValue(value)) return null;
      values[key] = normalizeSyncedValue(key, value);
    }
    final stamps = <String, int>{};
    final rawStamps = json['stamps'];
    if (rawStamps is Map) {
      for (final entry in rawStamps.entries) {
        final key = entry.key;
        final stamp = entry.value;
        if (key is String && stamp is int && values.containsKey(key)) {
          stamps[key] = stamp;
        }
      }
    }
    final captured = DateTime.tryParse('${json['at'] ?? ''}');
    return SyncPayload(
      syncId: id,
      values: values,
      stamps: stamps,
      appVersion: '${json['app'] ?? ''}',
      capturedAt: captured,
    );
  }

  static SyncPayload? decode(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxJsonBytes) return null;
    try {
      return fromJson(jsonDecode(utf8.decode(bytes)));
    } catch (_) {
      return null;
    }
  }

  /// The same value shapes a transfer bundle accepts: JSON cannot carry
  /// anything else, and a surprise here means the payload is not ours.
  static bool _validValue(Object? value) =>
      value is String ||
      value is bool ||
      value is int ||
      value is double ||
      (value is List && value.every((entry) => entry is String));

  /// The sports picks blob carries `rejected`, which is what *this* viewer
  /// declined on *this* TV in the last twelve hours. It would suppress a channel
  /// the other room never rejected, so it is removed before upload — including
  /// from a key with a per-viewer suffix.
  static Object? _withoutLocalParts(String key, Object? value) {
    if (transferBaseKey(key) != AppConstants.keySportsChannelPicks) return value;
    Object? decoded = value;
    final asString = value is String;
    if (asString) {
      final trimmed = value.trim();
      if (!trimmed.startsWith('{')) return value;
      try {
        decoded = jsonDecode(trimmed);
      } catch (_) {
        return value;
      }
    }
    if (decoded is! Map || !decoded.containsKey('rejected')) return value;
    final copy = <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    }..remove('rejected');
    return asString ? jsonEncode(copy) : copy;
  }
}
