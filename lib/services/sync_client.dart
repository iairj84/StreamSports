import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'sync_crypto.dart';
import 'sync_merge.dart';
import 'sync_payload.dart';

/// Why a sync call stopped. Each one has its own words on screen: "wrong code",
/// "this sync is full" and "the store could not be reached" are different
/// problems with different fixes, and one sentence for all of them leaves the
/// viewer with nothing to do.
enum SyncFailure {
  /// No connection, DNS failure, or the store did not answer in time. Local
  /// data is untouched; the next push retries.
  unreachable,

  /// The token does not belong to this id. A different secret was typed.
  unauthorized,

  /// The sync this TV remembers no longer exists — deleted, or expired after 90
  /// days cold.
  missing,

  /// Reset from another TV. The old id stays refused for 30 days.
  revoked,

  /// This app build is older than the store allows to write. Reading still
  /// works; updating the app restores syncing.
  upgrade,

  /// Every TV this sync allows already has a slot. The cap is the store's and
  /// can change there, so no number is named here.
  deviceLimit,

  /// The snapshot is over the store's 4 MB.
  tooLarge,

  /// Too many requests from this address this hour.
  rateLimited,

  /// The snapshot did not authenticate, did not decode, or belongs to another
  /// sync. Nothing local was written.
  unreadable,

  /// Another TV kept writing while this one tried to; three attempts is enough.
  busy,

  /// The store failed (5xx). Not this device's fault, and worth retrying.
  server,
}

class SyncException implements Exception {
  const SyncException(this.failure, [this.detail]);

  final SyncFailure failure;
  final String? detail;

  /// What the Sync screen shows. Written for someone holding a remote on the
  /// sofa, not for a log.
  String get message => switch (failure) {
        SyncFailure.unreachable =>
          'The sync service could not be reached. This TV keeps its settings '
              'and tries again later.',
        SyncFailure.unauthorized =>
          'This TV is not allowed to write to this sync. Link it again with a '
              'code from another TV.',
        SyncFailure.missing =>
          'This sync no longer exists. Link this TV to another one, or start a '
              'new sync.',
        SyncFailure.revoked =>
          'Sync was reset on another TV. Link this TV again to join the new '
              'sync.',
        SyncFailure.upgrade =>
          'This TV needs an app update before it can change the household sync. '
              'Its current settings are safe.',
        SyncFailure.deviceLimit =>
          'This sync is full. Remove a TV on another TV, then try again.',
        SyncFailure.tooLarge =>
          'These settings are too large to sync. Nothing was changed.',
        SyncFailure.rateLimited =>
          'The sync service is busy. It tries again in a few minutes.',
        SyncFailure.unreadable =>
          'The synced settings from another TV could not be read. Nothing was '
              'changed on this TV.',
        SyncFailure.busy =>
          'Another TV kept changing settings while this one synced. Try again '
              'in a moment.',
        SyncFailure.server =>
          'The sync service had a problem. This TV keeps its settings and tries '
              'again later.',
      };

  @override
  String toString() => 'SyncException(${failure.name}${detail == null ? '' : ': $detail'})';
}

/// One read from the store.
class SyncRemote {
  const SyncRemote({
    required this.version,
    this.payload,
    this.notModified = false,
    this.exists = true,
  });

  /// The version this read is at; 0 when the sync has never been written.
  final int version;

  /// Null when [notModified] (nothing changed since the version we asked
  /// about) or on [exists] false.
  final SyncPayload? payload;

  final bool notModified;
  final bool exists;

  SyncSnapshot get snapshot =>
      payload?.snapshot ?? const SyncSnapshot(values: <String, Object?>{});
}

/// What one sync round did.
class SyncRun {
  const SyncRun({
    required this.merged,
    required this.version,
    required this.uploaded,
    required this.changed,
    this.payload,
  });

  final SyncMergeResult merged;

  /// The store's version after this round.
  final int version;

  /// Whether this TV wrote the snapshot.
  final bool uploaded;

  /// Whether [merged] differs from what this TV had — the caller writes those
  /// keys, live or deferred.
  final bool changed;

