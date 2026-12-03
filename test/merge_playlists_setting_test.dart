import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two playlists shaped like the report: each carries a US guide, a Canada
/// guide and the same two sports categories, under provider spellings that
/// differ only by region name ("US" vs "USA").
class _TwoPlaylistManager extends PlaylistManager {
  _TwoPlaylistManager(super.storage, super.db);

  Channel _channel(String pid, String group, int i) => Channel(
      id: '$pid::$group::$i',
      rawId: '$group $i',
      playlistId: pid,
      name: '$group $i',
      group: group,
      url: 'https://example.test/live');

  M3uGroup _group(String pid, String title) => M3uGroup(
      title: title,
      playlistId: pid,
      channels: [_channel(pid, title, 1), _channel(pid, title, 2)]);

  @override
  List<M3uGroup> get tvGroups => [
        for (final title in const [
          'TV Guide (US)',
          'TV Guide (Canada)',
          'NBA League Pass',
          'NFL Sunday Ticket',
        ])
          _group('a', title),
        for (final title in const [
          'TV Guide (USA)',
          'TV Guide (Canada)',
          'NBA League Pass',
          'NFL Sunday Ticket',
        ])
          _group('b', title),
      ];
}

/// Flattens a tree into the rows a viewer actually sees.
void walk(LiveCategoryNode node, List<String> path,
    List<(String, String, String)> rows) {
  final childPath = node.group == null ? [...path, node.label] : path;
  final group = node.group;
  if (group != null) {
    final label = group is LiveCategoryCollection
        ? group.displayName
        : liveCategoryLabel(group.title);
    rows.add((childPath.join(' / '), label, node.playlistId));
    return;
  }
  for (final child in node.children) {
    walk(child, childPath, rows);
  }
}

List<(String, String, String)> rows(List<LiveCategoryNode> tree) {
  final out = <(String, String, String)>[];
  for (final node in tree) {
    walk(node, const [], out);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<StorageService> storage() async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    return storage;
  }

  test('merging is off until the viewer turns it on, and the choice persists',
      () async {
    final first = await storage();
    expect(first.getMergePlaylists(), isFalse);
    await first.setMergePlaylists(true);
    expect(first.getMergePlaylists(), isTrue);

    final reopened = StorageService();
    await reopened.init();
    expect(reopened.getMergePlaylists(), isTrue);
    await reopened.setMergePlaylists(false);
    expect(reopened.getMergePlaylists(), isFalse);
  });

  test('off: each playlist keeps its own rows and its own heading', () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    expect(playlist.mergePlaylistsAcrossProviders, isFalse);
    final w = rows(buildLiveCategoryTree(playlist.liveTvColumnGroups(),
        layouts: {'a': 'organised', 'b': 'organised'}));
    expect(w.map((r) => r.$3).toSet(), {'a', 'b'});
    // Two of every shared thing, because each provider keeps its own list.
    expect(w.where((r) => r.$2 == 'US guide'), hasLength(2));
    expect(w.where((r) => r.$2 == 'Canada guide'), hasLength(2));
    expect(w.where((r) => r.$2 == 'NBA League Pass'), hasLength(2));
  });

  test('on: one guide row per region and one tree for every playlist',
      () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    await playlist.setMergePlaylists(true);
    final groups = playlist.liveTvColumnGroups();
    expect(groups.every((g) => g.playlistId == allPlaylistsGroupId), isTrue,
        reason: 'one id is what lets the tree be built once');
    final w = rows(buildLiveCategoryTree(groups,
        layouts: {allPlaylistsGroupId: 'organised'}));

    expect(w.map((r) => r.$3).toSet(), {allPlaylistsGroupId},
        reason: 'no per-playlist heading can appear');
    expect(w.where((r) => r.$2 == 'US guide'), hasLength(1),
        reason: '"TV Guide (US)" and "TV Guide (USA)" are one guide');
    expect(w.where((r) => r.$2 == 'Canada guide'), hasLength(1));
    expect(w.where((r) => r.$2 == 'NBA League Pass'), hasLength(1));
    expect(w.where((r) => r.$2 == 'NFL Sunday Ticket'), hasLength(1));
    // The sports categories live in one Sports folder, not two.
    final sportsRows = w.where((r) => r.$1 == 'Sports').toList();
    expect(sportsRows.map((r) => r.$2),
        containsAll(['NBA League Pass', 'NFL Sunday Ticket']));
    expect(w.where((r) => r.$1 == 'Sports / Sports'), isEmpty);
  });

  test('on: the merged column is organised even when every playlist is raw',
      () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    await playlist.setMergePlaylists(true);
    // Both playlists chose raw provider titles; the merged column still folds,
    // because it is StreamSports' list rather than either provider's.
    final tree = buildLiveCategoryTree(playlist.liveTvColumnGroups(),
        layouts: {'a': 'provider', 'b': 'provider'});
    final folders = <String>[];
    void collect(List<LiveCategoryNode> nodes, List<String> path) {
      for (final node in nodes) {
        if (node.group == null) {
          folders.add([...path, node.label].join(' / '));
          collect(node.children, [...path, node.label]);
        }
      }
    }

    collect(tree, const []);
    expect(folders, isNotEmpty, reason: 'organised, not a flat provider dump');
    expect(folders, contains('Sports'));
    expect(rows(tree).where((r) => r.$2 == 'NBA League Pass'), hasLength(1));
    expect(rows(tree).map((r) => r.$3).toSet(), {allPlaylistsGroupId});
  });

  test('on: a merged folder reads channels from both playlists', () async {
    final playlist = _TwoPlaylistManager(await storage(), CatalogDatabase());
    await playlist.setMergePlaylists(true);
    final tree = buildLiveCategoryTree(playlist.liveTvColumnGroups(),
        layouts: {allPlaylistsGroupId: 'organised'});
    final nba = rows(tree).firstWhere((r) => r.$2 == 'NBA League Pass');
    expect(nba.$3, allPlaylistsGroupId);
    final collection = [
      for (final leaf in _leaves(tree))
        if (leaf is LiveCategoryCollection && leaf.displayName == 'NBA League Pass')
          leaf,
    ].single;
    // A merged collection is scope-neutral: either provider's copy is in it.
    Channel copy(String pid) => Channel(
        id: '$pid::nba',
        rawId: 'nba',
        playlistId: pid,
        name: 'NBA TV',
        group: 'NBA League Pass',
        url: 'https://example.test/live');
    final selected = collection.select([copy('a'), copy('b')]);
    expect(selected.map((c) => c.playlistId).toSet(), {'a', 'b'});
  });
}

Iterable<M3uGroup> _leaves(List<LiveCategoryNode> nodes) sync* {
  for (final node in nodes) {
    final group = node.group;
    if (group != null) {
      yield group;
    } else {
      yield* _leaves(node.children);
    }
  }
}
