import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/station.dart';
import 'package:nox_iptv/utils/station_seeding.dart';

Channel _channel(String playlist, String rawId, String name) => Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: name,
      group: 'Sports',
      url: 'https://example.invalid/$rawId',
    );

StationMember _member(String playlist, String rawId) =>
    StationMember(playlistId: playlist, rawId: rawId);

List<String> _namesIn(Station station) => [
      for (final member in station.members) member.channelId,
    ];

String _json(List<Station> stations) =>
    jsonEncode([for (final station in stations) station.toJson()]);

void main() {
  test('provider decoration and a spare feed join one station', () {
    final stations = seedStations(channels: [
      _channel('a', 'espn', 'ESPN'),
      _channel('a', 'espn_star', 'ESPN *'),
      _channel('b', 'espn_tag', 'SPT | ESPN'),
      _channel('b', 'espn_bk', 'ESPN BK'),
    ], existing: const []);

    expect(stations, hasLength(1));
    expect(_namesIn(stations.single), [
      'a::espn',
      'a::espn_star',
      'b::espn_tag',
      'b::espn_bk',
    ]);
    expect(stations.single.manual, isFalse);
    expect(stations.single.preferred, isNull);
  });

  test('a quality variant is the same service, a different service is not', () {
    final same = seedStations(channels: [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn_hd', 'ESPN HD'),
    ], existing: const []);
    expect(same, hasLength(1));
    expect(same.single.members, hasLength(2));

    final different = seedStations(channels: [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn_plus', 'ESPN+'),
    ], existing: const []);
    expect(different, isEmpty);
  });

  test('a channel that merely contains a backup word is not a spare feed', () {
    final stations = seedStations(channels: [
      _channel('a', 'bk', 'BK Racing'),
      _channel('b', 'bk_hd', 'BK Racing HD'),
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn_alt', 'ESPN ALT'),
    ], existing: const []);

    expect(stations, hasLength(2));
    final racing = stations.firstWhere((s) => s.hasMember(_member('a', 'bk')));
    expect(_namesIn(racing), ['a::bk', 'b::bk_hd']);
    final espn = stations.firstWhere((s) => s.hasMember(_member('a', 'espn')));
    expect(_namesIn(espn), ['a::espn', 'b::espn_alt']);
  });

  test('two unmarked copies in one playlist merge with nothing, anywhere', () {
    final stations = seedStations(channels: [
      _channel('a', 'espn_one', 'ESPN'),
      _channel('a', 'espn_two', 'ESPN'),
      _channel('b', 'espn', 'ESPN'),
    ], existing: const []);
    expect(stations, isEmpty);
  });

  test('two marked copies are ambiguous too', () {
    final stations = seedStations(channels: [
      _channel('a', 'espn_star', 'ESPN *'),
      _channel('a', 'espn_bk', 'ESPN BK'),
      _channel('b', 'espn', 'ESPN'),
    ], existing: const []);
    expect(stations, isEmpty);
  });

  test('a blocked pair is never rejoined', () {
    final channels = [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn', 'ESPN'),
    ];
    final blocked = {stationPairKey(_member('a', 'espn'), _member('b', 'espn'))};
    expect(
        seedStations(channels: channels, existing: const [], blockedKeys: blocked),
        isEmpty);
    expect(seedStations(channels: channels, existing: const []), hasLength(1));
  });

  test('a blocked pair refuses the whole group, even through a third copy',
      () {
    final channels = [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn', 'ESPN'),
      _channel('c', 'espn', 'ESPN'),
    ];
    expect(seedStations(channels: channels, existing: const []), hasLength(1),
        reason: 'unblocked, three copies are one service');

    final blocked = {stationPairKey(_member('a', 'espn'), _member('b', 'espn'))};
    expect(
        seedStations(
            channels: channels, existing: const [], blockedKeys: blocked),
        isEmpty,
        reason: 'a third copy cannot resolve which side of a blocked pair it is');

    // A manual singleton takes its member out before grouping, so the blocked
    // member can never be in the same group as the pair's other side.
    final split = Station(
      id: 'mine',
      members: [_member('a', 'espn')],
      manual: true,
      blockedKeys: blocked,
    );
    final stations = seedStations(channels: channels, existing: [split]);
    expect(stations.where((s) => !s.manual), hasLength(1));
    expect(_namesIn(stations.firstWhere((s) => !s.manual)),
        ['b::espn', 'c::espn']);
    for (final station in stations) {
      expect(
          station.hasMember(_member('a', 'espn')) &&
              station.hasMember(_member('b', 'espn')),
          isFalse);
    }
  });

  test('a single channel is never a station', () {
    expect(
        seedStations(channels: [_channel('a', 'espn', 'ESPN')],
            existing: const []),
        isEmpty);
  });

  test('manual stations survive and keep their members out of auto stations',
      () {
    final manual = Station(
      id: 'mine',
      members: [_member('a', 'espn'), _member('b', 'espn')],
      preferred: _member('b', 'espn'),
      manual: true,
      blockedKeys: {stationPairKey(_member('a', 'espn'), _member('b', 'espn'))},
    );

    // Catalogue order is playlist order, so a's channels come first — the same
    // order `visibleLiveChannels` hands the seeder.
    final stations = seedStations(channels: [
      _channel('a', 'espn', 'ESPN'),
      _channel('a', 'espn2', 'ESPN2'),
      _channel('b', 'espn', 'ESPN'),
      _channel('c', 'espn', 'ESPN'),
      _channel('c', 'espn2', 'ESPN2'),
    ], existing: [manual]);

    expect(stations, hasLength(2));
    expect(stations.map((s) => s.id), contains('mine'));
    final auto = stations.firstWhere((s) => s.id != 'mine');
    expect(_namesIn(auto), ['a::espn2', 'c::espn2']);
    final kept = stations.firstWhere((s) => s.id == 'mine');
    expect(kept.manual, isTrue);
    expect(kept.preferred, _member('b', 'espn'));
    expect(kept.blockedKeys, manual.blockedKeys);
  });

  test('a manual station shrinks with the catalogue instead of vanishing', () {
    final manual = Station(
      id: 'mine',
      members: [_member('a', 'espn'), _member('b', 'gone')],
      manual: true,
    );
    final stations = seedStations(
        channels: [_channel('a', 'espn', 'ESPN')], existing: [manual]);
    expect(stations, hasLength(1));
    expect(_namesIn(stations.single), ['a::espn']);

    expect(
        seedStations(
            channels: [_channel('a', 'other', 'Other')], existing: [manual]),
        isEmpty);
  });

  test('reseeding is idempotent and keeps station ids and picks', () {
    final channels = [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn', 'ESPN'),
      _channel('a', 'espn2', 'ESPN2'),
      _channel('b', 'espn2', 'ESPN2'),
    ];
    final first = seedStations(channels: channels, existing: const []);
    expect(first, hasLength(2));

    final picked = [
      for (final station in first)
        Station(
          id: station.id,
          members: station.members,
          preferred: station.members.last,
          blockedKeys: station.blockedKeys,
        ),
    ];
    final second = seedStations(channels: channels, existing: picked);
    expect(_json(second), _json(picked));
    expect(seedStations(channels: channels, existing: second), hasLength(2));
    expect(_json(seedStations(channels: channels, existing: second)), _json(second));
  });

  test('a channel that moved playlists is still one service', () {
    final stations = seedStations(channels: [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'sports_1', 'ESPN'),
    ], existing: const []);
    expect(stations.single.members, hasLength(2));
    expect(stations.single.members.map((m) => m.playlistId), ['a', 'b']);
  });

  test('a big catalogue seeds in one linear-ish pass', () {
    final channels = <Channel>[
      for (var i = 0; i < 2000; i++) ...[
        _channel('a', 'live_$i', 'Channel $i'),
        _channel('b', 'live_$i', 'Channel $i HD'),
      ],
    ];
    final stations = seedStations(channels: channels, existing: const []);
    expect(stations, hasLength(2000));
    expect(stations.fold<int>(0, (sum, s) => sum + s.members.length), 4000);
  });
}