  /// The uploaded payload, kept so the next round can compare content instead
  /// of rebuilding it.
  final SyncPayload? payload;
}

/// A device slot on the sync, as another device sees it.
class SyncDeviceSlot {
  const SyncDeviceSlot({
    required this.slot,
    required this.seen,
    required this.you,
    this.name,
  });

  /// A short prefix of the hashed device id — enough to tell slots apart,
  /// useless for anything else.
  final String slot;
  final DateTime seen;
  final bool you;

  /// What the device calls itself, opened here. Null when it never named itself
  /// or the name did not open, and the screen falls back to the slot.
  final String? name;

  int get idleDays => DateTime.now().difference(seen).inDays;
}

/// The store's HTTP API, and the only place that knows its shape.
///
/// Writes are conditional: `If-Match` names the version this device last read,
/// and a `412` means another TV wrote in between. That is handled here as a new
/// pull, a fresh merge and another attempt — so a TV that has been off for a
/// week reconciles on its first push rather than waiting to be restarted.
class SyncClient {
  SyncClient({
    required String base,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  })  : _base = base.trim().replaceAll(RegExp(r'/+$'), ''),
        _http = httpClient ?? http.Client();

  /// Attempts at a write when other TVs keep winning the race.
  static const int maxAttempts = 3;

  /// Sent with every sync request. The store refuses snapshot writes from
  /// older builds so their merge bugs cannot overwrite a newer household.
  static const int protocol = 2;

  final String _base;
  final http.Client _http;
  final Duration timeout;

  Uri _uri(String path) => Uri.parse('$_base$path');

  void close() => _http.close();

  /// Pull, merge, and push only what the store does not have yet.
  ///
  /// [base] is the snapshot this TV last agreed with; [local] is what it has
  /// now. A device joining for the first time passes an empty base.
  Future<SyncRun> sync({
    required SyncKeys keys,
    required String deviceId,
    required SyncSnapshot local,
    required SyncSnapshot base,
    int? version,
    SyncKeyKind Function(String key)? kindOf,
    String appVersion = '',
    String? deviceName,
    bool replace = false,
    bool allowCreate = true,
  }) async {
    // Sealed once per round: the store keeps it on this device's slot, so the
    // other devices see a name without this one ever opening the Sync screen.
    final sealedName = deviceName == null || deviceName.isEmpty
        ? null
        : await SyncSlotName.seal(
            slot: slotPrefixOf(deviceId), name: deviceName, key: keys.key);
    final dirty = replace || !sameSnapshotContent(local.values, base.values);
    var currentVersion = version;
    var currentBase = base;

    for (var attempt = 0; attempt < maxAttempts; attempt += 1) {
      // Only suppress the body when this TV has nothing of its own to send: a
      // 304 is a promise that nothing needs pushing, which is false otherwise.
      final knownVersion = attempt == 0 && !dirty ? currentVersion : null;
      final remote = await fetch(
        keys: keys,
        deviceId: deviceId,
        knownVersion: knownVersion,
        sealedName: sealedName,
      );

      if (remote.notModified) {
        return SyncRun(
          merged: SyncMergeResult(
            values: local.values,
            stamps: local.stamps,
            conflicts: const [],
          ),
          version: currentVersion ?? remote.version,
          uploaded: false,
          changed: false,
        );
      }

      if (!remote.exists && !allowCreate) {
        // An idle read must never turn a missing household into a new empty one.
        return SyncRun(
          merged: SyncMergeResult(
            values: local.values,
            stamps: local.stamps,
            conflicts: const [],
          ),
          version: 0,
          uploaded: false,
          changed: false,
        );
      }

      final merged = replace
          ? SyncMergeResult(
              values: local.values,
              stamps: local.stamps,
              conflicts: const [],
            )
          : mergeSyncSnapshots(
              base: currentBase,
              ours: local,
              theirs: remote.snapshot,
              kindOf: kindOf,
            );
      // The merge carries the winning side's stamp; a key that never had one is
      // stamped now, on its first upload, so the next conflict has something to
      // compare.
      final mergedValues = {
        for (final entry in merged.values.entries)
          entry.key: normalizeSyncedValue(entry.key, entry.value),
      };
      final stamps = _stampsWith(merged, now: DateTime.now().millisecondsSinceEpoch);
      final stamped = SyncMergeResult(
        values: mergedValues,
        stamps: stamps,
        conflicts: merged.conflicts,
      );
      final payload = SyncPayload.fromSnapshot(
        SyncSnapshot(values: stamped.values, stamps: stamped.stamps),
        syncId: keys.id,
        appVersion: appVersion,
      );

      if (remote.exists && sameSnapshotContent(stamped.values, remote.snapshot.values)) {
        // Converged already: adopting theirs is enough, no write needed.
        return SyncRun(
          merged: stamped,
          version: remote.version,
          uploaded: false,
          changed: !sameSnapshotContent(stamped.values, local.values),
          payload: payload,
        );
      }

      final sealed = await SyncEnvelope.seal(payload.encode(), key: keys.key);
      if (sealed.length > SyncEnvelope.maxSealedBytes) {
        throw const SyncException(SyncFailure.tooLarge);
      }
      final written = await _put(
        keys: keys,
        deviceId: deviceId,
        version: remote.exists ? remote.version : 0,
        body: sealed,
        sealedName: sealedName,
      );
      if (written != null) {
        return SyncRun(
          merged: stamped,
          version: written,
          uploaded: true,
          changed: !sameSnapshotContent(stamped.values, local.values),
          payload: payload,
        );
      }
      // 412: another TV wrote between our read and our write. Re-read and
      // re-merge against the same base — the snapshot we last agreed with —
      // so our changes and theirs both survive the second attempt. Our own
      // changes are still in `local`, which is why the base must not move.
    }
    throw const SyncException(SyncFailure.busy);
  }

