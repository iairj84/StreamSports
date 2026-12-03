import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/station.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';

Channel _channel(String playlist, String rawId, String name) => Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: name,
      group: 'Sports',
      url: 'https://example.invalid/$rawId',
    );

/// A manager whose catalogue is a list this test owns — only the surface
/// stations and links read is overridden.
class _Playlist extends PlaylistManager {
  _Playlist(super.storage, super.db, this.catalogue);

  final List<Channel> catalogue;
  final links = <String, ChannelLink>{};
  final disabled = <String>{};

  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      playlistId == null
          ? (category == 'tv' ? catalogue : const <Channel>[])
          : [
              for (final channel in catalogue)
                if (channel.playlistId == playlistId) channel,
            ];

  /// Seeding reads the merged list before stations collapse.
  @override
  List<Channel> mergedChannels({String? groupTitle, required String category}) =>
      category == 'tv' ? catalogue : const <Channel>[];

  @override
  ChannelLink? channelLinkFor(Channel channel) => links[channel.rawId];

  @override
  Channel? resolveChannelLink(ChannelLink link) => catalogue
      .where((c) =>
          c.playlistId == link.playlistId && c.rawId == link.rawId)
      .firstOrNull;

  @override
  bool isPlaylistEnabled(String playlistId) => !disabled.contains(playlistId);
}

List<String> _idsIn(Iterable<Channel> channels) => [
      for (final channel in channels) channel.id,
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storage;
  late List<Channel> catalogue;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    catalogue = [
      _channel('a', 'espn', 'ESPN'),
      _channel('b', 'espn', 'ESPN'),
      _channel('b', 'espn2', 'ESPN2'),
      _channel('a', 'solo', 'Solo Channel'),
    ];
  });

  _Playlist build() => _Playlist(storage, CatalogDatabase(), catalogue);

  test('stations seed from the merged catalogue on first read', () async {
    final playlist = build();
    final stations = playlist.stations;

    expect(stations, hasLength(1));
    expect(stations.single.members.map((m) => m.channelId),
        ['a::espn', 'b::espn']);
    expect(playlist.stationForChannel(catalogue.first), stations.single);
    expect(playlist.stationForChannel(catalogue.last), isNull);
    expect(_idsIn(playlist.membersForChannelId('b::espn')), ['a::espn', 'b::espn']);

    await playlist.stationsWritten;
    // Automatic stations are pure functions of the catalogue: storing thousands
    // of them cost a large JSON write for nothing.
    expect(storage.getStations(), isEmpty);
    playlist.dispose();
  });

  test('split separates the pair and survives a reseed', () async {
    final playlist = build();
    playlist.stations;
    await playlist.splitStation(catalogue.first);

    expect(playlist.stationForChannel(catalogue.first)!.members, hasLength(1));
    expect(playlist.stationForChannel(catalogue[1])!.members, hasLength(1));
    await playlist.stationsWritten;
    playlist.dispose();

    final second = build();
    expect(second.stations.where((s) => !s.manual), isEmpty);
    expect(second.failoverTargetsFor(catalogue.first), isEmpty,
        reason: 'a deliberate split means these are not the same channel');
    second.dispose();
  });

  test('dismiss separates every member and survives a reseed', () async {
    final playlist = build();
    await playlist.dismissStation(playlist.stations.single);
    await playlist.stationsWritten;
    expect(playlist.stations, hasLength(2));
    expect(playlist.stations.every((s) => s.members.length == 1), isTrue);

    final second = build();
    expect(second.stations.where((s) => !s.manual), isEmpty);
    second.dispose();
    playlist.dispose();
  });

  test('a deliberate link is tried before the station members', () async {
    final playlist = build();
    // ESPN on a -> a different channel on b, not the station sibling.
    playlist.links['espn'] = (playlistId: 'b', rawId: 'espn2');

    expect(_idsIn(playlist.failoverTargetsFor(catalogue.first)),
        ['b::espn2', 'b::espn']);
    playlist.dispose();
  });

  test('a link to a station sibling appears once', () async {
    final playlist = build();
    playlist.links['espn'] = (playlistId: 'b', rawId: 'espn');

    expect(_idsIn(playlist.failoverTargetsFor(catalogue.first)), ['b::espn']);
    playlist.dispose();
  });

  test('a target nobody may play is not a target', () async {
    final playlist = build();
    playlist.links['espn'] = (playlistId: 'b', rawId: 'espn2');
    playlist.disabled.add('b');

    expect(playlist.failoverTargetsFor(catalogue.first), isEmpty);
    playlist.dispose();
  });

  test('reseeding writes nothing new', () async {
    final first = build();
    first.stations;
    await first.stationsWritten;
    final before = storage.getStations();
    first.dispose();

    final second = build();
    second.stations;
    await second.stationsWritten;
    expect(storage.getStations().map((s) => s.id), before.map((s) => s.id));
    expect(
        storage
            .getStations()
            .expand((s) => s.members)
            .map((m) => m.channelId),
        before.expand((s) => s.members).map((m) => m.channelId));
    second.dispose();
  });

  test('a station member is resolved, not invented, when its channel is gone',
      () async {
    final playlist = build();
    catalogue.removeWhere((c) => c.id == 'b::espn');

    expect(playlist.stations, isEmpty);
    expect(playlist.stationForChannel(catalogue.first), isNull);
    playlist.dispose();
  });

  test('a manual station that lost a member shrinks instead of vanishing',
      () async {
    final playlist = build();
    await playlist.splitStation(catalogue[1]);
    catalogue.removeWhere((c) => c.id == 'b::espn');
    await playlist.stationsWritten;

    final stations = playlist.stations;
    expect(stations.every((s) => s.members.length == 1), isTrue);
    expect(stations.map((s) => s.id), contains('manual:a::espn'));
    playlist.dispose();
  });

  test('Station keeps a stable id across a reseed', () async {
    final playlist = build();
    final id = playlist.stations.single.id;
    playlist.stations;
    expect(playlist.stations.single.id, id);
    expect(Station.fromJson(playlist.stations.single.toJson())!.id, id);
    playlist.dispose();
  });
}
