import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// AUD-007: every profile mutation is a read-modify-write of the whole list.
/// A background update and a settings edit that overlap must both survive.
PlaylistProfile _profile({String id = 'p1', String name = 'Living room'}) =>
    PlaylistProfile(
      id: id,
      name: name,
      mode: 'm3u',
      m3uUrl: 'https://example.invalid/list.m3u',
      createdAt: DateTime(2026),
      sortOrder: 0,
    );

Future<StorageService> _storage() async {
  SharedPreferences.setMockInitialValues({
    'iptv_classic_layout_v1': true,
    'iptv_library_tabs_v1': true,
    'iptv_multiview_v1': true,
    'sports_coverage_v92': true,
  });
  final storage = StorageService();
  await storage.init();
  return storage;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a background update and a user edit that overlap both survive',
      () async {
    final storage = await _storage();
    final manager = PlaylistManager(storage, CatalogDatabase());
    addTearDown(manager.dispose);
    await manager.addPlaylist(_profile());

    // The background update is queued first; the user edit carries a copy
    // taken before that background write landed.
    final background =
        manager.rememberWorkingServer('p1', 'https://backup.example.invalid');
    final expiry = storage.updatePlaylist('p1', (stored) {
      stored.expiresAt = DateTime(2027);
      return stored;
    });
    final edit = manager.updatePlaylist(_profile().copyWith(name: 'Renamed'));

    await Future.wait([background, expiry, edit]);

    final saved = storage.getPlaylists().single;
    expect(saved.name, 'Renamed');
    expect(saved.lastWorkingServer, 'https://backup.example.invalid');
    expect(saved.expiresAt, DateTime(2027));
  });

  test('concurrent stored-profile updates compose instead of overwriting',
      () async {
    final storage = await _storage();
    await storage.updatePlaylists((_) => [_profile()]);

    final results = await Future.wait([
      storage.updatePlaylist('p1', (stored) {
        stored.expiresAt = DateTime(2027);
        return stored;
      }),
      storage.updatePlaylist('p1', (stored) {
        stored.maxConnections = 3;
        return stored;
      }),
      storage.updatePlaylist('p1', (stored) {
        stored.activeConnections = 1;
        return stored;
      }),
    ]);

    expect(results.every((profile) => profile != null), isTrue);
    final saved = storage.getPlaylists().single;
    expect(saved.expiresAt, DateTime(2027));
    expect(saved.maxConnections, 3);
    expect(saved.activeConnections, 1);
  });

  test('removing a backup server still clears the working server it was',
      () async {
    final storage = await _storage();
    final manager = PlaylistManager(storage, CatalogDatabase());
    addTearDown(manager.dispose);
    await manager.addPlaylist(_profile());

    await manager.rememberWorkingServer('p1', 'https://b.example.invalid');
    await manager.addBackupServer('p1', 'https://b.example.invalid');
    expect(storage.getPlaylists().single.backupServers,
        ['https://b.example.invalid']);

    await manager.removeBackupServer('p1', 'https://b.example.invalid');
    final saved = storage.getPlaylists().single;
    expect(saved.backupServers, isEmpty);
    expect(saved.lastWorkingServer, isNull);
  });
}
