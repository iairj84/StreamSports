import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/station.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/station_preference.dart';
import 'package:nox_iptv/utils/station_rows.dart';

Channel _channel(String playlist, String rawId, String name,
        {String group = 'Sports', String? epgId}) =>
    Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: name,
      group: group,
      url: 'https://example.invalid/$rawId',
      epgIdOverride: epgId,
    );

List<String> _ids(Iterable<Channel> channels) => [
      for (final channel in channels) channel.id,
    ];

/// A manager whose merged catalogue is this test's — the same one place a
/// harness supplies channels, so seeding, collapse and splitting all run for
/// real instead of being stubbed out.
class _Guide extends PlaylistManager {
  _Guide(super.storage, super.db, this.catalogue);

  final List<Channel> catalogue;

  @override
  List<Channel> mergedChannels({String? groupTitle, required String category}) =>
      category == 'tv'
          ? [
              for (final channel in catalogue)
                if (groupTitle == null || channel.group == groupTitle) channel,
            ]
          : const <Channel>[];

  @override
  bool isPlaylistEnabled(String playlistId) => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The same service from two providers: the same name, distinct guide ids.
  final a = _channel('a', 'espn', 'ESPN', epgId: 'espn-a');
  final b = _channel('b', 'espn', 'ESPN', epgId: 'espn-b');
  final solo = _channel('a', 'solo', 'Solo Channel');

  group('StationPreference.rowFor', () {
    test('an explicit pick outranks coverage and playlist order', () {
      final row = StationPreference.rowFor(
        members: [a, b],
        preferred: const StationMember(playlistId: 'b', rawId: 'espn'),
        preferredPlaylistId: 'a',
        hasPrograms: (_) => true,
      );
      expect(row!.id, 'b::espn');
    });

    test('the preferred playlist leads only when the guide has data for it', () {
      final row = StationPreference.rowFor(
        members: [a, b],
        preferredPlaylistId: 'a',
        hasPrograms: (id) => id == 'espn-b',
      );
      expect(row!.id, 'b::espn',
          reason: 'a preferred feed with no guide data draws a blank row');
    });

    test('any member with data wins when the preferred playlist has none', () {
      final roll = _channel('c', 'roll', 'ESPN', epgId: 'roll-tv');
      final row = StationPreference.rowFor(
        members: [a, roll],
        preferredPlaylistId: 'a',
        hasPrograms: (id) => id == 'roll-tv',
      );
      expect(row!.id, 'c::roll');
    });

    test('with no data anywhere the preferred playlist still leads', () {
      final row = StationPreference.rowFor(
        members: [a, b],
        preferredPlaylistId: 'b',
        hasPrograms: (_) => false,
      );
      expect(row!.id, 'b::espn');
    });

    test('stored order is the last word', () {
      final row = StationPreference.rowFor(
        members: [a, b],
        hasPrograms: (_) => false,
      );
      expect(row!.id, 'a::espn');
    });
  });

  group('collapseStationRows', () {
    test('one row per station, where the chosen member sits', () {
      final first = _channel('a', 'espn', 'ESPN', group: 'A sports');
      final other = _channel('b', 'espn', 'ESPN', group: 'B sports');
      final rows = collapseStationRows(
        merged: [solo, other, first],
        stationOfChannel: {'a::espn': 's1', 'b::espn': 's1'},
        rowChannelOfStation: {'s1': 'a::espn'},
      );
      expect(_ids(rows), ['a::solo', 'a::espn']);
    });

    test('a chosen member the filter removed leaves a sibling holding the row',
        () {
      final rows = collapseStationRows(
        merged: [b],
        stationOfChannel: {'a::espn': 's1', 'b::espn': 's1'},
        rowChannelOfStation: {'s1': 'a::espn'},
      );
      expect(_ids(rows), ['b::espn']);
    });

    test('a station with one member present is left alone', () {
      final rows = collapseStationRows(
        merged: [a, solo],
        stationOfChannel: {'a::espn': 's1', 'b::espn': 's1'},
        rowChannelOfStation: {'s1': 'b::espn'},
      );
      expect(_ids(rows), ['a::espn', 'a::solo']);
    });

    test('no stations means no work', () {
      final rows = collapseStationRows(
        merged: [a, solo],
        stationOfChannel: const {},
        rowChannelOfStation: const {},
      );
      expect(_ids(rows), ['a::espn', 'a::solo']);
    });
  });

  group('the merged guide', () {
    late StorageService storage;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storage = StorageService();
      await storage.init();
    });

    test('lists a station once and says how many feeds it stands for', () {
      final playlist = _Guide(storage, CatalogDatabase(), [a, b, solo]);

      final guide = playlist.visibleChannels(category: 'tv');

      expect(_ids(guide), ['a::espn', 'a::solo']);
      expect(playlist.feedCountFor(guide.first), 2);
      expect(playlist.feedCountFor(guide.last), 1);
      // The member that is not the row still resolves to the row, which is what
      // lets resume and history land on the station.
      expect(playlist.stationRowForChannelId('b::espn')!.id, 'a::espn');
      playlist.dispose();
    });

    test('follows the feed the guide has data for', () {
      final alt = _channel('b', 'espn-alt', 'ESPN', epgId: 'espn-alt');
      final playlist = _Guide(storage, CatalogDatabase(), [a, alt]);
      playlist.bindStationCoverage(
        hasPrograms: (id) => id == 'espn-alt',
        revision: () => 1,
      );

      expect(_ids(playlist.visibleChannels(category: 'tv')), ['b::espn-alt']);
      playlist.dispose();
    });

    test('a group filter that hides the row keeps the station visible', () {
      final other = _channel('b', 'espn', 'ESPN', group: 'B sports');
      final playlist = _Guide(storage, CatalogDatabase(), [a, other]);

      expect(_ids(playlist.visibleChannels(groupTitle: 'B sports', category: 'tv')),
          ['b::espn']);
      playlist.dispose();
    });

    test('starring the row stars every feed; clearing it clears them all',
        () async {
      final playlist = _Guide(storage, CatalogDatabase(), [a, b]);
      final row = playlist.visibleChannels(category: 'tv').single;

      await playlist.toggleFavorite(row);
      expect(playlist.isChannelFavorited('a::espn'), isTrue);
      expect(playlist.isChannelFavorited('b::espn'), isTrue);
      expect(row.isFavorite, isTrue);

      await playlist.toggleFavorite(row);
      expect(playlist.isChannelFavorited('a::espn'), isFalse);
      expect(playlist.isChannelFavorited('b::espn'), isFalse);
      expect(row.isFavorite, isFalse);
      playlist.dispose();
    });

    test('splitting the row puts the other feed back as its own row', () async {
      final playlist = _Guide(storage, CatalogDatabase(), [a, b]);
      final row = playlist.visibleChannels(category: 'tv').single;

      await playlist.splitStation(row);

      expect(_ids(playlist.visibleChannels(category: 'tv')),
          ['a::espn', 'b::espn']);
      playlist.dispose();
    });

    test('the pre-collapse list still carries every feed', () {
      final playlist = _Guide(storage, CatalogDatabase(), [a, b]);
      expect(_ids(playlist.mergedChannels(category: 'tv')), ['a::espn', 'b::espn']);
      playlist.dispose();
    });
  });
}
