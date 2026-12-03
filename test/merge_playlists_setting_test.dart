import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two playlists carrying the same USA / Sports / Movies titles — the exact
/// shape from the report that the merged column must collapse to one row each.
class _TwoPlaylistManager extends PlaylistManager {
  _TwoPlaylistManager(super.storage, super.db);

  Channel _channel(String pid, String group, int i) => Channel(
      id: '$pid::$group::$i',
      rawId: '$group $i',
      playlistId: pid,
      name: '$group $i',
      group: group,
      url: 'https://example.test/live');

  @override
  List<M3uGroup> get tvGroups => [
        for (final pid in const ['a', 'b'])
          for (final title in const ['USA', 'Sports', 'Movies'])
            M3uGroup(title: title, playlistId: pid, channels: [
              _channel(pid, title, 1),
              _channel(pid, title, 2),
            ]),
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<StorageService> storage() async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    return storage;
  }

  test('merge switch defaults to on and persists', () async {
    final first = await storage();
    expect(first.getMergePlaylists(), isTrue);
    await first.setMergePlaylists(false);
    expect(first.getMergePlaylists(), isFalse);

    final reopened = StorageService();
    await reopened.init();
    expect(reopened.getMergePlaylists(), isFalse);
    await reopened.setMergePlaylists(true);
    expect(reopened.getMergePlaylists(), isTrue);
  });

  test('shared titles merge into one row per title by default', () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    expect(playlist.mergePlaylistsAcrossProviders, isTrue);
    final merged = playlist.liveTvColumnGroups();
    expect(merged.map((g) => g.title), ['USA', 'Sports', 'Movies']);
    expect(
        merged.every((g) => g.playlistId == allPlaylistsGroupId), isTrue,
        reason: 'every shared title stands for all playlists');
    // Both copies' channels survive the merge.
    expect(merged.first.channels, hasLength(4));
  });

  test('switching the merge off restores one set per playlist', () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    await playlist.setMergePlaylists(false);
    expect(playlist.mergePlaylistsAcrossProviders, isFalse);
    final separate = playlist.liveTvColumnGroups();
    expect(separate, hasLength(6));
    expect(separate.map((g) => g.playlistId), containsAll(['a', 'b']));
    expect(
        separate.where((g) => g.title == 'USA').map((g) => g.playlistId),
        ['a', 'b']);
    await playlist.setMergePlaylists(true);
    expect(playlist.liveTvColumnGroups(), hasLength(3));
  });

  test('merged rows fold into one playlist-neutral tree', () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    final tree = buildLiveCategoryTree(playlist.liveTvColumnGroups(),
        layouts: {allPlaylistsGroupId: 'organised'});
    final playlistIds = <String>{};
    // Titles a leaf stands for: a collection's own label is the folder's
    // wording ("US guide"), so count the source titles it was built from.
    final covered = <String>[];
    void walk(LiveCategoryNode node) {
      playlistIds.add(node.playlistId);
      final group = node.group;
      if (group is LiveCategoryCollection) {
        covered.addAll(group.sourceTitles);
      } else if (group != null) {
        covered.add(group.title);
      }
      for (final child in node.children) {
        walk(child);
      }
    }

    for (final node in tree) {
      walk(node);
    }
    expect(playlistIds, {allPlaylistsGroupId},
        reason: 'no per-playlist section or divider can appear');
    expect(covered, hasLength(3),
        reason: 'each shared title is covered by exactly one row');
    expect(covered.toSet(), {'USA', 'Sports', 'Movies'});
  });
}
