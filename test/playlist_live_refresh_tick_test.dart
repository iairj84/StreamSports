import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// Records which playlists the tick decided were due, instead of downloading.
class _TickPlaylist extends PlaylistManager {
  _TickPlaylist(super.storage, super.catalogDb);

  final refreshed = <String>[];

  @override
  Future<bool> refreshChannelsInBackground(PlaylistProfile profile) async {
    refreshed.add(profile.id);
    return true;
  }
}

PlaylistProfile _profile(String id, {bool enabled = true, int hours = 12}) =>
    PlaylistProfile(
        id: id,
        name: id,
        mode: 'm3u',
        m3uUrl: 'https://example.invalid/$id',
        enabled: enabled,
        sortOrder: 0,
        syncFrequencyHours: hours,
        createdAt: DateTime(2026));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<StorageService> storage(List<PlaylistProfile> profiles) async {
    final value = StorageService();
    await value.init();
    await value.setPlaylists(profiles);
    return value;
  }

  test('a playlist inside its interval is left alone', () async {
    final profiles = [_profile('recent')];
    final store = await storage(profiles);
    await store.setLastLiveRefreshAt(
        'recent', DateTime.now().subtract(const Duration(hours: 2)));
    final playlist = _TickPlaylist(store, CatalogDatabase());

    await playlist.refreshLiveChannelsIfDue();

    expect(playlist.refreshed, isEmpty,
        reason: 'Twelve-hour interval, two hours since the last refresh');
    playlist.dispose();
  });

  test('a playlist past its interval is refreshed', () async {
    final profiles = [_profile('due')];
    final store = await storage(profiles);
    await store.setLastLiveRefreshAt(
        'due', DateTime.now().subtract(const Duration(hours: 13)));
    final playlist = _TickPlaylist(store, CatalogDatabase());

    await playlist.refreshLiveChannelsIfDue();

    expect(playlist.refreshed, ['due']);
    playlist.dispose();
  });

  test('a playlist that has never been refreshed is due', () async {
    final store = await storage([_profile('new')]);
    final playlist = _TickPlaylist(store, CatalogDatabase());

    await playlist.refreshLiveChannelsIfDue();

    expect(playlist.refreshed, ['new'],
        reason: 'No stamp is an install from before the tick existed, which '
            'must not wait a whole interval to be checked once');
    playlist.dispose();
  });

  test('the live-list tick waits while a stream plays', () async {
    final store = await storage([_profile('due')]);
    await store.setLastLiveRefreshAt(
        'due', DateTime.now().subtract(const Duration(hours: 13)));
    final playlist = _TickPlaylist(store, CatalogDatabase());
    playlist.playbackBusy = () => true;

    await playlist.refreshLiveChannelsIfDue();

    expect(playlist.refreshed, isEmpty,
        reason: 'A list swap while a stream plays could stutter the picture');
    playlist.dispose();
  });

  test('a disabled playlist is never refreshed', () async {
    final store = await storage([_profile('off', enabled: false)]);
    final playlist = _TickPlaylist(store, CatalogDatabase());

    await playlist.refreshLiveChannelsIfDue();

    expect(playlist.refreshed, isEmpty);
    playlist.dispose();
  });
}
