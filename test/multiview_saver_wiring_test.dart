import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/screens/multiview_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/multiview_session.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playback_timeline.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'multiview_session_test.dart' show FakeController, profile;

Channel tv(int i, String name) => Channel(
    id: 'p::$i',
    rawId: '$i',
    playlistId: 'p',
    name: name,
    originalName: name,
    group: 'News',
    url: 'https://example.test/live/$i.ts');

class _TestVideoPlatform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int playerId) => const SizedBox.shrink();
}

class _ProbeController extends FakeController {
  _ProbeController(super.id, super.log, this.textureId, {super.fail});
  @override
  final int textureId;
}

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage, this.rows, this.light)
      : super(storage, CatalogDatabase());
  final List<Channel> rows;
  final Channel? light;
  @override
  List<Channel> get visibleLiveChannels => rows;
  @override
  List<PlaylistProfile> get profiles => [profile(max: 4)];
  @override
  Future<void> ensureLiveChannelsLoaded() async {}
  @override
  List<Channel> lighterCopyCandidatesFor(Channel channel) =>
      channel.id == 'p::2' && light != null ? [light!] : const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> timelineCalls;
  late List<MethodCall> refreshCalls;
  Map<int, int> dropped = {};
  Map<int, double> sourceFps = {};
  late VideoPlayerPlatform previousPlatform;

  setUp(() {
    previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _TestVideoPlatform();
    timelineCalls = [];
    refreshCalls = [];
    dropped = {};
    sourceFps = {101: 50};
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel,
        (call) async {
      timelineCalls.add(call);
      if (call.method == 'health') {
        final id = (call.arguments as Map)['playerId'] as int;
        dropped[id] = (dropped[id] ?? 0) + 150;
        return {
          'videoWidth': 1920,
          'videoHeight': 1080,
          'bufferedMs': 5000,
          'droppedFrames': dropped[id],
          'skippedFrames': 0,
          'queuedFrames': 0,
          'videoFrameRate': 50.0,
          'sourceFps': sourceFps[id] ?? 0.0,
          'thinned': 0,
        };
      }
      if (call.method == 'setFrameThinning') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.nox.nox_iptv/multiview_tiles'), (call) async {
      refreshCalls.add(call);
      if (call.method == 'matchRefresh') return true;
      if (call.method == 'nextIsTile') return false;
      return null;
    });
  });

  tearDown(() {
    VideoPlayerPlatform.instance = previousPlatform;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.nox.nox_iptv/multiview_tiles'), null);
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        null);
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }

  Future<
      ({
        StorageService storage,
        AppPreferences prefs,
        _Playlist playlist,
        PlaybackService playback,
        MultiviewSession session
      })> start(
    WidgetTester tester, {
    required String mode,
    Channel? light,
    bool failLight = false,
  }) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'multiview_layout': 'grid',
      'multiview_frame_saver': mode,
    });
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    final rows = [
      tv(1, 'News FHD'),
      tv(2, 'News FHD'),
      tv(3, 'News FHD'),
      tv(4, 'News FHD'),
    ];
    final playlist = _Playlist(storage, rows, light);
    final playback = PlaybackService(storage, playlist);
    final session = MultiviewSession(
        configure: (_) async {},
        configureGrid: (_, __) async {},
        createController: (c) => _ProbeController(c.rawId, [],
            100 + int.parse(c.rawId),
            fail: failLight && c.rawId == '9'));
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider.value(value: EpgService(storage))
        ],
        child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: MultiviewScreen(session: session))));
    await settle(tester);
    for (var i = 0; i < 4; i++) {
      await session.assign(i, rows[i]);
    }
    await settle(tester);
    return (
      storage: storage,
      prefs: prefs,
      playlist: playlist,
      playback: playback,
      session: session
    );
  }

  Future<void> finish(
      WidgetTester tester,
      ({
        StorageService storage,
        AppPreferences prefs,
        _Playlist playlist,
        PlaybackService playback,
        MultiviewSession session
      }) app) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    app.playback.dispose();
    app.playlist.dispose();
    app.prefs.dispose();
  }

  testWidgets(
      'always thins silent tiles only, matches TV refresh and resets on exit',
      (tester) async {
    final app = await start(tester, mode: 'always');
    final thinning = <int, Map<Object?, Object?>>{};
    for (final call
        in timelineCalls.where((c) => c.method == 'setFrameThinning')) {
      final args = call.arguments as Map;
      thinning[args['playerId'] as int] = Map<Object?, Object?>.from(args);
    }
    expect(thinning[101]?['on'], isFalse);
    expect(thinning[101]?['strong'], isFalse);
    for (final id in [102, 103, 104]) {
      expect(thinning[id]?['on'], isTrue, reason: 'tile id $id');
      expect(thinning[id]?['strong'], isTrue, reason: 'tile id $id');
    }

    refreshCalls.clear();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(
        refreshCalls
            .where((c) => c.method == 'matchRefresh')
            .map((c) => (c.arguments as Map)['fps']),
        contains(50.0));

    // Switch sound to the formerly silent tile: it stops being thinned and
    // its now-unthinned 60 fps source switches the TV to the 60 Hz family.
    sourceFps[102] = 60;
    await app.session.selectAudio(1);
    await settle(tester);
    final afterSwitch = <int, Map<Object?, Object?>>{};
    for (final call
        in timelineCalls.where((c) => c.method == 'setFrameThinning')) {
      final args = call.arguments as Map;
      afterSwitch[args['playerId'] as int] =
          Map<Object?, Object?>.from(args);
    }
    expect(afterSwitch[102]?['on'], isFalse);
    expect(afterSwitch[101]?['on'], isTrue);
    expect(afterSwitch[101]?['strong'], isTrue);
    refreshCalls.clear();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(
        refreshCalls
            .where((c) => c.method == 'matchRefresh')
            .map((c) => (c.arguments as Map)['fps']),
        contains(60.0));

    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(refreshCalls.where((c) => c.method == 'resetRefresh'), isNotEmpty);
    app.playback.dispose();
    app.playlist.dispose();
    app.prefs.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('auto engages the saver then swaps one silent tile to a lighter copy',
      (tester) async {
    final light = tv(9, 'News SD');
    final app = await start(tester, mode: 'auto', light: light);
    // First sample only establishes decoder baselines; second sees >=100
    // dropped frames with a full buffer and engages the frame saver.
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }
    expect(find.textContaining('Frame saver on'), findsOneWidget);
    var thinning = <int, Map<Object?, Object?>>{};
    for (final call
        in timelineCalls.where((c) => c.method == 'setFrameThinning')) {
      final args = call.arguments as Map;
      thinning[args['playerId'] as int] = Map<Object?, Object?>.from(args);
    }
    expect(thinning[101]?['on'], isFalse);
    expect(thinning[102]?['on'], isTrue);
    expect(thinning[102]?['strong'], isTrue);
    expect(app.session.cells[1].channel!.id, 'p::2');

    // Third sample is the debounce; fourth keeps the overload going and tile 2
    // gets the known lighter copy. The active tile is never swapped.
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }
    expect(app.session.cells[1].channel!.id, 'p::9');
    expect(app.session.cells[0].channel!.id, 'p::1');
    expect(find.textContaining('Screen 2 now plays a lighter copy: News SD'),
        findsOneWidget);
    // The replacement silent tile is thinned under the engaged saver.
    thinning = {};
    for (final call
        in timelineCalls.where((c) => c.method == 'setFrameThinning')) {
      final args = call.arguments as Map;
      thinning[args['playerId'] as int] = Map<Object?, Object?>.from(args);
    }
    expect(thinning[109]?['on'], isTrue);
    expect(thinning[109]?['strong'], isTrue);
    await finish(tester, app);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed lighter copy restores the original tile and says so',
      (tester) async {
    final light = tv(9, 'News SD');
    final app =
        await start(tester, mode: 'auto', light: light, failLight: true);
    // Two samples engage the saver; two more request the copy, fail, roll back.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }
    expect(app.session.cells[1].channel!.id, 'p::2');
    expect(app.session.cells[1].error, isNull);
    expect(
        (app.session.cells[1].controller as _ProbeController).textureId, 102);
    expect(find.textContaining('could not open a lighter copy'), findsOneWidget);
    expect(find.textContaining('now plays a lighter copy'), findsNothing);
    expect(find.textContaining('still on News FHD'), findsOneWidget);
    await finish(tester, app);
    expect(tester.takeException(), isNull);
  });
}
