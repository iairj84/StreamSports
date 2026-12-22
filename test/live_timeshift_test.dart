import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_hdr/video_player_hdr.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/live_timeshift.dart';
import 'package:nox_iptv/services/playback_timeline.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/live_rewind.dart';
import 'package:nox_iptv/utils/skip_step.dart';
import 'package:nox_iptv/widgets/player_chrome.dart';

class _Controller extends VideoPlayerHdrController {
  _Controller({Duration duration = const Duration(minutes: 90)})
      : super.networkUrl(Uri.parse('https://example.test/live')) {
    value = VideoPlayerHdrValue(
        duration: duration,
        position: Duration.zero,
        isInitialized: true,
        isPlaying: true,
        size: const Size(1920, 1080),
        volume: .6);
  }
  @override
  int get textureId => 37;
  final seeks = <Duration>[];
  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    value = value.copyWith(position: position);
  }
  @override
  Future<void> play() async {
    value = value.copyWith(isPlaying: true);
  }
  @override
  Future<void> pause() async {
    value = value.copyWith(isPlaying: false);
  }
}

Channel _channel(String rawId) => Channel(
    id: 'p::$rawId',
    rawId: rawId,
    playlistId: 'p',
    name: 'Fixture',
    group: 'Live',
    url: 'https://example.test/live/u/p/$rawId.ts');

