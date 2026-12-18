import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../models/channel.dart';
import '../models/sports.dart';
import 'sports_board_disk_cache.dart';
import 'sports_channel_matcher.dart';
import 'sports_match_inputs.dart';
import 'sports_match_session.dart';

/// Stable identity for a completed board's disk snapshot. Object identities
/// are not stable across restarts, so the snapshot is keyed on the values the
/// user chose plus content fingerprints.
class SportsBoardDiskKey {
  const SportsBoardDiskKey({
    required this.day,
    this.preferredPlaylistId,
    required this.viewerId,
    required this.onlineExtras,
    required this.catalogueFingerprint,
    this.guideUpdatedAt,
  });

  /// Local calendar day, `YYYY-MM-DD`.
  final String day;
  final String? preferredPlaylistId;
  final String viewerId;
  final bool onlineExtras;
  final int catalogueFingerprint;
  final DateTime? guideUpdatedAt;

  Map<String, Object?> toJson() => {
        'day': day,
        'preferredPlaylistId': preferredPlaylistId,
        'viewerId': viewerId,
        'onlineExtras': onlineExtras,
        'catalogue': catalogueFingerprint,
        'guideUpdatedAt': guideUpdatedAt?.millisecondsSinceEpoch,
      };

  static SportsBoardDiskKey? fromJson(Object? value) {
    try {
      final map = value as Map;
      final updated = map['guideUpdatedAt'];
      return SportsBoardDiskKey(
        day: map['day'] as String,
        preferredPlaylistId: map['preferredPlaylistId'] as String?,
        viewerId: map['viewerId'] as String,
        onlineExtras: map['onlineExtras'] == true,
        catalogueFingerprint: (map['catalogue'] as num).toInt(),
        guideUpdatedAt: updated == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                (updated as num).toInt()),
      );
    } catch (_) {
      return null;
    }
  }

  bool sameAs(SportsBoardDiskKey other) =>
      day == other.day &&
      preferredPlaylistId == other.preferredPlaylistId &&
      viewerId == other.viewerId &&
      onlineExtras == other.onlineExtras &&
      catalogueFingerprint == other.catalogueFingerprint &&
      guideUpdatedAt?.millisecondsSinceEpoch ==
          other.guideUpdatedAt?.millisecondsSinceEpoch;
}

/// Small presentation cache shared by the hub and multiview picker.
/// Completed boards live in memory; the app also enables a disk copy so a
/// cold open can show the last board while the normal pass rechecks it.
/// Scores still come from their normal feed caches and refresh on every visit.
/// No widgets, focus nodes, players or full channel indexes are retained here.
class SportsBrowseCache with WidgetsBindingObserver {
  SportsBrowseCache();
  static final shared = SportsBrowseCache().._observe();
  void _observe() => WidgetsBinding.instance.addObserver(this);

  /// How long a completed board is reused by later visits and from disk. The
  /// key fingerprints the guide, catalogue and day, so changed evidence still
  /// misses; inside this window each event's own boundary and age decide what
  /// is rechecked, instead of the whole board being matched again on arrival.
  static const retention = Duration(minutes: 60);
  static const maxDiskBytes = 8 * 1024 * 1024;
  static const _profile = bool.fromEnvironment('IPTV_PROFILE_SPORTS');

  final _entries = <Object, SportsBrowseSnapshot>{};
  bool _diskEnabled = false;
  String? _diskPath;
  Future<File?>? _diskFileFuture;
  Map<String, Object?>? _pendingDisk;
  int _pendingEpoch = 0;
  int _diskEpoch = 0;
  Future<void>? _diskWrite;

  /// Enabled from the app entry point. Widget tests construct the screen
  /// directly, so disk persistence never leaks between their cases unless
  /// they enable it on purpose.
  void enableDisk({String? path}) {
    _diskEnabled = true;
    _diskPath = path;
    _diskFileFuture = null;
  }

  void disableDisk() {
    _diskEnabled = false;
    _diskPath = null;
    _diskFileFuture = null;
    _pendingDisk = null;
    _diskEpoch++;
  }

  @visibleForTesting
  void forgetMemory() => _entries.clear();

  @visibleForTesting
  Future<void> get diskWritten => _diskWrite ?? Future<void>.value();

  SportsBrowseSnapshot? read(Object key, DateTime now) {
    _entries.removeWhere((_, value) =>
        now.isBefore(value.savedAt) || !now.isBefore(value.expiresAt));
    return _entries[key];
  }

