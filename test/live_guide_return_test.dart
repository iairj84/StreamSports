import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A column of compiled categories whose own rows carry no channels, while the
/// playing channel is filed under a category the column does not list. A
/// merged column relabels rows that way, so the category it re-derives for a
/// playing channel can resolve to nothing.
class ReturnGuidePlaylist extends PlaylistManager {
  ReturnGuidePlaylist(StorageService storage) : super(storage, CatalogDatabase());

  int revision = 1;

  @override
  int get liveRevision => revision;

  final game = Channel(
      id: 'p::cfb',
      rawId: 'cfb',
      playlistId: 'p',
      name: 'CFB game',
      group: 'US| CFB (RANKED)',
      url: 'https://example.test/cfb');

  @override
  bool get hasLiveChannels => true;

  @override
  List<Channel> get channels => [game];

  @override
  List<M3uGroup> get tvGroups => const [];

  @override
  List<M3uGroup> liveTvColumnGroups() => [
        M3uGroup(title: 'US| FOOTBALL', playlistId: 'p', channels: const []),
        M3uGroup(title: 'US| NEWS', playlistId: 'p', channels: const []),
      ];

  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      [
        if ((playlistId == null || playlistId == game.playlistId) &&
            (groupTitle == null || groupTitle == game.group))
          game
      ];
}

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
  });

  testWidgets(
      'returning from fullscreen lands on the playing channel, not a blank category',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: false,
    });
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.guideViewMode = 'timeline';
    final playlist = ReturnGuidePlaylist(storage);
    final playback = PlaybackService(storage, playlist);
    final epg = EpgService(storage);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider.value(value: storage),
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider.value(value: playback),
      ChangeNotifierProvider<EpgService>.value(value: epg),
    ], child: const MaterialApp(home: TvHomeScreen())));
    await tester.pumpAndSettle();
    // Drain the one-off launch-update delay/timeout in virtual test time.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 16));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      playback.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });

    final guide = find
        .byWidgetPredicate((w) => w.runtimeType.toString() == '_TimelineGuide');
    List<String> listed() =>
        ((tester.widget(guide) as dynamic).channels as List<Channel>)
            .map((c) => c.id)
            .toList();

    // Precondition: with no explicit selection the guide derives a row from the
    // column, and the first such row carries no channels.
    expect(listed(), isEmpty);

    // Leave a stream whose category the column does not list. `didPopNext`
    // drops the browsed category and re-derives the guide's list from the
    // playing channel, which lands on that empty row.
    playback.currentChannel = playlist.game;
    playback.claimFullscreen('test');
    (tester.state(find.byType(TvHomeScreen)) as dynamic).didPopNext();
    await tester.pumpAndSettle();

    expect(listed(), ['p::cfb'],
        reason: 'The return must land on the playing channel, not a blank '
            'category that stays blank until the category is re-picked');
    expect(find.text('No channels found.'), findsNothing);
    playback.releaseFullscreen('test');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
