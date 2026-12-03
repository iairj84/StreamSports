import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/station.dart';
import 'package:nox_iptv/screens/settings/station_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/tv_theme.dart';

Channel _channel(String playlist, String rawId, String name) => Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: name,
      group: 'Sports',
      url: 'https://example.invalid/$rawId',
    );

StationMember _member(Channel channel) =>
    StationMember(playlistId: channel.playlistId, rawId: channel.rawId);

/// Only the surface the screen reads is real: the catalogue is this test's.
class _Playlist extends PlaylistManager {
  _Playlist(super.storage, super.db, this.catalogue);

  final List<Channel> catalogue;

  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      category == 'tv' ? List<Channel>.unmodifiable(catalogue) : const [];

  @override
  List<Channel> mergedChannels({String? groupTitle, required String category}) =>
      category == 'tv' ? catalogue : const [];

  @override
  Channel? resolveChannelLink(ChannelLink link) => catalogue
      .where(
          (c) => c.playlistId == link.playlistId && c.rawId == link.rawId)
      .firstOrNull;

  @override
  bool isPlaylistEnabled(String id) => true;

  @override
  String playlistNameFor(String playlistId) =>
      playlistId == 'a' ? 'Provider A' : 'Provider B';
}

void main() {
  late StorageService storage;
  late AppPreferences prefs;
  late EpgService guide;
  late List<Channel> catalogue;
  late _Playlist playlist;

  final espn = _channel('a', 'espn', 'ESPN');
  final espnStar = _channel('b', 'espn_star', 'ESPN *');
  final boxing = _channel('a', 'boxing', 'Boxing');
  final boxingHd = _channel('b', 'boxing_hd', 'Boxing HD');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    guide = EpgService(storage);
    catalogue = [espn, espnStar, boxing, boxingHd];
  });

  tearDown(() {
    playlist.dispose();
    prefs.dispose();
    guide.dispose();
  });

  Future<void> open(WidgetTester tester, Size size) async {
    playlist = _Playlist(storage, CatalogDatabase(), catalogue);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider<StorageService>.value(value: storage),
      ChangeNotifierProvider<AppPreferences>.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider<EpgService>.value(value: guide),
    ], child: MaterialApp(
        theme: buildAppTheme(prefs.palette), home: const StationScreen())));
    await tester.pumpAndSettle();
  }

  /// The state a viewer can be in after using the screen: one station, one feed
  /// split off it, and one dismissed station with nothing left to hang a row on.
  Future<void> seedSplitAndDismissed() async {
    await storage.setStations([
      Station(id: 'parent', members: [_member(espn), _member(espnStar)],
          manual: true),
      Station(
          id: 'manual:b::espn2',
          members: [_member(_channel('b', 'espn2', 'ESPN2'))],
          manual: true,
          splitFrom: 'parent'),
      Station(
          id: 'manual:a::boxing',
          members: [_member(boxing)],
          manual: true,
          splitFrom: 'gone'),
      Station(
          id: 'manual:b::boxing_hd',
          members: [_member(boxingHd)],
          manual: true,
          splitFrom: 'gone'),
    ]);
    catalogue.add(_channel('b', 'espn2', 'ESPN2'));
  }

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(844, 390),
    const Size(1280, 720)
  ]) {
    testWidgets('stations screen fits $size', (tester) async {
      await seedSplitAndDismissed();
      await open(tester, size);

      expect(find.text('ESPN'), findsWidgets);
      // The list is lazy, so on a short screen the later rows may not exist yet:
      // what this asserts per size is that the screen builds and never overflows.
      expect(find.text('Put back together'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a huge station list builds only what is on screen',
      (tester) async {
    catalogue
      ..clear()
      ..addAll([
        for (var i = 0; i < 2500; i++) ...[
          _channel('a', 'live_$i', 'Channel $i'),
          _channel('b', 'live_$i', 'Channel $i HD'),
        ],
      ]);
    await open(tester, const Size(390, 844));
    expect(find.text('Split'), findsWidgets);
    expect(find.text('Split').evaluate().length, lessThan(40),
        reason: 'building every station at once is what hung the app');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a split can be put back together', (tester) async {
    catalogue.removeWhere((channel) => channel.name.startsWith('Boxing'));
    await open(tester, const Size(390, 844));
    expect(find.text('Split'), findsNWidgets(2));

    await tester.tap(find.text('Split').first);
    await tester.pumpAndSettle();
    expect(find.text('Split apart'), findsOneWidget);
    expect(find.text('Put back together'), findsOneWidget);

    await tester.tap(find.text('Put back together'));
    await tester.pumpAndSettle();
    expect(find.text('Split'), findsNWidgets(2));
    expect(find.text('Split apart'), findsNothing);
    expect(storage.getStations().single.members, hasLength(2));
  });

  testWidgets('a dismissed station can be put back together', (tester) async {
    catalogue.removeWhere((channel) => channel.name.startsWith('Boxing'));
    catalogue.add(_channel('c', 'espn_three', 'ESPN'));
    await storage.setStations([
      Station(
          id: 'three',
          members: [
            _member(espn),
            _member(espnStar),
            _member(_channel('c', 'espn_three', 'ESPN')),
          ],
          manual: true),
    ]);
    await open(tester, const Size(390, 844));
    expect(find.text('Split'), findsNWidgets(3));

    await tester.tap(find.text('Not the same channel'));
    await tester.pumpAndSettle();
    expect(find.text('Split apart'), findsOneWidget);
    expect(find.text('Put back together'), findsOneWidget);

    await tester.tap(find.text('Put back together'));
    await tester.pumpAndSettle();
    expect(find.text('Split'), findsNWidgets(3));
    expect(find.text('Split apart'), findsNothing);
    expect(storage.getStations().single.members, hasLength(3));
  });
}
