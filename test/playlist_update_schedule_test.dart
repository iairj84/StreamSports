import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';

/// Records which playlists the schedule decided to re-fetch, instead of
/// opening a connection for one.
class _SchedulePlaylist extends PlaylistManager {
  _SchedulePlaylist(super.storage, super.catalogDb);

  final refreshed = <String>[];

  @override
  Future<void> loadPlaylist(String playlistId) async => refreshed.add(playlistId);
}

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('The update schedule must not be exercised here');
}

PlaylistProfile _m3u(String id,
        {bool enabled = true, int frequencyDays = 3, int sort = 0}) =>
    PlaylistProfile(
        id: id,
        name: id,
        mode: 'm3u',
        m3uUrl: 'https://example.invalid/$id',
        enabled: enabled,
        sortOrder: sort,
        syncFrequencyDays: frequencyDays,
        createdAt: DateTime(2026));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    HttpOverrides.global = _NoNetwork();
    SharedPreferences.setMockInitialValues({
      AppConstants.keyMigratedToMultiPlaylist: true,
      AppConstants.keyFavoritesDbReconciled: true,
    });
  });
  tearDown(() => HttpOverrides.global = null);

  Future<StorageService> storage(List<PlaylistProfile> profiles) async {
    final value = StorageService();
    await value.init();
    await value.setPlaylists(profiles);
    return value;
  }

  test('an M3U playlist is due once its own interval has passed', () async {
    final store = await storage([_m3u('daily', frequencyDays: 1)]);
    final playlist = _SchedulePlaylist(store, CatalogDatabase());
    final profile = store.getPlaylists().single;

    // Never fetched: due immediately, so a fresh install fills in.
    expect(playlist.isContentStale(profile), isTrue);

    await store.setLastFullSyncAt(
        profile.id, DateTime.now().subtract(const Duration(hours: 6)));
    expect(playlist.isContentStale(profile), isFalse);

    await store.setLastFullSyncAt(
        profile.id, DateTime.now().subtract(const Duration(days: 2)));
    expect(playlist.isContentStale(profile), isTrue,
        reason: 'An M3U playlist has no catalogue to page through: the last '
            'successful re-fetch is its whole update');

    playlist.dispose();
  });

  test('only enabled playlists past their interval are re-fetched',
      () async {
    final store = await storage([
      _m3u('stale'),
      _m3u('fresh', sort: 1),
      _m3u('disabled', enabled: false, sort: 2),
    ]);
    await store.setLastFullSyncAt(
        'stale', DateTime.now().subtract(const Duration(days: 5)));
    await store.setLastFullSyncAt(
        'fresh', DateTime.now().subtract(const Duration(hours: 2)));
    await store.setLastFullSyncAt(
        'disabled', DateTime.now().subtract(const Duration(days: 30)));
    final playlist = _SchedulePlaylist(store, CatalogDatabase());

    await playlist.refreshStalePlaylists();

    expect(playlist.refreshed, ['stale'],
        reason: 'A playlist inside its interval is left alone, and a disabled '
            'one is never fetched; the update runs silently, with no prompt');

    playlist.dispose();
  });
}
