import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Serves the one fixture catalogue from a file and never touches a network.
class _FileStorage extends StorageService {
  _FileStorage(this.path);
  final String path;

  @override
  Future<String?> cacheFilePath(String name) async => path;

  @override
  Future<String?> readCacheFile(String name) async => null;

  @override
  Future<void> writeCacheFile(String name, String content) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppConstants.keyMigratedToMultiPlaylist: true,
      AppConstants.keyFavoritesDbReconciled: true,
    });
  });

  Future<PlaylistManager> manager(
      {bool sportsOnly = false, bool includeLive = true}) async {
    final dir = await Directory.systemTemp.createTemp('sports-only-test-');
    addTearDown(() => dir.delete(recursive: true));
    final channel = Channel(
        id: 'fixture::one',
        rawId: 'one',
        playlistId: 'fixture',
        name: 'ESPN',
        group: 'Sports',
        url: 'https://example.invalid/never-played');
    final file = File('${dir.path}/cache.json')
      ..writeAsStringSync(jsonEncode([channel.toJson()]));
    final storage = _FileStorage(file.path);
    await storage.init();
    await storage.setPlaylists([
      PlaylistProfile(
          id: 'fixture',
          name: 'Big provider',
          mode: 'm3u',
          m3uUrl: 'https://example.invalid/not-used',
          epgUrl: 'https://example.invalid/guide.xml',
          sortOrder: 0,
          createdAt: DateTime(2026),
          sportsOnly: sportsOnly,
          includeLive: includeLive),
    ]);
    final playlist = PlaylistManager(storage, CatalogDatabase());
    await playlist.init();
    await playlist.ensureLiveChannelsLoaded();
    return playlist;
  }

  test('a browsable playlist supplies Live TV and the Sports index', () async {
    final playlist = await manager();
    expect([for (final c in playlist.visibleLiveChannels) c.name], ['ESPN']);
    expect(playlist.hasLiveChannels, isTrue);
    expect(playlist.epgSources(), hasLength(1));
    expect([for (final c in SportsChannelMatcher.matchChannels(playlist)) c.name],
        ['ESPN']);
    playlist.dispose();
  });

  test('matching-only keeps the channels out of Live TV and the guide',
      () async {
    final playlist = await manager(sportsOnly: true);
    expect(playlist.visibleLiveChannels, isEmpty);
    expect(playlist.hasLiveChannels, isFalse);
    expect(playlist.tvGroups, isEmpty);
    // Its guide would be downloaded for channels nothing browses.
    expect(playlist.epgSources(), isEmpty);
    // Playback still works: only the browsing surfaces are narrowed.
    expect(playlist.isPlaylistEnabled('fixture'), isTrue);
    expect(playlist.profiles.single.sportsOnly, isTrue);
    playlist.dispose();
  });

  test('matching-only still supplies the hub channel index', () async {
    final playlist = await manager(sportsOnly: true);
    final channels = SportsChannelMatcher.matchChannels(playlist);
    expect([for (final c in channels) c.name], ['ESPN']);
    expect(playlist.sportsMatchChannelsFor('fixture'), hasLength(1));
    // Preferred-playlist ordering reads the same set.
    final preferred =
        SportsChannelMatcher.matchChannels(playlist, preferredId: 'fixture');
    expect(preferred.first.name, 'ESPN');
    playlist.dispose();
  });

  test('turning the mode off gives the channels back to Live TV', () async {
    final playlist = await manager();
    await playlist.setPlaylistSportsScope(
        'fixture', PlaylistSportsScope.sportsOnly);
    expect(playlist.visibleLiveChannels, isEmpty);
    final revision = playlist.liveRevision;
    await playlist
        .setPlaylistSportsScope('fixture', PlaylistSportsScope.everything);
    expect([for (final c in playlist.visibleLiveChannels) c.name], ['ESPN']);
    expect(playlist.liveRevision, greaterThan(revision));
    playlist.dispose();
  });

  test('one setter writes one consistent pair of flags', () async {
    final playlist = await manager();
    await playlist.setPlaylistSportsScope('fixture', PlaylistSportsScope.off);
    var profile = playlist.profiles.single;
    expect((profile.includeSports, profile.sportsOnly), (false, false));
    await playlist.setPlaylistSportsScope(
        'fixture', PlaylistSportsScope.sportsOnly);
    profile = playlist.profiles.single;
    expect((profile.includeSports, profile.sportsOnly), (true, true));
    await playlist
        .setPlaylistSportsScope('fixture', PlaylistSportsScope.everything);
    profile = playlist.profiles.single;
    expect((profile.includeSports, profile.sportsOnly), (true, false));
    playlist.dispose();
  });

  test('a disabled playlist loses browsing and matching alike', () async {
    final playlist = await manager(sportsOnly: true);
    await playlist.setPlaylistEnabled('fixture', false);
    expect(playlist.visibleLiveChannels, isEmpty);
    expect(SportsChannelMatcher.matchChannels(playlist), isEmpty);
    playlist.dispose();
  });

  test('the matching-only flag survives storage and defaults off', () {
    final profile = PlaylistProfile(
        id: 'p',
        name: 'P',
        mode: 'm3u',
        m3uUrl: 'https://example.invalid/x',
        sortOrder: 0,
        createdAt: DateTime(2026),
        sportsOnly: true);
    expect(PlaylistProfile.fromJson(profile.toJson()).sportsOnly, isTrue);
    final saved = profile.toJson()..remove('sportsOnly');
    expect(PlaylistProfile.fromJson(saved).sportsOnly, isFalse);
    expect(profile.copyWith(sportsOnly: false).sportsOnly, isFalse);
    expect(profile.copyWith().sportsOnly, isTrue);
  });
}
