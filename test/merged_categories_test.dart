import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';
import 'package:nox_iptv/utils/merged_categories.dart';

Channel _channel(String playlist, String rawId, String group) => Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: rawId,
      group: group,
      url: 'https://example.invalid/$rawId',
    );

M3uGroup _group(String playlist, String title,
        {bool hidden = false, List<Channel> channels = const []}) =>
    M3uGroup(
      title: title,
      playlistId: playlist,
      channels: channels,
      isHidden: hidden,
    );

void main() {
  test('two playlists with the same three categories show three rows', () {
    final merged = mergeCategories([
      [
        _group('a', 'USA'),
        _group('a', 'Sports'),
        _group('a', 'Movies'),
      ],
      [
        _group('b', 'USA'),
        _group('b', 'Sports'),
        _group('b', 'Movies'),
      ],
    ]);

    expect([for (final group in merged) group.title],
        ['USA', 'Sports', 'Movies']);
    expect(merged.every((group) => group.playlistId == allPlaylistsGroupId), isTrue);
  });

  test('invisible bytes do not block a merge of identical-looking titles', () {
    final merged = mergeCategories([
      [_group('a', 'USA')],
      [_group('b', '\u200bUSA\u200b')],
      [_group('c', 'U\u00adSA')],
    ]);
    expect(merged, hasLength(1));
    expect(merged.single.title, 'USA');
    expect(merged.single.playlistId, allPlaylistsGroupId);
  });

  test('repeated inner whitespace does not block a merge', () {
    final merged = mergeCategories([
      [_group('a', 'Sports News')],
      [_group('b', 'Sports   News')],
    ]);
    expect(merged, hasLength(1));
    expect(merged.single.title, 'Sports News');
    expect(merged.single.playlistId, allPlaylistsGroupId);
  });

  test('visible differences still keep rows apart', () {
    final merged = mergeCategories([
      [_group('a', 'USA'), _group('a', 'USA \u2022 East')],
      [_group('b', 'USA')],
    ]);
    expect([for (final group in merged) group.title],
        ['USA', 'USA \u2022 East']);
    expect(merged.first.playlistId, allPlaylistsGroupId);
    expect(merged.last.playlistId, 'a');
  });

  test('the row shows the first playlist\'s own spelling', () {
    final merged = mergeCategories([
      [_group('a', 'Sports')],
      [_group('b', 'SPORTS ')],
    ]);

    expect(merged.single.title, 'Sports');
    expect(merged.single.playlistId, allPlaylistsGroupId);
  });

  test('a title only one playlist has keeps that playlist\'s own row', () {
    final merged = mergeCategories([
      [_group('a', 'USA'), _group('a', 'Sports')],
      [_group('b', 'USA'), _group('b', 'Kids')],
    ]);

    expect([for (final group in merged) '${group.playlistId}:${group.title}'],
        ['$allPlaylistsGroupId:USA', 'a:Sports', 'b:Kids']);
  });

  test('merged channels are unioned in playlist order without repeats', () {
    final espnA = _channel('a', 'espn', 'Sports');
    final espnB = _channel('b', 'espn', 'Sports');
    final merged = mergeCategories([
      [
        _group('a', 'Sports', channels: [espnA]),
      ],
      [
        _group('b', 'Sports', channels: [espnB]),
      ],
    ]);

    expect([for (final c in merged.single.channels) c.id], ['a::espn', 'b::espn']);
  });

  test('a merged row is hidden only when every copy is', () {
    final shown = mergeCategories([
      [_group('a', 'USA', hidden: true)],
      [_group('b', 'USA')],
    ]);
    expect(shown.single.isHidden, isFalse);

    final hidden = mergeCategories([
      [_group('a', 'USA', hidden: true)],
      [_group('b', 'USA', hidden: true)],
    ]);
    expect(hidden.single.isHidden, isTrue);
  });

  test('a single playlist is unchanged, order included', () {
    final groups = [
      _group('a', 'USA'),
      _group('a', 'Sports'),
      _group('a', 'Movies'),
    ];
    final merged = mergeCategories([groups]);

    expect(identical(merged[0], groups[0]), isTrue);
    expect([for (final group in merged) group.playlistId], ['a', 'a', 'a']);
  });

  test('a merged folder draws channels from every playlist', () {
    final collection = LiveCategoryCollection('Sports', allPlaylistsGroupId, [
      _group('a', 'Sports'),
      _group('b', 'Sports'),
    ], const ['Sports']);

    expect(collection.contains(_channel('a', 'espn', 'Sports')), isTrue);
    expect(collection.contains(_channel('b', 'espn', 'Sports')), isTrue);
  });

  test('a single playlist\'s folder still excludes the other playlist', () {
    final collection = LiveCategoryCollection(
        'Sports', 'a', [_group('a', 'Sports')], const ['Sports']);

    expect(collection.contains(_channel('a', 'espn', 'Sports')), isTrue);
    expect(collection.contains(_channel('b', 'espn', 'Sports')), isFalse);
  });

  test('one playlist contributing a title twice keeps the first', () {
    final first = _group('a', 'Sports');
    final again = _group('a', 'SPORTS');
    final merged = mergeCategories([
      [first, again],
      [_group('b', 'Sports')],
    ]);

    expect(merged.single.playlistId, allPlaylistsGroupId);
    expect(merged.single.title, 'Sports');
  });
}
