import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Drops the playlist id so a merged column builds one tree.
M3uGroup _merged(String title) => M3uGroup(
    title: title, playlistId: allPlaylistsGroupId, channels: const []);

/// Where a category ends up, as the column shows it: its folder path plus the
/// row's own label (a collection is labelled by its display name). A folder
/// holding a single row is lifted to its parent, so `HOCKEY` alone reads as
/// one root row rather than an empty `Sports` wrapper.
List<String> pathOf(List<LiveCategoryNode> tree, String title) {
  final found = <String>[];
  void walk(List<LiveCategoryNode> nodes, List<String> path) {
    for (final node in nodes) {
      final group = node.group;
      if (group != null) {
        final label = group is LiveCategoryCollection
            ? group.displayName
            : group.title;
        if (label == title || group.title == title) {
          found.add([...path, label].join(' / '));
        }
      } else {
        walk(node.children, [...path, node.label]);
      }
    }
  }

  walk(tree, const []);
  return found;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('provider categories that name plain content fold into the folders',
      () {
    final tree = buildLiveCategoryTree([
      _merged('TV Guide (US)'),
      _merged('TV Guide (UK)'),
      _merged('HOCKEY'),
      _merged('March Madness'),
      _merged('WWE'),
      _merged('NBA League Pass'),
      _merged('MOVIES'),
      _merged("KID'S CORNER"),
      _merged('SPECIAL EVENTS'),
      _merged('USA'),
      _merged('USA LOCALS (off for sports)'),
      _merged('FOX One'),
      _merged('GTA 6 Live Streams'),
    ], layouts: {allPlaylistsGroupId: 'organised'});

    // The row is labelled by its folded collection, not the provider's title.
    expect(pathOf(tree, 'Ice hockey'), ['Sports / Ice hockey']);
    expect(pathOf(tree, 'March Madness'), ['Sports / March Madness']);
    expect(pathOf(tree, 'WWE'), ['Sports / WWE']);
    expect(pathOf(tree, 'Movies'), ['Entertainment / Movies']);
    expect(pathOf(tree, 'Kids'), ['Entertainment / Kids']);
    expect(pathOf(tree, 'Special events'),
        ['Live events & PPV / Special events']);
    expect(pathOf(tree, 'USA'), ['US television / USA']);
    expect(pathOf(tree, 'Local networks'),
        ['US television / Local networks']);
    expect(pathOf(tree, 'FOX One'), ['Entertainment / FOX One']);
    expect(pathOf(tree, 'Live streams'),
        ['Live events & PPV / Live streams']);
  });

  test('a viewer choice files an unknown category exactly where they put it',
      () {
    final tree = buildLiveCategoryTree([
      _merged('TV Guide (US)'),
      _merged('TV Guide (UK)'),
      _merged('NBA League Pass'),
      _merged('Provider One-Offs'),
    ], layouts: {allPlaylistsGroupId: 'organised'}, folders: {
      categoryFolderKey('Provider One-Offs'): 'Sports',
    });
    expect(pathOf(tree, 'Provider One-Offs'), ['Sports / Provider One-Offs']);
  });

  test('a choice nests through subfolders and overrides a built-in rule', () {
    final tree = buildLiveCategoryTree([
      _merged('TV Guide (US)'),
      _merged('TV Guide (UK)'),
      _merged('HOCKEY'),
      _merged('MOVIES'),
      _merged('FOX One'),
    ], layouts: {allPlaylistsGroupId: 'organised'}, folders: {
      categoryFolderKey('hockey'): 'Entertainment',
    });
    expect(pathOf(tree, 'HOCKEY'), ['Entertainment / HOCKEY'],
        reason: 'the viewer\'s choice wins over the Ice hockey rule');
  });

  test('the category key ignores case, emoji and leading symbols', () {
    expect(categoryFolderKey('🏒 Hockey'), categoryFolderKey('HOCKEY'));
    expect(categoryFolderKey('  Movies '), categoryFolderKey('movies'));
    expect(categoryFolderKey('Hockey'), isNot(categoryFolderKey('Ice Hockey')));
  });

  test('choices persist across a restart and can be cleared', () async {
    SharedPreferences.setMockInitialValues({});
    final first = StorageService();
    await first.init();
    await first.setCategoryFolders({'hockey': 'Sports'});
    final reopened = StorageService();
    await reopened.init();
    expect(reopened.getCategoryFolders(), {'hockey': 'Sports'});
    await reopened.setCategoryFolders(const {});
    expect(reopened.getCategoryFolders(), isEmpty);
  });
}
