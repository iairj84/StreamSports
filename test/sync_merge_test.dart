import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/sync_merge.dart';
import 'package:nox_iptv/utils/constants.dart';

SyncSnapshot snap(Map<String, Object?> values, [Map<String, int> stamps = const {}]) =>
    SyncSnapshot(values: values, stamps: stamps);

SyncMergeResult merge(
  Map<String, Object?> base,
  Map<String, Object?> ours,
  Map<String, Object?> theirs, {
  Map<String, int> oursStamps = const {},
  Map<String, int> theirsStamps = const {},
}) =>
    mergeSyncSnapshots(
      base: snap(base),
      ours: snap(ours, oursStamps),
      theirs: snap(theirs, theirsStamps),
    );

void main() {
  test('a key only they changed comes across', () {
    final result = merge(
      {AppConstants.keyLanguage: 'en'},
      {AppConstants.keyLanguage: 'en'},
      {AppConstants.keyLanguage: 'fr'},
    );
    expect(result.values[AppConstants.keyLanguage], 'fr');
    expect(result.conflicts, isEmpty);
  });

  test('a key only we changed is kept', () {
    final result = merge(
      {AppConstants.keyLanguage: 'en'},
      {AppConstants.keyLanguage: 'it'},
      {AppConstants.keyLanguage: 'en'},
    );
    expect(result.values[AppConstants.keyLanguage], 'it');
  });

  test('two scalar edits resolve by the newer stamp and are reported', () {
    final newer = merge(
      {AppConstants.keyLanguage: 'en'},
      {AppConstants.keyLanguage: 'it'},
      {AppConstants.keyLanguage: 'fr'},
      oursStamps: {AppConstants.keyLanguage: 200},
      theirsStamps: {AppConstants.keyLanguage: 100},
    );
    expect(newer.values[AppConstants.keyLanguage], 'it');
    expect(newer.conflicts, [AppConstants.keyLanguage]);

    final older = merge(
      {AppConstants.keyLanguage: 'en'},
      {AppConstants.keyLanguage: 'it'},
      {AppConstants.keyLanguage: 'fr'},
      oursStamps: {AppConstants.keyLanguage: 100},
      theirsStamps: {AppConstants.keyLanguage: 200},
    );
    expect(older.values[AppConstants.keyLanguage], 'fr');
  });

  test('favourites union both additions and honour a removal', () {
    const key = AppConstants.keyFavorites;
    final result = merge(
      {key: ['a', 'b']},
      {key: ['a', 'b', 'c']}, // we added c
      {key: ['b', 'd']}, // they added d, removed a
    );
    final favourites = (result.values[key]! as List).cast<String>();
    expect(favourites, containsAll(['b', 'c', 'd']));
    expect(favourites, isNot(contains('a')), reason: 'a removal wins over a stale copy');
  });

  test('favourites stored as a JSON string stay a JSON string', () {
    const key = AppConstants.keyFavorites;
    final result = merge(
      {key: jsonEncode(['a'])},
      {key: jsonEncode(['a', 'b'])},
      {key: jsonEncode(['a', 'z'])},
    );
    final raw = result.values[key];
    expect(raw, isA<String>());
    expect((jsonDecode(raw! as String) as List).cast<String>(),
        containsAll(['a', 'b', 'z']));
  });

  test('group order is never interleaved: the newer edit wins whole', () {
    const key = AppConstants.keyGroupOrder;
    final result = merge(
      {key: ['one', 'two']},
      {key: ['two', 'one']},
      {key: ['one', 'two', 'three']},
      oursStamps: {key: 100},
      theirsStamps: {key: 300},
    );
    expect(result.values[key], ['one', 'two', 'three']);
  });

  test('My Teams keeps follow order and resolves by stamp', () {
    const key = AppConstants.keySportsFollowedTeams;
    final result = merge(
      {key: ['nhl|mtl']},
      {key: ['nhl|mtl', 'nba|bos']},
      {key: ['nhl|mtl', 'nfl|buf']},
      oursStamps: {key: 500},
      theirsStamps: {key: 400},
    );
    expect(result.values[key], ['nhl|mtl', 'nba|bos']);
  });

  test('a per-viewer suffix still resolves to the right merge kind', () {
    const key = '${AppConstants.keySportsFollowedTeams}${AppConstants.viewerKeySuffix}x1';
    expect(defaultSyncKeyKind(key), SyncKeyKind.orderedList);
    expect(defaultSyncKeyKind(AppConstants.keyFavorites), SyncKeyKind.setOfStrings);
    expect(defaultSyncKeyKind(AppConstants.keySportsChannelPicks),
        SyncKeyKind.jsonEntries);
    expect(defaultSyncKeyKind(AppConstants.keyPlaylists), SyncKeyKind.jsonById);
    expect(defaultSyncKeyKind(AppConstants.keyLanguage), SyncKeyKind.scalar);
    expect(defaultSyncKeyKind(AppConstants.keySportsLeagues),
        SyncKeyKind.selectionSet);
    expect(defaultSyncKeyKind('sports_hidden_guide_leagues'),
        SyncKeyKind.selectionSet);
  });

  test('favorite leagues merge as a set: a removal survives an addition', () {
    const key = AppConstants.keySportsLeagues;
    final result = merge(
      {key: ['nfl', 'nba']},
      {key: ['nfl', 'nba', 'nhl']},
      {key: ['nba']},
      oursStamps: {key: 500},
      theirsStamps: {key: 600},
    );
    expect(result.values[key], ['nba', 'nhl']);
  });

  test('a joining TV adopts the household league list, not its defaults', () {
    const key = AppConstants.keySportsLeagues;
    final result = merge(
      <String, Object?>{},
      {key: ['nfl', 'nba', 'mlb']},
      {key: ['nba']},
    );
    expect(result.values[key], ['nba']);
  });

  test('playlists merge per id: additions from both sides survive', () {
    const key = AppConstants.keyPlaylists;
    final base = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
    ]);
    final ours = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
      {'id': 'p2', 'name': 'Bedroom'},
    ]);
    final theirs = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
      {'id': 'p3', 'name': 'Kitchen'},
    ]);
    final result = merge({key: base}, {key: ours}, {key: theirs});
    final ids = (jsonDecode(result.values[key]! as String) as List)
        .map((e) => (e as Map)['id'])
        .toList();
    expect(ids, containsAll(['p1', 'p2', 'p3']));
    expect(result.conflicts, isEmpty);
  });

  test('a playlist removed on one side and untouched on the other stays removed', () {
    const key = AppConstants.keyPlaylists;
    final base = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
      {'id': 'p2', 'name': 'Old'},
    ]);
    final ours = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
    ]);
    final result = merge({key: base}, {key: ours}, {key: base});
    final ids = (jsonDecode(result.values[key]! as String) as List)
        .map((e) => (e as Map)['id'])
        .toList();
    expect(ids, ['p1']);
  });

  test('the same playlist edited on both sides takes the newer one and says so', () {
    const key = AppConstants.keyPlaylists;
    final base = jsonEncode([
      {'id': 'p1', 'name': 'Main'},
    ]);
    final ours = jsonEncode([
      {'id': 'p1', 'name': 'Living room'},
    ]);
    final theirs = jsonEncode([
      {'id': 'p1', 'name': 'Den'},
    ]);
    final result = merge({key: base}, {key: ours}, {key: theirs},
        oursStamps: {key: 900}, theirsStamps: {key: 100});
    expect((jsonDecode(result.values[key]! as String) as List).first['name'],
        'Living room');
    expect(result.conflicts, [key]);
  });

  test('team channel picks merge per entry and never carry rejected', () {
    const key = AppConstants.keySportsChannelPicks;
    final base = jsonEncode({
      'events': {'e1': {'c': 'chan-a', 't': 1}},
      'teams': {'nhl|mtl': 'tsn1'},
      'rejected': {'e1:1': {'chan-b': 9999999999999}},
    });
    // We add a team pick; they add a different one and change a shared one.
    final ours = jsonEncode({
      'events': {'e1': {'c': 'chan-a', 't': 1}},
      'teams': {'nhl|mtl': 'tsn1', 'nba|bos': 'nbc'},
      'rejected': {'e1:1': {'chan-b': 9999999999999}},
    });
    final theirs = jsonEncode({
      'events': {'e1': {'c': 'chan-a', 't': 1}},
      'teams': {'nhl|mtl': 'tsn1', 'nfl|buf': 'cbs', 'nba|bos': 'espn'},
      'rejected': {'e1:1': {'chan-z': 1234}},
    });
    final result = merge({key: base}, {key: ours}, {key: theirs},
        oursStamps: {key: 50}, theirsStamps: {key: 90});
    final merged = jsonDecode(result.values[key]! as String) as Map;
    expect(merged['teams']['nfl|buf'], 'cbs', reason: 'their addition lands');
    expect(merged['teams']['nba|bos'], 'espn', reason: 'theirs is newer');
    expect(merged['teams']['nhl|mtl'], 'tsn1', reason: 'untouched entry is kept');
    expect(merged['rejected'], {'e1:1': {'chan-b': 9999999999999}},
        reason: 'rejected is device-local and comes from ours, never theirs');
    expect(result.conflicts, [key], reason: 'the nba|bos clash is reported');
  });

  test('a cleared team mapping is not resurrected by an untouched peer', () {
    const key = AppConstants.keySportsChannelPicks;
    final base = jsonEncode({
      'teams': {'nfl:sf': 'niners', 'nfl:sea': 'seahawks'},
    });
    // Cleared on this TV: the 49ers row is gone, the Seahawks row stays.
    final ours = jsonEncode({
      'teams': {'nfl:sea': 'seahawks'},
    });
    final result = merge({key: base}, {key: ours}, {key: base},
        oursStamps: {key: 200}, theirsStamps: {key: 100});
    final merged = jsonDecode(result.values[key]! as String) as Map;
    expect(merged['teams'], {'nfl:sea': 'seahawks'},
        reason: 'the peer never touched that entry, so it stays cleared');
    expect(result.conflicts, isEmpty);
  });

  test('a key removed on one side and left alone on the other disappears', () {
    final result = merge(
      {AppConstants.keySportsShowOdds: true},
      {AppConstants.keySportsShowOdds: true},
      <String, Object?>{},
    );
    expect(result.values.containsKey(AppConstants.keySportsShowOdds), isFalse);
  });

  test('a key removed on one side but changed on the other is kept and reported', () {
    final result = merge(
      {AppConstants.keySportsShowOdds: true},
      <String, Object?>{},
      {AppConstants.keySportsShowOdds: false},
    );
    expect(result.values[AppConstants.keySportsShowOdds], false);
    expect(result.conflicts, [AppConstants.keySportsShowOdds]);
  });

  test('a joining device merges its lists in without losing anything', () {
    const key = AppConstants.keyFavorites;
    final result = merge(
      <String, Object?>{}, // no base: first sync on this TV
      {key: ['mine']},
      {key: ['theirs']},
    );
    final favourites = (result.values[key]! as List).cast<String>();
    expect(favourites, containsAll(['mine', 'theirs']));
  });

  test('channel names merge per channel instead of wiping the map', () {
    const key = '${AppConstants.keyChannelNames}_p1';
    expect(defaultSyncKeyKind(key), SyncKeyKind.jsonMap);
    final base = jsonEncode({'a': 'A', 'b': 'B'});
    final ours = jsonEncode({'a': 'A1', 'b': 'B'});
    final theirs = jsonEncode({'a': 'A', 'b': 'B1', 'c': 'C'});
    final result = merge({key: base}, {key: ours}, {key: theirs});
    final merged = jsonDecode(result.values[key]! as String) as Map;
    expect(merged, {'a': 'A1', 'b': 'B1', 'c': 'C'});
    expect(result.conflicts, isEmpty);
  });

  test('a channel name removed on one side stays removed', () {
    const key = '${AppConstants.keyChannelNames}_p1';
    final base = jsonEncode({'a': 'A', 'b': 'B'});
    final ours = jsonEncode({'a': 'A'});
    final result = merge({key: base}, {key: ours}, {key: base});
    expect(jsonDecode(result.values[key]! as String), {'a': 'A'});
  });

  test('per-playlist hidden groups merge as a set, not one whole list', () {
    const key = '${AppConstants.keyHiddenGroups}_p1';
    expect(defaultSyncKeyKind(key), SyncKeyKind.setOfStrings);
    final result = merge(
      {key: ['News', 'Sports']},
      {key: ['News', 'Sports', 'Kids']},
      {key: ['News', 'Movies']},
    );
    final merged = (result.values[key]! as List).cast<String>();
    expect(merged, containsAll(['News', 'Kids', 'Movies']));
    expect(merged, isNot(contains('Sports')));
  });

  test('per-playlist group order is an ordered list, not a scalar', () {
    const key = '${AppConstants.keyGroupOrder}_tv_p1';
    expect(defaultSyncKeyKind(key), SyncKeyKind.orderedList);
    final result = merge(
      {key: ['one', 'two']},
      {key: ['two', 'one']},
      {key: ['one', 'two', 'three']},
      oursStamps: {key: 100},
      theirsStamps: {key: 300},
    );
    expect(result.values[key], ['one', 'two', 'three']);
  });

  test('EPG overrides and channel links merge per channel', () {
    const epg = '${AppConstants.keyEpgIdOverrides}_p1';
    const links = '${AppConstants.keyChannelLinks}_p1';
    expect(defaultSyncKeyKind(epg), SyncKeyKind.jsonMap);
    expect(defaultSyncKeyKind(links), SyncKeyKind.jsonMap);
    final epgBase = jsonEncode({'a': 'x'});
    final epgOurs = jsonEncode({'a': 'x', 'b': 'y'});
    final epgTheirs = jsonEncode({'a': 'x', 'c': 'z'});
    final linkBase = jsonEncode({
      'a': {'playlistId': 'p1', 'rawId': '1'},
    });
    final linkOurs = jsonEncode({
      'a': {'playlistId': 'p1', 'rawId': '1'},
      'b': {'playlistId': 'p2', 'rawId': '2'},
    });
    final linkTheirs = jsonEncode({
      'a': {'playlistId': 'p1', 'rawId': '1'},
      'c': {'playlistId': 'p3', 'rawId': '3'},
    });
    final result = merge(
      {epg: epgBase, links: linkBase},
      {epg: epgOurs, links: linkOurs},
      {epg: epgTheirs, links: linkTheirs},
    );
    expect(jsonDecode(result.values[epg]! as String),
        {'a': 'x', 'b': 'y', 'c': 'z'});
    final mergedLinks = jsonDecode(result.values[links]! as String) as Map;
    expect(mergedLinks.keys, containsAll(['a', 'b', 'c']));
  });

  test('hidden groups per content type merge each list as a set', () {
    const key = 'hidden_groups_by_type_p1';
    expect(defaultSyncKeyKind(key), SyncKeyKind.jsonListMap);
    final base = jsonEncode({'tv': ['News'], 'vod': ['Films']});
    final ours = jsonEncode({'tv': ['News', 'Sports'], 'vod': ['Films']});
    final theirs = jsonEncode({'tv': ['News', 'Kids'], 'vod': ['Films']});
    final result = merge({key: base}, {key: ours}, {key: theirs});
    final merged = jsonDecode(result.values[key]! as String) as Map;
    expect(merged['tv'], containsAll(['News', 'Sports', 'Kids']));
    expect(merged['vod'], ['Films']);
  });

  test('playlist connection metadata is not synced and does not cause conflicts',
      () {
    const key = AppConstants.keyPlaylists;
    final base = jsonEncode([
      {
        'id': 'p1',
        'name': 'Main',
        'activeConnections': 1,
        'lastWorkingServer': 'a',
      },
    ]);
    final ours = jsonEncode([
      {
        'id': 'p1',
        'name': 'Living room',
        'activeConnections': 2,
        'lastWorkingServer': 'b',
      },
    ]);
    final theirs = jsonEncode([
      {
        'id': 'p1',
        'name': 'Main',
        'activeConnections': 3,
        'lastWorkingServer': 'c',
      },
    ]);
    final normalizedBase = normalizeSyncedValue(key, base);
    final normalizedOurs = normalizeSyncedValue(key, ours);
    final normalizedTheirs = normalizeSyncedValue(key, theirs);
    final result = merge(
      {key: normalizedBase},
      {key: normalizedOurs},
      {key: normalizedTheirs},
    );
    final merged = jsonDecode(result.values[key]! as String) as List;
    expect(merged.single['name'], 'Living room');
    expect(merged.single.containsKey('activeConnections'), isFalse);
    expect(result.conflicts, isEmpty);
    final restored = jsonDecode(
        restoreLocalPlaylistRuntime(result.values[key], ours) as String) as List;
    expect(restored.single['name'], 'Living room');
    expect(restored.single['activeConnections'], 2);
    expect(restored.single['lastWorkingServer'], 'b');
  });
}