  /// Read the snapshot. [knownVersion] sends `If-None-Match`, so an unchanged
  /// store answers `304` with no body.
  Future<SyncRemote> fetch({
    required SyncKeys keys,
    required String deviceId,
    int? knownVersion,
    String? sealedName,
  }) async {
    final response = await _send(
      'GET',
      _uri('/api/sync/${keys.id}'),
      headers: {
        ..._authHeaders(keys, deviceId),
        if (knownVersion != null) 'if-none-match': '"$knownVersion"',
        if (sealedName != null) 'x-sync-name': sealedName,
      },
    );
    if (response.statusCode == 304) {
      return SyncRemote(
        version: _version(response) ?? knownVersion ?? 0,
        notModified: true,
      );
    }
    if (response.statusCode == 404) {
      return const SyncRemote(version: 0, exists: false);
    }
    if (response.statusCode != 200) _throwFor(response);
    // The body is ciphertext: gzip, then AES-256-GCM. A payload that fails to
    // authenticate or decode is dropped whole, never half-applied.
    final plain = await SyncEnvelope.open(response.bodyBytes, key: keys.key);
    if (plain == null) {
      throw const SyncException(SyncFailure.unreadable, 'envelope');
    }
    final payload = SyncPayload.decode(plain);
    if (payload == null || payload.syncId != keys.id) {
      throw const SyncException(SyncFailure.unreadable, 'payload');
    }
    return SyncRemote(version: _version(response) ?? 0, payload: payload);
  }

  /// Conditional write. Null means the store answered `412` — someone else got
  /// there first, and the caller re-reads.
  Future<int?> _put({
    required SyncKeys keys,
    required String deviceId,
    required int version,
    required Uint8List body,
    String? sealedName,
  }) async {
    final response = await _send(
      'PUT',
      _uri('/api/sync/${keys.id}'),
      headers: {
        ..._authHeaders(keys, deviceId),
        'if-match': '"$version"',
        'content-type': 'application/octet-stream',
        if (sealedName != null) 'x-sync-name': sealedName,
      },
      body: body,
    );
    if (response.statusCode == 412) return null;
    if (response.statusCode != 204) _throwFor(response);
    return _version(response) ?? version + 1;
  }

  /// Publish the sealed secret into a link slot so another TV can join with the
  /// 16 digits. The code expires after ten minutes and works once.
  Future<void> putLink(SyncLink link, Uint8List sealed) async {
    final response = await _send(
      'PUT',
      _uri('/api/link/${link.slot}'),
      headers: const {'content-type': 'application/octet-stream'},
      body: sealed,
    );
    if (response.statusCode != 204) _throwFor(response);
  }