  void save(Object key, SportsMatchSession session, List<SportsGame> guideGames,
      Object? signature, DateTime now,
      {required Iterable<SportsGame> games,
      Object? guideDiscovery,
      DateTime? guideDiscoveryUntil,
      Object? guideVersion,
      SportsBoardDiskKey? diskKey}) {
    // Bound memory independently of the number of enabled leagues/days.
    if (session.identities.length > 2000) return;
    final until = now.add(retention);
    final gameList = List<SportsGame>.unmodifiable(games);
    final boundaries = <String, DateTime>{};
    for (final game in gameList) {
      final eventBoundary = sportsMatchBoundary(game, now);
      if (eventBoundary != null) {
        boundaries[SportsChannelPicks.eventKey(game)] = eventBoundary;
      }
    }
    _entries.remove(key);
    final snapshot = SportsBrowseSnapshot(session.copy(),
        List.unmodifiable(guideGames), signature, now, until, boundaries,
        guideDiscovery: guideDiscovery,
        guideDiscoveryUntil: guideDiscoveryUntil,
        guideVersion: guideVersion,
        boardGames: gameList);
    _entries[key] = snapshot;
    // Four, not two: the key carries the day and the preferred playlist, so
    // one viewer normally holds up to four variants and the oldest was being
    // dropped while it was still the board they were about to return to.
    while (_entries.length > 4) {
      _entries.remove(_entries.keys.first);
    }
    if (_diskEnabled &&
        diskKey != null &&
        signature != null &&
        snapshot._session.completedCount > 0) {
      _queueDiskSnapshot(diskKey, snapshot, gameList);
    }
  }

  void _queueDiskSnapshot(SportsBoardDiskKey diskKey,
      SportsBrowseSnapshot snapshot, List<SportsGame> gameList) {
    try {
      final state = snapshot._session.exportDiskState();
      final payload = <String, Object?>{
        'version': 1,
        'key': diskKey.toJson(),
        'savedAt': snapshot.savedAt.millisecondsSinceEpoch,
        'expiresAt': snapshot.expiresAt.millisecondsSinceEpoch,
        'guideDiscovery': snapshot.guideDiscovery != null,
        'guideDiscoveryUntil':
            snapshot.guideDiscoveryUntil?.millisecondsSinceEpoch,
        'boundaries': {
          for (final entry in snapshot._boundaries.entries)
            entry.key: entry.value.millisecondsSinceEpoch,
        },
        'session': {
          'identities': state.identities,
          'fixtures': state.fixtures,
          'completed': state.completed,
          'checkedAt': {
            for (final entry in state.checkedAt.entries)
              entry.key: entry.value.millisecondsSinceEpoch,
          },
          'pickIds': state.pickIds,
          'matches': {
            for (final entry in state.matches.entries)
              entry.key: entry.value.map(encodeChannelMatch).toList(),
          },
        },
        'guideGames': snapshot.guideGames.map(encodeSportsGame).toList(),
        'boardGames': gameList.map(encodeSportsGame).toList(),
      };
      _pendingDisk = payload;
      _pendingEpoch = ++_diskEpoch;
      _diskWrite ??= _flushDisk();
    } catch (_) {
      // A derived cache failure must never interrupt browsing.
    }
  }

  Future<void> _flushDisk() async {
    try {
      while (_pendingDisk != null) {
        final payload = _pendingDisk;
        final epoch = _pendingEpoch;
        _pendingDisk = null;
        if (payload == null || epoch != _diskEpoch) continue;
        try {
          final file = await _resolveDiskFile();
          if (file == null || epoch != _diskEpoch) continue;
          final encoded = jsonEncode(payload);
          final bytes = utf8.encode(encoded).length;
          if (bytes > maxDiskBytes) {
            if (_profile) debugPrint('IPTV_SPORTS disk_write_skipped bytes=$bytes');
            continue;
          }
          if (!await file.parent.exists()) {
            await file.parent.create(recursive: true);
          }
          final temp = File('${file.path}.tmp');
          await temp.writeAsString(encoded, flush: true);
          if (epoch != _diskEpoch) continue;
          await temp.rename(file.path);
          if (_profile) debugPrint('IPTV_SPORTS disk_written bytes=$bytes');
        } catch (error) {
          if (_profile) {
            debugPrint('IPTV_SPORTS disk_write_failed ${error.runtimeType}');
          }
          // Keep the previous snapshot if this write fails.
        }
      }
    } finally {
      _diskWrite = null;
    }
  }

  Future<File?> _resolveDiskFile() async {
    if (!_diskEnabled) return null;
    final path = _diskPath;
    if (path != null) return File(path);
    return _diskFileFuture ??= () async {
      try {
        final dir = await getApplicationSupportDirectory();
        return File('${dir.path}${Platform.pathSeparator}sports-board-v1.json');
      } catch (_) {
        return null;
      }
    }();
  }

