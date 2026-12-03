import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_hdr/video_player_hdr.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/tv_theme.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playback_health.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/widgets/player_connection_status.dart';

class TestStorage extends StorageService {
  @override
  Future<void> writeCacheFile(String filename, String content) async {}
}

class TestPlaylist extends PlaylistManager {
  TestPlaylist(StorageService storage) : super(storage, CatalogDatabase());
  final catalogue = <Channel>[];
  @override
  bool isPlaylistEnabled(String id) => true;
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
}

class FakePlayer extends VideoPlayerHdrController {
  FakePlayer(this.name, this.log)
      : super.networkUrl(Uri.parse('https://example.invalid/$name'));
  final String name;
  final List<String> log;
  final ready = Completer<void>();
  Completer<void>? release;
  int plays = 0;
  bool failRelease = false;
  Object? initializeFailure;
  @override
  Future<void> initialize(
      {VideoViewType viewType = VideoViewType.textureView}) async {
    log.add('$name.initialize');
    final failure = initializeFailure;
    if (failure != null) throw failure;
    await ready.future;
    value = value.copyWith(isInitialized: true, size: const Size(1920, 1080));
  }

  @override
  Future<void> setVolume(double volume) async {
    value = value.copyWith(volume: volume);
  }

  @override
  Future<void> play() async {
    plays++;
    log.add('$name.play');
    value = value.copyWith(isPlaying: true);
  }

  // Controlled fake: no platform handle is created or released.
  @override
  // ignore: must_call_super
  Future<void> dispose() async {
    log.add('$name.dispose');
    if (failRelease) throw StateError('release failed');
    await release?.future;
  }
}

class TestPlayback extends PlaybackService {
  TestPlayback(super.storage, super.playlistManager, this.log);
  final List<String> log;
  final created = <FakePlayer>[];
  final failing = <String, Object>{};
  @override
  FakePlayer createController(Channel channel, {String? url}) {
    final c = FakePlayer(channel.rawId, log);
    final failure = failing[channel.rawId];
    if (failure != null) c.initializeFailure = failure;
    created.add(c);
    return c;
  }
}

Channel channel(String id) => chan('p', id, id);