  /// Collect the secret another TV published. Null when the code is wrong,
  /// expired or already used — three cases the viewer fixes the same way, by
  /// asking the other TV for a new code.
  Future<Uint8List?> fetchLink(SyncLink link) async {
    final response = await _send('GET', _uri('/api/link/${link.slot}'));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) _throwFor(response);
    return response.bodyBytes;
  }

  /// Stage the 16 digits so the other end can collect them. The row lives five
  /// minutes and reads once; a body that is not 16 digits is refused by the
  /// store and surfaces as a named failure here, never a hang.
  Future<void> putPickup({required String pickupId, required String code}) async {
    final response = await _send(
      'PUT',
      _uri('/api/pickup/$pickupId'),
      body: Uint8List.fromList(utf8.encode(code)),
    );
    if (response.statusCode != 204) _throwFor(response);
  }

  /// Collect the digits the phone staged. Null when nothing was submitted yet,
  /// expired, or already collected — the TV owns the deadline and keeps
  /// polling, so the three count the same here.
  Future<String?> fetchPickup({required String pickupId}) async {
    final response = await _send('GET', _uri('/api/pickup/$pickupId'));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) _throwFor(response);
    return response.body;
  }

  /// The slots on this sync, with `you` on this TV's own and every name opened.
  ///
  /// A name that does not open — a damaged blob, or one sealed under another
  /// key — reads as null, so one bad slot never fails the whole list.
  Future<List<SyncDeviceSlot>> devices({
    required SyncKeys keys,
    required String deviceId,
  }) async {
    final response = await _send(
      'GET',
      _uri('/api/sync/${keys.id}/devices'),
      headers: _authHeaders(keys, deviceId),
    );
    if (response.statusCode != 200) _throwFor(response);
    final decoded = _decodeJson(response.bodyBytes);
    final list = decoded?['devices'];
    if (list is! List) throw const SyncException(SyncFailure.server, 'devices');
    final slots = <SyncDeviceSlot>[];
    for (final entry in list) {
      if (entry is! Map) continue;
      final slot = '${entry['slot'] ?? ''}';
      final sealed = entry['name'];
      slots.add(SyncDeviceSlot(
        slot: slot,
        seen: DateTime.fromMillisecondsSinceEpoch(
            ((entry['seen'] as num?)?.toInt() ?? 0) * 1000),
        you: entry['you'] == true,
        name: sealed is String && sealed.isNotEmpty
            ? await SyncSlotName.open(slot: slot, sealed: sealed, key: keys.key)
            : null,
      ));
    }
    return slots;
  }

  /// Name a slot on this sync: this device's own, or another one from [devices].
  ///
  /// The name is sealed and the store keeps bytes it cannot read. It is locked
  /// once set, so the device it belongs to cannot undo it by reporting its own
  /// name on the next round; naming it again replaces it.
  ///
  /// [slot] is the prefix of the row being named. The plain text names it, so a
  /// blob swapped onto another slot does not open there.
  Future<void> nameDevice({
    required SyncKeys keys,
    required String deviceId,
    required String slot,
    required String name,
  }) async {
    final sealed =
        await SyncSlotName.seal(slot: slot, name: name, key: keys.key);
    final response = await _send(
      'PUT',
      _uri('/api/sync/${keys.id}/device'),
      headers: {
        ..._authHeaders(keys, deviceId),
        'x-sync-slot': slot,
        'content-type': 'text/plain; charset=utf-8',
      },
      body: Uint8List.fromList(utf8.encode(sealed)),
    );
    if (response.statusCode != 204) _throwFor(response);
  }

  /// Free this TV's slot, so a replaced TV does not hold one of the four.
  Future<void> forgetDevice({
    required SyncKeys keys,
    required String deviceId,
  }) async {
    final response = await _send(
      'DELETE',
      _uri('/api/sync/${keys.id}/device'),
      headers: _authHeaders(keys, deviceId),
    );
    if (response.statusCode != 204) _throwFor(response);
  }

  /// Reset: overwrite the snapshot with a reset marker, drop every slot, and
  /// leave the old id answering `410` for 30 days so a TV that still has the
  /// secret stops with a clear message instead of resurrecting the sync.
  Future<void> reset({
    required SyncKeys keys,
    required String deviceId,
    required int version,
  }) async {
    final response = await _send(
      'PUT',
      _uri('/api/sync/${keys.id}'),
      headers: {
        ..._authHeaders(keys, deviceId),
        'if-match': '"$version"',
        'x-sync-revoke': '1',
        'content-type': 'application/octet-stream',
      },
      body: Uint8List(0),
    );
    if (response.statusCode != 204) _throwFor(response);
  }

  /// Delete the snapshot outright, without the 30-day refusal. Used when the
  /// household stops syncing and wants the ciphertext gone; the key is on the
  /// TVs, so nothing here was readable anyway.
  Future<void> deleteSync({required SyncKeys keys, required String deviceId}) async {
    final response = await _send(
      'DELETE',
      _uri('/api/sync/${keys.id}'),
      headers: _authHeaders(keys, deviceId),
    );
    if (response.statusCode != 204 && response.statusCode != 404) {
      _throwFor(response);
    }
  }

  Map<String, String> _authHeaders(SyncKeys keys, String deviceId) => {
        'x-sync-token': keys.token,
        'x-sync-device': deviceId,
        'x-sync-protocol': '$protocol',
      };

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Uint8List? body,
  }) async {
    try {
      final request = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) request.bodyBytes = body;
      final streamed = await _http.send(request).timeout(timeout);
      return await http.Response.fromStream(streamed).timeout(timeout);
    } on SyncException {
      rethrow;
    } on TimeoutException {
      throw const SyncException(SyncFailure.unreachable, 'timeout');
    } on Exception catch (error) {
      throw SyncException(SyncFailure.unreachable, '${error.runtimeType}');
    }
  }

  /// Turns a non-success status into the one failure the viewer can act on.
  Never _throwFor(http.Response response) {
    final error = response.headers['x-sync-error'];
    final failure = switch (response.statusCode) {
      403 => error == 'device-limit'
          ? SyncFailure.deviceLimit
          : SyncFailure.unauthorized,
      404 => SyncFailure.missing,
      410 => SyncFailure.revoked,
      413 => SyncFailure.tooLarge,
      426 => SyncFailure.upgrade,
      // This client always sends a version when it writes; reaching here means
      // the store changed under it, which the next attempt resolves.
      428 => SyncFailure.server,
      429 => SyncFailure.rateLimited,
      _ => SyncFailure.server,
    };
    throw SyncException(failure, error ?? '${response.statusCode}');
  }

  /// `ETag: "7"` → 7. Absent or unparseable → null, and the caller falls back.
  static int? _version(http.Response response) {
    final raw = response.headers['etag'];
    if (raw == null) return null;
    final match = RegExp(r'\d+').firstMatch(raw);
    if (match == null) return null;
    return int.tryParse(match.group(0)!);
  }

  static Map<String, Object?>? _decodeJson(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }
}

/// A stamp for every merged key. The merge carries the stamps of whichever side
/// won; a key that never had one gets "now" on its first upload, so the next
/// conflict on that key has something to compare.
Map<String, int> _stampsWith(SyncMergeResult merged, {required int now}) => {
      for (final key in merged.values.keys)
        key: (merged.stamps[key] ?? 0) == 0 ? now : merged.stamps[key]!,
    };

/// Whether two preference maps hold the same content. Used for "is there
/// anything to send" and "did anything arrive", so a value replaced with an
/// identical one costs no request.
bool sameSnapshotContent(Map<String, Object?> a, Map<String, Object?> b) {
  if (identical(a, b)) return true;
  final left = a.keys.toList()..sort();
  final right = b.keys.toList()..sort();
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i += 1) {
    if (left[i] != right[i]) return false;
  }
  return jsonEncode({
        for (final key in left) key: a[key],
      }) ==
      jsonEncode({
        for (final key in right) key: b[key],
      });
}