PlaybackTimeline _timeline({
  bool timeshift = false,
  int duration = 2000,
}) =>
    PlaybackTimeline.fromMap({
      'seekable': true,
      'live': true,
      'timeshift': timeshift,
      'duration': duration,
      'position': duration,
      'buffered': duration,
      'defaultPosition': duration,
      'windowStart': 100000,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Map<String, Object?> timeshiftAnswer = {'on': true};
  Map<String, Object?>? budgetAnswer;

  setUp(() {
    calls.clear();
    timeshiftAnswer = {'on': true};
    budgetAnswer = null;
    skipSeconds.value = defaultSkipSeconds;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel,
        (call) async {
      calls.add(call);
      switch (call.method) {
        case 'setTimeshift':
          return timeshiftAnswer;
        case 'timeshiftState':
          return {
            'on': true,
            'availableMs': 60000,
            'behindMs': 5000,
            'oldestMs': 100000,
            'newestMs': 160000,
          };
        case 'timeshiftJump':
          return {'on': true, 'behindMs': 15000};
        case 'timeshiftBudget':
          return budgetAnswer;
        case 'snapshot':
          return {
            'seekable': true,
            'live': true,
            'timeshift': true,
            'duration': 2000,
            'position': 2000,
            'buffered': 2000,
            'defaultPosition': 2000,
            'windowStart': 100000,
          };
        case 'seek':
          return true;
        case 'goLive':
          return true;
      }
      return null;
    });
  });

  tearDown(() {
    skipSeconds.value = defaultSkipSeconds;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel, null);
  });

  test('settings default to 30 minutes and 10 seconds and reject bad values',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    expect(storage.getLiveRewindMinutes(), defaultLiveRewindMinutes);
    expect(storage.getSkipSeconds(), defaultSkipSeconds);

    await storage.setLiveRewindMinutes(0);
    expect(storage.getLiveRewindMinutes(), 0);
    await storage.setLiveRewindMinutes(60);
    expect(storage.getLiveRewindMinutes(), 60);
    await storage.setSkipSeconds(15);
    expect(storage.getSkipSeconds(), 15);

    SharedPreferences.setMockInitialValues({
      AppConstants.keyLiveRewindMinutes: 42,
      AppConstants.keySkipSeconds: 7,
    });
    final invalid = StorageService();
    await invalid.init();
    expect(invalid.getLiveRewindMinutes(), defaultLiveRewindMinutes);
    expect(invalid.getSkipSeconds(), defaultSkipSeconds);
  });

  test('only fresh live channels are armed, never VOD or catch-up', () {
    expect(
        shouldArmLiveTimeshift(
            channel: _channel('12345'), live: true, catchUp: false),
        isTrue);
    expect(
        shouldArmLiveTimeshift(
            channel: _channel('12345'), live: true, catchUp: true),
        isFalse);
    expect(
        shouldArmLiveTimeshift(
            channel: _channel('12345'), live: false, catchUp: false),
        isFalse);
    expect(
        shouldArmLiveTimeshift(
            channel: _channel('xt_vod_12345'), live: true, catchUp: false),
        isFalse);
    expect(shouldArmLiveTimeshift(channel: null, live: true, catchUp: false),
        isFalse);
  });

  test('a rolling copy enables the live timeline after one second', () {
    expect(_timeline(timeshift: true, duration: 1000).hasDvr, isTrue);
    expect(_timeline(timeshift: true, duration: 999).hasDvr, isFalse);
    expect(_timeline(timeshift: false, duration: 2000).hasDvr, isFalse);
    expect(_timeline(timeshift: false, duration: 30000).hasDvr, isTrue);
    expect(_timeline(timeshift: true).timeshift, isTrue);
    expect(_timeline(timeshift: false).timeshift, isFalse);
  });

  test('arming sends the player, switch and minutes over the timeline channel',
      () async {
    final controller = _Controller();
    expect(await LiveTimeshift.configure(controller, minutes: 30), isTrue);
    final arm = calls.singleWhere((c) => c.method == 'setTimeshift');
    expect(arm.arguments, {'playerId': 37, 'on': true, 'minutes': 30});
    expect(calls.where((c) => c.method == 'setTimeshift'), hasLength(1));
  });

  test('native refusal, errors and missing support never block playback',
      () async {
    timeshiftAnswer = {'on': false, 'reason': 'not a single stream (HLS)'};
    expect(await LiveTimeshift.configure(_Controller(), minutes: 30), isFalse);

    timeshiftAnswer = {'on': true};
    messenger.setMockMethodCallHandler(
        PlaybackTimelineBridge.channel, (call) async {
      throw PlatformException(code: 'no_player');
    });
    expect(await LiveTimeshift.configure(_Controller(), minutes: 30), isFalse);
    expect(await LiveTimeshift.state(_Controller()), isNull);
    expect(await LiveTimeshift.jump(_Controller(), -10000), isNull);
    expect(await LiveTimeshift.budget(), isNull);
  });

  test('storage budget reads the device cap and recommends a fitting window',
      () async {
    const gb = 1024 * 1024 * 1024;
    budgetAnswer = {
      'memoryOnly': false,
      'capBytes': 4 * gb + 2 * gb ~/ 10,
      'usableBytes': 8 * gb,
      'totalBytes': 16 * gb,
      'reserveBytes': gb,
      'recommendedMinutes': 30,
    };
    final budget = await LiveTimeshift.budget();
    expect(budget, isNotNull);
    expect(budget!.known, isTrue);
    expect(budget.memoryOnly, isFalse);
    expect(budget.capBytes, 4 * gb + 2 * gb ~/ 10);
    expect(budget.usableBytes, 8 * gb);
    expect(budget.reserveBytes, gb);
    expect(budget.recommendedMinutes, 30);
    expect(formatStorageSize(budget.capBytes), '4.2 GB');
    expect(formatStorageSize(budget.usableBytes), '8.0 GB');
    expect(formatStorageSize(120 * 1024 * 1024), '120 MB');
    final call = calls.singleWhere((c) => c.method == 'timeshiftBudget');
    expect(call.arguments, isNull);
  });

  test('storage budget handles memory-only, a full device and bad values',
      () async {
    budgetAnswer = {
      'memoryOnly': true,
      'capBytes': 32 * 1024 * 1024,
      'usableBytes': 100 * 1024 * 1024,
      'totalBytes': 8 * 1024 * 1024 * 1024,
      'reserveBytes': 1024 * 1024 * 1024,
      'recommendedMinutes': 0,
    };
    final short = await LiveTimeshift.budget();
    expect(short?.memoryOnly, isTrue);
    expect(short?.known, isTrue);
    expect(short?.recommendedMinutes, 0);
    budgetAnswer = {
      'memoryOnly': true,
      'capBytes': 32 * 1024 * 1024,
      'usableBytes': 0,
      'totalBytes': 8 * 1024 * 1024 * 1024,
      'reserveBytes': 1024 * 1024 * 1024,
      'recommendedMinutes': 0,
    };
    final full = await LiveTimeshift.budget();
    expect(full?.memoryOnly, isTrue);
    expect(full?.known, isTrue);
    budgetAnswer = {'minutes': 30};
    expect(await LiveTimeshift.budget(), isNull);
  });

  test('state and jumps read the copy state', () async {
    final controller = _Controller();
    final state = await LiveTimeshift.state(controller);
    expect(state?['availableMs'], 60000);
    expect(state?['oldestMs'], 100000);
    final jumped = await LiveTimeshift.jump(controller, -15000);
    expect(jumped?['behindMs'], 15000);
    final jump = calls.singleWhere((c) => c.method == 'timeshiftJump');
    expect(jump.arguments, {'playerId': 37, 'deltaMs': -15000});
  });

  testWidgets('late live channels show skip controls once a second is copied',
      (tester) async {
    final controller = _Controller(duration: Duration.zero);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PlayerTransport(controller: controller, isLive: true))));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('player-rewind')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-forward')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-seek')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('live skip anchors to the rolling window and Go live calls native',
      (tester) async {
    final controller = _Controller(duration: Duration.zero);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PlayerTransport(controller: controller, isLive: true))));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('player-rewind')));
    await tester.pump();
    final seek = calls.singleWhere((c) => c.method == 'seek');
    expect(seek.arguments, {
      'playerId': 37,
      'position': -8000,
      'windowStart': 100000,
      'liveOnly': true,
    });
    await tester.tap(find.byKey(const ValueKey('player-go-live')));
    await tester.pump();
    expect(calls.where((c) => c.method == 'goLive'), hasLength(1));
    expect(controller.value.isPlaying, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('skip buttons follow the chosen step and keep one-minute hold',
      (tester) async {
    skipSeconds.value = 30;
    final controller = _Controller(duration: const Duration(minutes: 10));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PlayerTransport(
                controller: controller, isLive: false, active: false))));
    await tester.tap(find.byKey(const ValueKey('player-forward')));
    await tester.pump();
    expect(controller.seeks.last, const Duration(seconds: 30));
    controller.value = controller.value.copyWith(position: Duration.zero);
    await tester.pump();
    await tester.longPress(find.byKey(const ValueKey('player-forward')));
    await tester.pump();
    expect(controller.seeks.last, const Duration(minutes: 1));
    await tester.pumpWidget(const SizedBox());
  });
}