Channel chan(String playlistId, String rawId, String name) => Channel(
    id: '$playlistId::$rawId',
    rawId: rawId,
    playlistId: playlistId,
    name: name,
    group: 'TV',
    url: 'https://example.invalid/$rawId');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestStorage storage;
  late TestPlaylist playlist;
  late TestPlayback playback;
  late List<String> log;
  setUpAll(() async {
    const dir = String.fromEnvironment('LAYOUT_FONT_DIR');
    if (dir.isNotEmpty) {
      for (final entry in {
        'Roboto': 'Roboto-Regular.ttf',
        'MaterialIcons': 'MaterialIcons-Regular.otf'
      }.entries) {
        await (FontLoader(entry.key)
              ..addFont(File('$dir/${entry.value}')
                  .readAsBytes()
                  .then((b) => ByteData.sublistView(b))))
            .load();
      }
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    // The tune path configures the native live buffer per player. Answer
    // immediately so tunes complete on pumped fake time instead of parking
    // on (or outliving the test past) the configure call.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('vespertv/live_buffer', (_) async =>
            const StandardMethodCodec().encodeSuccessEnvelope(null));
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = TestStorage();
    await storage.init();
    playlist = TestPlaylist(storage);
    log = [];
    playback = TestPlayback(storage, playlist, log);
  });
  void playerTestWidgets(String description, WidgetTesterCallback callback) {
    testWidgets(description, (tester) async {
      try {
        await callback(tester);
      } finally {
        await playback.stop();
      }
    });
  }

  tearDown(() {
    playback.dispose();
    playlist.dispose();
  });
  Future<void> ready(WidgetTester tester, FakePlayer c) async {
    c.ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    // The tune settles 250 ms after the ready frame; a trailing window
    // guarantees it fires inside this helper instead of after the expects.
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Pump until [task] completes. The tune path parks on frames
  /// ([SchedulerBinding.endOfFrame]) and short fake timers that fixed pumps
  /// can strand between windows: the frame runs, the timer lands past the
  /// pumped window, and a bare await never wakes up. Bounded so a genuine
  /// hang still surfaces instead of stalling the suite.
  Future<void> settleTask(WidgetTester tester, Future<void>? task) async {
    if (task == null) return;
    var done = false;
    unawaited(Future(() async {
      try {
        await task;
      } catch (_) {
        // The final await below surfaces the error to the test.
      } finally {
        done = true;
      }
    }));
    for (var i = 0; i < 1200 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await task;
  }

  playerTestWidgets(
      'manual reconnect releases first, delays, and preserves volume',
      (tester) async {
    final old = FakePlayer('old', log);
    old.value = old.value.copyWith(isInitialized: true, volume: .3);
    playback.currentChannel = channel('new');
    playback.controller = old;
    final reconnect = playback.reloadCurrentChannel();
    await tester.pump();
    expect(log, ['old.dispose']);
    expect(playback.created, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    expect(playback.created, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(playback.created, hasLength(1));
    final next = playback.created.single;
    expect(next.value.volume, .3);
    await ready(tester, next);
    await tester.pump(const Duration(seconds: 1));
    await settleTask(tester, reconnect);
    expect(next.plays, 1);
    expect(playback.error, isNull);
    expect(playback.reconnectStatus, isNull);
  });
  playerTestWidgets('failed release cannot open an overlapping connection',
      (tester) async {
    playback.currentChannel = channel('old');
    playback.controller = FakePlayer('old', log)..failRelease = true;
    await settleTask(tester, playback.play(channel('new')));
    expect(playback.created, isEmpty);
    expect(playback.error, contains('previous player could not close'));
    expect(playback.health.value.phase, StreamPhase.failed);
  });
  playerTestWidgets('late old-channel errors cannot overwrite the new channel',
      (tester) async {
    await settleTask(tester, playback.play(channel('a')));
    final a = playback.created.last;
    await settleTask(tester, playback.play(channel('b')));
    final b = playback.created.last;
    a.ready.completeError(StateError('old channel failure'));
    await tester.pump();
    await ready(tester, b);
    expect(playback.currentChannel!.rawId, 'b');
    expect(playback.controller, same(b));
    expect(playback.error, isNull);
    expect(a.plays, 0);
    expect(b.plays, 1);
  });
  playerTestWidgets(
      'rapid selections all wait for the original connection release',
      (tester) async {
    final old = FakePlayer('old', log)..release = Completer<void>();
    playback.currentChannel = channel('old');
    playback.controller = old;
    final first = playback.play(channel('a'));
    await tester.pump();
    final second = playback.play(channel('b'));
    await tester.pump();
    expect(playback.created, isEmpty);
    old.release!.complete();
    await settleTask(tester, first);
    await settleTask(tester, second);
    expect(playback.created, hasLength(1));
    expect(playback.created.single.name, 'b');
    await ready(tester, playback.created.single);
  });
  playerTestWidgets(
      'switching during reconnect backoff cancels the old attempt',
      (tester) async {
    playback.currentChannel = channel('old');
    playback.controller = FakePlayer('old', log);
    final reconnect = playback.reloadCurrentChannel();
    await tester.pump();
    await settleTask(tester, playback.play(channel('new')));
    final next = playback.created.single;
    await ready(tester, next);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    await settleTask(tester, reconnect);
    expect(playback.created, hasLength(1));
    expect(playback.currentChannel!.rawId, 'new');
    expect(playback.error, isNull);
  });
  playerTestWidgets(
      'opening timeout releases the stream and surfaces a real timeout',
      (tester) async {
    await settleTask(tester, playback.play(channel('slow')));
    final slow = playback.created.single;
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(playback.error, contains('[STREAM_OPEN_TIMEOUT]'));
    expect(log, contains('slow.dispose'));
    expect(playback.health.value.phase, StreamPhase.failed);
    expect(playback.controller, isNull);
    slow.ready.complete();
    await tester.pump();
    expect(slow.plays, 0);
  });
  for (final supersede in ['none', 'play', 'stop']) {
    playerTestWidgets(
        'parking a slow preview respects newer $supersede requests',
        (tester) async {
      final released = Completer<void>();
      final old = FakePlayer('old', log)..release = released;
      playback.currentChannel = channel('old');
      playback.controller = old;
      final parking = playback.parkLiveChannel();
      await tester.pump();
      expect(playback.controller, isNull);
      expect(playback.pendingResumeChannel, isNull);
      Future<void>? newer;
      if (supersede == 'play') newer = playback.play(channel('new'));
      if (supersede == 'stop') newer = playback.stop();
      await tester.pump();
      expect(playback.created, isEmpty,
          reason: 'A new decoder must still wait for release');
      released.complete();
      await settleTask(tester, parking);
      await settleTask(tester, newer);
      if (supersede == 'none') {
        expect(playback.pendingResumeChannel?.rawId, 'old');
      } else {
        expect(playback.pendingResumeChannel, isNull,
            reason: 'A late release cannot restore an obsolete hint');
      }
      if (supersede == 'play') {
        expect(playback.currentChannel?.rawId, 'new');
        await ready(tester, playback.created.single);
      }
    });
  }

  playerTestWidgets('stop cancels pending opens without a late error',
      (tester) async {
    await settleTask(tester, playback.play(channel('old')));
    final old = playback.created.single;
    await settleTask(tester, playback.stop());
    old.ready.completeError(StateError('closed'));
    await tester.pump();
    expect(playback.currentChannel, isNull);
    expect(playback.error, isNull);
    expect(playback.health.value.phase, StreamPhase.idle);
  });
  playerTestWidgets(
      'buffer status updates do not rebuild whole-app subscribers',
      (tester) async {
    final c = FakePlayer('a', log);
    c.value = c.value.copyWith(isInitialized: true, isPlaying: true);
    playback.currentChannel = channel('a');
    playback.controller = c;
    var appChanges = 0;
    playback.addListener(() => appChanges++);
    c.value = c.value.copyWith(isBuffering: true, isPlaying: false);
    await tester.pump(const Duration(seconds: 3));
    expect(playback.health.value.phase, StreamPhase.buffering);
    // Elapsed time uses a monotonic clock; the synthetic timer still samples status.
    expect(appChanges, 0);
    c.value = c.value.copyWith(isBuffering: false, isPlaying: true);
    expect(playback.health.value.phase, StreamPhase.playing);
  });

  playerTestWidgets('remote recovery actions override fullscreen shortcuts',
      (tester) async {
    final focus = FocusNode();
    var retries = 0, infos = 0, hijacked = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CallbackShortcuts(
                bindings: {
          const SingleActivator(LogicalKeyboardKey.enter): () => hijacked++
        },
                child: PlayerStatusCard(
                    health: const StreamHealth(StreamPhase.failed,
                        error: '[HTTP 503]'),
                    switchFocusNode: focus,
                    onRetry: () => retries++,
                    onInfo: () => infos++)))));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(retries, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(infos, 1);
    expect(hijacked, 0);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  for (final size in [
    const Size(256, 144),
    const Size(257, 144),
    const Size(390, 219),
    const Size(844, 390),
    const Size(1280, 720)
  ]) {
    playerTestWidgets('connection feedback fits ${size.width}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final states = [
        const StreamHealth(StreamPhase.connecting, seconds: 12),
        const StreamHealth(StreamPhase.buffering, seconds: 4),
        const StreamHealth(StreamPhase.recovering, attempt: 2, retrySeconds: 6),
        const StreamHealth(StreamPhase.failed, error: '[HTTP 403 Forbidden]'),
        const StreamHealth(StreamPhase.recovering, attempt: 1, refilling: true),
        const StreamHealth(StreamPhase.buffering, seconds: 10, refilling: true),
      ];
      for (var i = 0; i < states.length; i++) {
        final key = GlobalKey();
        var retries = 0;
        await tester.pumpWidget(MaterialApp(
            theme: buildAppTheme(AppConstants.cyberpunkPalettes.first),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(size.width == 257 ? 1.5 : 1)),
                child: child!),
            home: Scaffold(
                body: RepaintBoundary(
                    key: key,
                    child: ColoredBox(
                        color: const Color(0xFF1D2832),
                        child: PlayerStatusCard(
                            health: states[i],
                            onRetry: () => retries++,
                            onInfo: () {}))))));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        if (i == 3) {
          await tester.tap(find.text('Retry'));
          expect(retries, 1);
          await tester.pump(const Duration(milliseconds: 300));
        }
        if (const bool.fromEnvironment('CAPTURE_LAYOUT')) {
          await tester.runAsync(() async {
            final image = await (key.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
            final bytes =
                await image.toByteData(format: ui.ImageByteFormat.png);
            await File('/tmp/iptv-player-status-$i-${size.width.toInt()}.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  playerTestWidgets('a dead feed falls over to the station sibling',
      (tester) async {
    final a = chan('p', 'espn1', 'ESPN');
    final b = chan('q', 'espn2', 'ESPN');
    playlist.catalogue.addAll([a, b]);
    expect(playlist.stations.single.members, hasLength(2));
    playback.failing['espn1'] = StateError('dead feed');

    await settleTask(tester, playback.play(a));
    expect(log.where((entry) => entry.endsWith('.initialize')),
        ['espn1.initialize', 'espn2.initialize']);

    await ready(tester, playback.created.last);
    expect(playback.error, isNull);
    expect(playback.currentChannel?.id, 'q::espn2');
  });

  playerTestWidgets('every feed dead shows the failure once', (tester) async {
    final a = chan('p', 'espn1', 'ESPN');
    final b = chan('q', 'espn2', 'ESPN');
    playlist.catalogue.addAll([a, b]);
    playback.failing['espn1'] = StateError('dead feed');
    playback.failing['espn2'] = StateError('dead feed');

    await settleTask(tester, playback.play(a));
    expect(playback.created, hasLength(2));
    expect(playback.error, contains('dead feed'));
  });

  playerTestWidgets('a decoder failure does not walk to another feed',
      (tester) async {
    final a = chan('p', 'espn1', 'ESPN');
    final b = chan('q', 'espn2', 'ESPN');
    playlist.catalogue.addAll([a, b]);
    playback.failing['espn1'] =
        StateError('MediaCodecVideoRenderer error on 10bit HEVC');

    await settleTask(tester, playback.play(a));
    expect(playback.created, hasLength(1));
    expect(playback.error, isNotNull);
  });
}