  Future<void> clearDisk() async {
    if (!_diskEnabled) return;
    final epoch = ++_diskEpoch;
    _pendingDisk = null;
    // Let an in-flight atomic write finish before deleting, or its rename can
    // recreate the old file after the clear.
    final write = _diskWrite;
    if (write != null) {
      try {
        await write;
      } catch (_) {}
    }
    // A save queued after this clear owns the file until the next clear.
    if (epoch != _diskEpoch) return;
    try {
      final file = await _resolveDiskFile();
      if (file == null) return;
      for (final target in [file, File('${file.path}.tmp')]) {
        if (await target.exists()) await target.delete();
      }
    } catch (_) {
      // Clearing a derived cache is best effort.
    }
  }

  Future<void> _deleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Loads the completed board saved by the last run. A changed guide,
  /// catalogue, day or user preference invalidates and clears the file. Event
  /// boundaries prune expired answers now; the caller rechecks the rest.
  Future<SportsBrowseSnapshot?> restoreFromDisk({
    required SportsBoardDiskKey key,
    required DateTime now,
    required Channel? Function(String id) channelById,
    required int catalogue,
  }) async {
    if (!_diskEnabled) return null;
    final file = await _resolveDiskFile();
    if (file == null) return null;
    try {
      if (!await file.exists()) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=absent');
        return null;
      }
      if (await file.length() > maxDiskBytes) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=oversize');
        await _deleteFile(file);
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['version'] != 1) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=version');
        await _deleteFile(file);
        return null;
      }
      final storedKey = SportsBoardDiskKey.fromJson(decoded['key']);
      if (storedKey == null || !storedKey.sameAs(key)) {
        if (_profile) {
          debugPrint('IPTV_SPORTS disk_miss=key '
              'stored=${storedKey == null ? 'invalid' : storedKey.day} '
              'stored_catalogue=${storedKey?.catalogueFingerprint} '
              'current_catalogue=${key.catalogueFingerprint} '
              'stored_guide=${storedKey?.guideUpdatedAt?.millisecondsSinceEpoch} '
              'current_guide=${key.guideUpdatedAt?.millisecondsSinceEpoch} '
              'stored_viewer=${storedKey?.viewerId == key.viewerId} '
              'stored_preferred=${storedKey?.preferredPlaylistId == key.preferredPlaylistId} '
              'stored_online=${storedKey?.onlineExtras == key.onlineExtras}');
        }
        await _deleteFile(file);
        return null;
      }
      final savedAt =
          DateTime.fromMillisecondsSinceEpoch((decoded['savedAt'] as num).toInt());
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(
          (decoded['expiresAt'] as num).toInt());
      if (now.isBefore(savedAt) || !now.isBefore(expiresAt)) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=time');
        await _deleteFile(file);
        return null;
      }
      final boundaries = <String, DateTime>{};
      for (final entry in (decoded['boundaries'] as Map? ?? const {}).entries) {
        if (entry.key is String && entry.value is num) {
          boundaries[entry.key as String] = DateTime.fromMillisecondsSinceEpoch(
              (entry.value as num).toInt());
        }
      }
      final session = _decodeSession(
          decoded['session'], channelById, catalogue, savedAt);
      if (session == null) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=session');
        await _deleteFile(file);
        return null;
      }
      final guideGames = _decodeGames(decoded['guideGames']);
      final boardGames = _decodeGames(decoded['boardGames']);
      if (guideGames == null || boardGames == null) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=games');
        await _deleteFile(file);
        return null;
      }
      final liveGuide = [
        for (final game in guideGames)
          if (game.end == null || game.end!.isAfter(now)) game,
      ];
      final liveBoard = [
        for (final game in boardGames)
          if (game.end == null || game.end!.isAfter(now)) game,
      ];
      var discoveryComplete = decoded['guideDiscovery'] == true;
      final untilMs = decoded['guideDiscoveryUntil'];
      var discoveryUntil = untilMs is num
          ? DateTime.fromMillisecondsSinceEpoch(untilMs.toInt())
          : null;
      if (discoveryUntil == null || !now.isBefore(discoveryUntil)) {
        // The scan's next programme boundary passed: the event list must be
        // discovered again instead of trusted as complete.
        discoveryComplete = false;
        discoveryUntil = null;
      }
      if (liveBoard.isEmpty &&
          liveGuide.isEmpty &&
          !session.matches.values.any((rows) => rows.isNotEmpty)) {
        if (_profile) debugPrint('IPTV_SPORTS disk_miss=empty');
        await _deleteFile(file);
        return null;
      }
      if (_profile) {
        debugPrint('IPTV_SPORTS disk_hit events=${liveBoard.length} '
            'guide=${liveGuide.length} '
            'discovery=$discoveryComplete');
      }
      return SportsBrowseSnapshot(
          session, List.unmodifiable(liveGuide), null, savedAt, expiresAt,
          boundaries,
          guideDiscovery: discoveryComplete ? true : null,
          guideDiscoveryUntil: discoveryUntil,
          boardGames: List.unmodifiable(liveBoard),
          guideUpdatedAt: key.guideUpdatedAt,
          restoredFromDisk: true);
    } catch (error) {
      if (_profile) {
        debugPrint('IPTV_SPORTS disk_miss=error ${error.runtimeType}');
      }
      await _deleteFile(file);
      return null;
    }
  }

  SportsMatchSession? _decodeSession(
      Object? value,
      Channel? Function(String id) channelById,
      int catalogue,
      DateTime savedAt) {
    try {
      final map = value as Map;
      Map<String, String> strings(Object? raw) =>
          Map<String, String>.from(raw as Map? ?? const {});
      final identities = strings(map['identities']);
      final fixtures = strings(map['fixtures']);
      final rawCompleted = strings(map['completed']);
      final rawCheckedAt = <String, DateTime>{};
      for (final entry
          in (map['checkedAt'] as Map? ?? const {}).entries) {
        if (entry.key is String && entry.value is num) {
          rawCheckedAt[entry.key as String] =
              DateTime.fromMillisecondsSinceEpoch((entry.value as num).toInt());
        }
      }
      final pickIds = <String, String?>{};
      for (final entry in (map['pickIds'] as Map? ?? const {}).entries) {
        if (entry.key is String) {
          pickIds[entry.key as String] = entry.value as String?;
        }
      }
      final matches = <String, List<ChannelMatch>>{};
      for (final entry
          in (map['matches'] as Map? ?? const {}).entries) {
        final rows = <ChannelMatch>[];
        final decodedRows = entry.value as List? ?? const [];
        for (final row in decodedRows) {
          final match = decodeChannelMatch(row, channelById);
          if (match == null) return null;
          rows.add(match);
        }
        if (entry.key is String) {
          matches[entry.key as String] = List.unmodifiable(rows);
        }
      }
      final completed = <String, String>{};
      final checkedAt = <String, DateTime>{};
      for (final entry in rawCompleted.entries) {
        final identity = identities[entry.key];
        if (identity == null || identity != entry.value) continue;
        if (!matches.containsKey(entry.key)) continue;
        completed[entry.key] = entry.value;
        checkedAt[entry.key] = rawCheckedAt[entry.key] ?? savedAt;
      }
      final session = SportsMatchSession.fromDiskState(
          SportsMatchSessionDiskState(
            identities: identities,
            fixtures: fixtures,
            completed: completed,
            checkedAt: checkedAt,
            pickIds: pickIds,
            matches: matches,
          ),
          catalogue: catalogue);
      return session;
    } catch (_) {
      return null;
    }
  }

  List<SportsGame>? _decodeGames(Object? value) {
    try {
      final result = <SportsGame>[];
      for (final row in value as List? ?? const []) {
        final game = decodeSportsGame(row);
        if (game == null) return null;
        result.add(game);
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  @override
  void didHaveMemoryPressure() => _entries.clear();
}

class SportsBrowseSnapshot {
  SportsBrowseSnapshot(this._session, this.guideGames, this.signature,
      this.savedAt, this.expiresAt, this._boundaries,
      {this.guideDiscovery,
      this.guideDiscoveryUntil,
      this.guideVersion,
      this.boardGames = const [],
      this.guideUpdatedAt,
      this.restoredFromDisk = false});
  final SportsMatchSession _session;
  final List<SportsGame> guideGames;
  final Object? signature;
  final Map<String, DateTime> _boundaries;
  final DateTime savedAt, expiresAt;

  /// Games that filled the board when this snapshot was saved, used by a cold
  /// restore until fresh score feeds arrive.
  final List<SportsGame> boardGames;

  /// The completed guide discovery this board came from, so a later visit does
  /// not rescan the whole day for the event list it already has.
  final Object? guideDiscovery;
  final DateTime? guideDiscoveryUntil;

  /// The guide the board was matched against. The matches survive a guide
  /// refresh; the events discovered from that guide do not, so a restoring
  /// route compares this with its own version before trusting them.
  final Object? guideVersion;

  /// The persisted guide refresh timestamp that a disk snapshot was keyed on.
  final DateTime? guideUpdatedAt;
  final bool restoredFromDisk;

  /// Every route owns its mutable state. Restoring never extends evidence age.
  SportsMatchSession restoreSession({DateTime? at, int? catalogue}) {
    final restored = _session.copy();
    final now = at ?? DateTime.now();
    if (catalogue != null) restored.bindCatalogue(catalogue);
    if (boardGames.isNotEmpty) restored.bindRestoredGames(boardGames);
    restored.expireEvents({
      for (final e in _boundaries.entries)
        if (!now.isBefore(e.value)) e.key,
    });
    return restored;
  }
}
