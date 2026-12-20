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
  var nextTileAnswer = true;
  var failNextSet = false;

  setUp(() {
    calls.clear();
    log.clear();
    nextTileAnswer = true;
    failNextSet = false;
    NativeMultiviewTiles.enabled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tiles, (call) async {
      calls.add(call);
      if (call.method == 'nextIsTile') {
        log.add('tile');
        return nextTileAnswer;
      }
      if (call.method == 'setTiles' && failNextSet) {
        failNextSet = false;
        throw PlatformException(code: 'temporary');
      }
      return null;
    });
  });

  tearDown(() {
    NativeMultiviewTiles.enabled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tiles, null);
  });

  test('nextIsTile asks for one native tile and reports the answer', () async {
    expect(await NativeMultiviewTiles.nextIsTile(), isTrue);
    expect(calls.single.method, 'nextIsTile');
    expect(calls.single.arguments, isNull);

    nextTileAnswer = false;
    expect(await NativeMultiviewTiles.nextIsTile(), isFalse);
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

  testWidgets('fill screens clips a cover hole to its cell', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // The 100x100 video covers a 200x100 cell: at scale 2 it is 200x200 tall,
    // hanging 50 px above and below, but the ClipRect cuts it to the cell.
    await tester.pumpWidget(const Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
                padding: EdgeInsets.only(left: 10, top: 20),
                child: SizedBox(
                    width: 200,
                    height: 100,
                    child: ClipRect(
                        child: SizedBox.expand(
                            child: FittedBox(
                                fit: BoxFit.cover,
                                child: SizedBox(
                                    width: 100,
                                    height: 100,
                                    child: NativeTileHole(playerId: 73))))))))));
    await tester.pump();
    await tester.pump();

    final sets = calls.where((c) => c.method == 'setTiles').toList();
    expect(sets, isNotEmpty);
    expect((sets.last.arguments as Map)['tiles'], [
      {
        'playerId': 73,
        'left': 20,
        'top': 40,
        'width': 400,
        'height': 200,
      }
    ]);

    calls.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pump();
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
    });

    await tester.pumpWidget(build(false));
    await tester.pump();
    await tester.pump();
    expect(lastTiles(), isNull);
  });

  testWidgets('a failed rect send is retried on the next frame',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    failNextSet = true;
    await tester.pumpWidget(const Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
                width: 200,
                height: 100,
                child: NativeTileHole(playerId: 74)))));
    Iterable<MethodCall> sets() => calls.where((c) => c.method == 'setTiles');
    // Let the failed platform reply settle, then pump a frame to retry.
    for (var i = 0; i < 10 && sets().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(sets(), hasLength(1));
    for (var i = 0; i < 10 && sets().length < 2; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    final sent = sets().toList();
    expect(sent.length, greaterThanOrEqualTo(2));
    expect((sent.last.arguments as Map)['tiles'], [
      {
        'playerId': 74,
        'left': 0,
        'top': 0,
        'width': 200,
        'height': 100,
      }
    ]);

    calls.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pump();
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

  test('a refused native tile falls back to the texture path', () async {
    NativeMultiviewTiles.enabled = true;
    nextTileAnswer = false;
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
