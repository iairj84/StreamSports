import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/multiview_session.dart';
import 'package:nox_iptv/widgets/native_tile_hole.dart';
import 'multiview_session_test.dart' show FakeController, channel;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const tiles = MethodChannel('com.nox.nox_iptv/multiview_tiles');
  final calls = <MethodCall>[];
  final log = <String>[];

  setUp(() {
    calls.clear();
    log.clear();
    NativeMultiviewTiles.enabled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tiles, (call) async {
      calls.add(call);
      if (call.method == 'nextIsTile') log.add('tile');
      return null;
    });
  });

  tearDown(() {
    NativeMultiviewTiles.enabled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tiles, null);
  });

  test('nextIsTile asks for one native tile', () async {
    await NativeMultiviewTiles.nextIsTile();
    expect(calls.single.method, 'nextIsTile');
    expect(calls.single.arguments, {'overlay': false});
  });

  testWidgets('a hole clears its area and reports the transformed rect',
      (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
                padding: EdgeInsets.only(left: 10, top: 20),
                child: SizedBox(
                    width: 320,
                    height: 200,
                    child: FittedBox(
                        fit: BoxFit.contain,
                        child: SizedBox(
                            width: 160,
                            height: 100,
                            child: NativeTileHole(playerId: 71))))))));
    await tester.pump();
    await tester.pump();

    final sets = calls.where((c) => c.method == 'setTiles').toList();
    expect(sets, isNotEmpty);
    final list = (sets.last.arguments as Map)['tiles'] as List;
    expect(list, [
      {
        'playerId': 71,
        'left': 20,
        'top': 40,
        'width': 640,
        'height': 400,
        'overlay': 0,
      }
    ]);

    // Removing the tile tells native to move its SurfaceView off screen.
    calls.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pump();
    final emptied = calls.where((c) => c.method == 'setTiles').toList();
    expect(emptied, isNotEmpty);
    expect((emptied.last.arguments as Map)['tiles'], isEmpty);
  });

  testWidgets('a hidden hole is left out until it is visible again',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget build(bool visible) => Directionality(
        textDirection: TextDirection.ltr,
        child: TickerMode(
            enabled: visible,
            child: const Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                    width: 200,
                    height: 100,
                    child: NativeTileHole(playerId: 72)))));

    await tester.pumpWidget(build(false));
    await tester.pump();
    await tester.pump();
    Map? lastTiles() {
      final sets = calls.where((c) => c.method == 'setTiles').toList();
      if (sets.isEmpty) return null;
      final list = (sets.last.arguments as Map)['tiles'] as List;
      return list.isEmpty ? null : list.single as Map;
    }

    expect(lastTiles(), isNull);

    await tester.pumpWidget(build(true));
    await tester.pump();
    await tester.pump();
    expect(lastTiles(), {
      'playerId': 72,
      'left': 0,
      'top': 0,
      'width': 200,
      'height': 100,
      'overlay': 0,
    });

    await tester.pumpWidget(build(false));
    await tester.pump();
    await tester.pump();
    expect(lastTiles(), isNull);
  });

  test('TV sessions ask for a tile before each player starts', () async {
    NativeMultiviewTiles.enabled = true;
    final session = MultiviewSession(
        configure: (_) async {},
        configureGrid: (_, __) async {},
        createController: (c) => FakeController(c.rawId, log));
    await session.assign(0, channel(1));
    expect(session.cells[0].nativeTile, isTrue);
    expect(log.first, 'tile');
    expect(log.where((e) => e == 'open:1'), hasLength(1));
    await session.close();
    session.dispose();
    expect(session.cells[0].nativeTile, isFalse);
  });

  test('a missing native tile falls back to the texture path', () async {
    NativeMultiviewTiles.enabled = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tiles, (call) async {
      throw MissingPluginException();
    });
    final session = MultiviewSession(
        configure: (_) async {},
        configureGrid: (_, __) async {},
        createController: (c) => FakeController(c.rawId, log));
    await session.assign(0, channel(1));
    expect(session.cells[0].nativeTile, isFalse);
    expect(session.cells[0].controller?.value.isInitialized, isTrue);
    await session.close();
    session.dispose();
  });
}
