import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';

M3uGroup bucket(String title, List<String> names) =>
    M3uGroup(title: title, playlistId: 'p', channels: [
      for (final name in names)
        Channel(
            id: name,
            rawId: name,
            playlistId: 'p',
            name: name,
            group: title,
            url: 'https://example.test/$name')
    ]);

M3uGroup plain(String title) =>
    M3uGroup(title: title, playlistId: 'p', channels: const []);

List<Channel> channelsOf(List<M3uGroup> groups) =>
    [for (final g in groups) ...g.channels];

/// Throws on any read, so a test fails if the tree builder walks channels.
class UnscannableChannels extends ListBase<Channel> {
  @override
  int get length => 0;
  @override
  set length(int value) => throw StateError('Do not scan channels');
  @override
  Channel operator [](int index) => throw StateError('Do not scan channels');
  @override
  void operator []=(int index, Channel value) =>
      throw StateError('Do not scan channels');
}

LiveCategoryNode? nodeWith(List<LiveCategoryNode> nodes, String label) {
  for (final node in nodes) {
    if (node.label == label) return node;
    if (node.group == null) {
      final found = nodeWith(node.children, label);
      if (found != null) return found;
    }
  }
  return null;
}

List<LiveCategoryNode> flat(List<LiveCategoryNode> nodes) => [
      for (final node in nodes) ...[node, ...flat(node.children)]
    ];

void main() {
  test('quality buckets are recognised, topic categories are not', () {
    for (final title in [
      'US| 4K',
      'UK| 4K UHD',
      '4K & 8K Channels',
      '8K',
      'UHD',
      '4K HDR',
    ]) {
      expect(isQualityBucketCategory(title), isTrue, reason: title);
    }
    for (final title in [
      'US| 4K SPORTS',
      '4K MOVIES',
      'UK| SKY SPORTS 4K',
      'UK| CINE PRO 4K',
      'US| SPORTS',
    ]) {
      expect(isQualityBucketCategory(title), isFalse, reason: title);
    }
  });

  test('a 4K bucket lends its sports channels to Sports and keeps its row', () {
    final groups = [
      bucket('US| 4K', [
        'ESPN 4K',
        '4K Movies One',
        'Sky Sports F1 4K',
        'Discovery Channel 4K',
        'NBA TV 4K',
        'BBC News 4K',
      ]),
      plain('US| SPORTS'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    final row = nodeWith(tree, '4K sports');
    expect(row, isNotNull, reason: 'the view appears under Sports');
    expect(row!.group, isA<LiveCategoryCollection>());
    final sports = nodeWith(tree, 'Sports')!;
    expect(sports.children.map((n) => n.label), contains('4K sports'));

    final selected = (row.group! as LiveCategoryCollection)
        .select(channelsOf(groups))
        .map((c) => c.name)
        .toList();
    expect(selected, ['ESPN 4K', 'Sky Sports F1 4K', 'NBA TV 4K'],
        reason: 'provider order, sports only, section headers never match');

    // The provider's own bucket is untouched: it is still its own entry.
    final bucketEntry = flat(tree).firstWhere(
        (n) =>
            n.group != null &&
            (n.group is! LiveCategoryCollection ||
                (n.group! as LiveCategoryCollection)
                    .sources
                    .any((s) => s.title == 'US| 4K')),
        orElse: () => throw StateError('bucket entry disappeared'));
    expect(bucketEntry, isNotNull);
  });

  test('4K and 8K buckets share one row', () {
    final groups = [
      bucket('US| 4K', ['ESPN 4K', '4K Movies One']),
      bucket('US| 8K', ['NBA TV 8K', '8K Documentaries']),
      plain('US| SPORTS'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    final row = nodeWith(tree, '4K & 8K sports');
    expect(row, isNotNull);
    final names = (row!.group! as LiveCategoryCollection)
        .select(channelsOf(groups))
        .map((c) => c.name)
        .toList();
    expect(names, ['ESPN 4K', 'NBA TV 8K']);
    expect(nodeWith(tree, '4K sports'), isNull);
  });

  test('no quality bucket, no row', () {
    final groups = [
      bucket('US| SPORTS', ['ESPN', 'Sky Sports F1']),
      plain('US| NBA'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    expect(flat(tree).map((n) => n.label), isNot(contains('4K sports')));
    expect(flat(tree).map((n) => n.label), isNot(contains('4K & 8K sports')));
  });

  test('a bucket with nothing sporty resolves to an empty view', () {
    // Presence is category metadata only - the tree never scans channels - so
    // the cue has to be the thing that stays quiet.
    final groups = [
      bucket(
          'US| 4K', ['4K Movies One', 'Discovery Channel 4K', 'BBC News 4K']),
      plain('US| SPORTS'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    final row = nodeWith(tree, '4K sports')!.group! as LiveCategoryCollection;
    expect(row.select(channelsOf(groups)), isEmpty);
  });

  test('building the tree never reads channel lists', () {
    final groups = [
      M3uGroup(
          title: 'US| 4K', playlistId: 'p', channels: UnscannableChannels()),
      plain('US| SPORTS'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    expect(nodeWith(tree, '4K sports'), isNotNull);
  });

  test('the view survives a refresh and follows new buckets', () {
    final groups = [
      bucket('US| 4K', ['ESPN 4K']),
      plain('US| SPORTS'),
    ];
    final tree =
        buildLiveCategoryTree(groups, layouts: const {'p': 'organised'});
    final row = nodeWith(tree, '4K sports')!.group! as LiveCategoryCollection;
    final refreshed = refreshLiveCategoryCollection(row, [
      bucket('US| 4K', ['ESPN 4K']),
      bucket('UK| 8K', ['Sky Sports 8K']),
    ]);
    expect(refreshed.channelCue, isNotNull);
    expect(refreshed.sourceTitles, {'US| 4K', 'UK| 8K'});
    expect(
        refreshed
            .select(channelsOf([
              bucket('US| 4K', ['ESPN 4K']),
              bucket('UK| 8K', ['Sky Sports 8K']),
            ]))
            .map((c) => c.name),
        ['ESPN 4K', 'Sky Sports 8K']);
  });
}
