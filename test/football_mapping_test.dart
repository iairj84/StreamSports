import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/utils/live_category_folders.dart';
import 'package:nox_iptv/utils/provider_category.dart';

M3uGroup category(String title) =>
    M3uGroup(title: title, playlistId: 'p', channels: const []);

/// The original category titles shown under [label], whether the tree left
/// them as a folder or collapsed a one-child folder into its collection.
Set<String>? contentsOf(List<LiveCategoryNode> nodes, String label) {
  for (final node in nodes) {
    if (node.label == label) {
      if (node.group case final LiveCategoryCollection collection) {
        return {for (final source in collection.sources) source.title};
      }
      if (node.group == null) {
        final titles = <String>[];
        void walk(List<LiveCategoryNode> children) {
          for (final child in children) {
            if (child.group case final LiveCategoryCollection collection) {
              titles.addAll(collection.sources.map((s) => s.title));
            } else if (child.group != null) {
              titles.add(child.label);
            } else {
              walk(child.children);
            }
          }
        }

        walk(node.children);
        return titles.toSet();
      }
    }
    if (node.group == null) {
      final found = contentsOf(node.children, label);
      if (found != null) return found;
    }
  }
  return null;
}

void main() {
  group('plain FOOTBALL follows the playlist region', () {
    for (final (title, region) in [
      ('US| FOOTBALL', 'us'),
      ('US| FOOTBALL HD', 'us'),
      ('Canada | Football', 'ca'),
    ]) {
      test('$title goes to American football', () {
        final parsed = parseProviderCategory(title);
        expect(parsed.region, region, reason: title);
        final collection =
            providerSportCollection(parsed.name, region: parsed.region);
        expect(collection?.$1, 'American football', reason: title);
        expect(collection?.$2, ['Sports', 'American football'], reason: title);
      });
    }

    for (final title in ['UK| FOOTBALL', 'AR| FOOTBALL', 'FOOTBALL']) {
      test('$title stays with soccer', () {
        final parsed = parseProviderCategory(title);
        final collection =
            providerSportCollection(parsed.name, region: parsed.region);
        expect(collection?.$1, 'Football (soccer) channels', reason: title);
        expect(collection?.$2, ['Sports', 'Football (soccer)'], reason: title);
      });
    }

    for (final title in ['US| SOCCER', 'UK| SOCCER', 'Soccer']) {
      test('$title is soccer whatever the region', () {
        final parsed = parseProviderCategory(title);
        final collection =
            providerSportCollection(parsed.name, region: parsed.region);
        expect(collection?.$1, 'Football (soccer) channels', reason: title);
        expect(collection?.$2, ['Sports', 'Football (soccer)'], reason: title);
      });
    }

    test('a soccer competition name is never read as the American game', () {
      for (final title in [
        'US| PREMIER LEAGUE',
        'US| UEFA',
        'US| FOOTBALL LEAGUE',
      ]) {
        final parsed = parseProviderCategory(title);
        final collection =
            providerSportCollection(parsed.name, region: parsed.region);
        expect(collection?.$2, ['Sports', 'Football (soccer)'], reason: title);
      }
    });
  });

  test('college names fold into the sport they are played in', () {
    for (final (title, label, sport) in [
      ('US| NCAAF', 'American football', 'American football'),
      ('US| NCAA Football', 'American football', 'American football'),
      ('US| College Football', 'American football', 'American football'),
      ('US| CFB', 'American football', 'American football'),
      ('US| NCAAB', 'Basketball', 'Basketball'),
      ('US| NCAA Basketball', 'Basketball', 'Basketball'),
      ('US| College Basketball', 'Basketball', 'Basketball'),
    ]) {
      final parsed = parseProviderCategory(title);
      final collection =
          providerSportCollection(parsed.name, region: parsed.region);
      expect(collection?.$1, label, reason: title);
      expect(collection?.$2, ['Sports', sport], reason: title);
    }
  });

  test('the organised tree keeps the two games in separate folders', () {
    final tree = buildLiveCategoryTree([
      category('US| NFL'),
      category('US| NCAAF'),
      category('UK| FOOTBALL'),
      category('UK| PREMIER LEAGUE'),
      category('US| NBA'),
      category('US| COLLEGE BASKETBALL'),
    ], layouts: const {
      'p': 'organised'
    });

    expect(contentsOf(tree, 'American football'), {'US| NCAAF', 'US| NFL'});
    expect(contentsOf(tree, 'Football (soccer)'),
        {'UK| FOOTBALL', 'UK| PREMIER LEAGUE'});
    expect(
        contentsOf(tree, 'Basketball'), {'US| COLLEGE BASKETBALL', 'US| NBA'});
    expect(contentsOf(tree, 'Football'), isNull,
        reason: 'The unqualified folder name is gone');
  });

  test('a lone collection collapses to its own label', () {
    // Compaction keeps a one-child folder from adding a level; the collection
    // label is what the viewer sees, so the two games must not share one.
    final american = buildLiveCategoryTree([category('US| NCAAF')],
        layouts: const {'p': 'organised'});
    expect(contentsOf(american, 'American football'), {'US| NCAAF'});
    expect(contentsOf(american, 'Football (soccer)'), isNull);

    final soccer = buildLiveCategoryTree([category('UK| FOOTBALL')],
        layouts: const {'p': 'organised'});
    expect(contentsOf(soccer, 'Football (soccer) channels'), {'UK| FOOTBALL'});
    expect(contentsOf(soccer, 'American football'), isNull);
  });

  test('the curated vocabulary follows the same region rule', () {
    expect(liveCategoryPath('US| FOOTBALL'), ['Sports', 'American football']);
    expect(liveCategoryPath('UK| FOOTBALL'), ['Sports', 'Football (soccer)']);
    expect(liveCategoryPath('NCAA Football'), ['Sports', 'American football']);
    expect(liveCategoryPath('NCAAF'), ['Sports', 'American football']);
    expect(liveCategoryPath('NCAAB'), ['Sports', 'Basketball']);
    expect(liveCategoryPath('Premier League Football'),
        ['Sports', 'Football (soccer)']);
    // A Canadian football category is the American game, not the Canada bucket.
    expect(liveCategoryPath('CA| FOOTBALL'), ['Sports', 'American football']);
  });
}
