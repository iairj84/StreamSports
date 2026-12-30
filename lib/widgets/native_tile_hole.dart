import 'dart:async';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Native Multiview tiles (Android TV only).
///
/// On a television the Activity starts with a transparent Flutter window and
/// each Multiview player draws into its own Android `SurfaceView` behind
/// Flutter (`MultiviewTiles.java`) instead of a Flutter texture. A
/// [NativeTileHole] marks where that picture shows: it clears its rect so the
/// SurfaceView behind it shows through, and after every frame reports where the
/// visible holes are.
///
/// Why: through textures every decoded frame of every tile goes through
/// Flutter's render thread. Upstream VesperTV measured one texture tile at
/// 60 fps, two at 44/25 fps and three at ~7 fps each on a box that still
/// decoded one 4K60 stream full screen. A SurfaceView goes straight to the
/// display compositor, so two streams no longer starve each other.
class NativeMultiviewTiles {
  NativeMultiviewTiles._();

  static const MethodChannel _channel =
      MethodChannel('com.nox.nox_iptv/multiview_tiles');

  /// Set once at startup (main.dart): Android television devices only.
  /// Phones and tablets keep the opaque window and the texture path.
  static bool enabled = false;

  /// Call right before `initialize(viewType: textureView)`: the next texture
  /// player claims a tile SurfaceView and binds it before its decoder starts.
  /// Returns false when native cannot make a tile (no Activity or content
  /// view); the player then keeps its texture path.
  static Future<bool> nextIsTile() async {
    final claimed = await _channel.invokeMethod<bool>('nextIsTile');
    return claimed ?? false;
  }

  /// Asks the TV window for a refresh rate matching [fps] at the current
  /// resolution. True when a supported mode was selected; false leaves it.
  static Future<bool> matchRefresh(double fps) async {
    try {
      return await _channel
              .invokeMethod<bool>('matchRefresh', {'fps': fps}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Hands the display mode back to the TV's own choice.
  static Future<void> resetRefresh() async {
    try {
      await _channel.invokeMethod<void>('resetRefresh');
    } on MissingPluginException {
      // Desktop and test builds have no native tile channel.
    } on PlatformException {
      // A detached Activity cannot restore a window mode.
    }
  }

  static final List<_NativeTileHoleState> _holes = [];
  static bool _hooked = false;
  static String? _sent;
  // Consecutive failed sends; a retry frame is scheduled only a few times in a
  // row so a broken channel cannot spin frames forever.
  static int _sendFailures = 0;

  static void _register(_NativeTileHoleState hole) {
    _holes.add(hole);
    if (!_hooked) {
      _hooked = true;
      // Runs after layout and paint, so each hole's rect is current.
      SchedulerBinding.instance.addPersistentFrameCallback(_afterFrame);
    }
    SchedulerBinding.instance.scheduleFrame();
  }

  static void _unregister(_NativeTileHoleState hole) {
    _holes.remove(hole);
    SchedulerBinding.instance.scheduleFrame();
  }

  static void _afterFrame(Duration _) {
    if (_holes.isEmpty && (_sent == null || _sent == '')) return;
    final tiles = <int, Map<String, int>>{};
    for (final hole in _holes) {
      if (!hole.visible) continue;
      final box = hole.renderBox;
      if (box == null || !box.attached || !box.hasSize) continue;
      // Use the transformed rect: FittedBox scales the video box, and the
      // SurfaceView sits at physical pixels. Clip it to the enclosing cell
      // clip, because Fill screens (BoxFit.cover) makes the box larger than
      // the cell and the SurfaceView must not cover the other tile.
      var rect = MatrixUtils.transformRect(
          box.getTransformTo(null), Offset.zero & box.size);
      for (RenderObject? ancestor = box.parent;
          ancestor != null;
          ancestor = ancestor.parent) {
        if (ancestor is RenderClipRect &&
            ancestor.clipBehavior != Clip.none &&
            ancestor.hasSize) {
          final clip = MatrixUtils.transformRect(
              ancestor.getTransformTo(null), Offset.zero & ancestor.size);
          rect = rect.intersect(clip);
          if (rect.width <= 0 || rect.height <= 0) break;
        }
      }
      if (rect.width <= 0 || rect.height <= 0) continue;
      final dpr = hole.devicePixelRatio;
      tiles[hole.widget.playerId] = {
        'playerId': hole.widget.playerId,
        'left': (rect.left * dpr).round(),
        'top': (rect.top * dpr).round(),
        'width': (rect.width * dpr).round(),
        'height': (rect.height * dpr).round(),
      };
    }
    final list = tiles.values.toList();
    final key = list
        .map((t) =>
            '${t['playerId']}:${t['left']},${t['top']},'
            '${t['width']}x${t['height']}')
        .join(';');
    if (key == _sent) return;
    unawaited(_sendTiles(list, key));
  }

  static Future<void> _sendTiles(List<Map<String, int>> tiles, String key) async {
    _sent = key;
    try {
      await _channel.invokeMethod<void>('setTiles', {'tiles': tiles});
      _sendFailures = 0;
    } catch (e) {
      // Keep the geometry and schedule a frame for a retry; an idle screen may
      // not draw another frame on its own, which would leave the SurfaceView
      // off screen.
      if (_sent == key) _sent = null;
      debugPrint('Multiview: native tiles failed: $e');
      if (_holes.isNotEmpty && _sendFailures < 3) {
        _sendFailures++;
        SchedulerBinding.instance.scheduleFrame();
      }
    }
  }
}

/// Where a native Multiview tile's video shows: a transparent hole in Flutter
/// that the tile's SurfaceView behind it shows through.
class NativeTileHole extends StatefulWidget {
  const NativeTileHole({super.key, required this.playerId});

  /// The plugin's player id (`SubtitleTracks.playerIdOf(controller)`).
  final int playerId;

  @override
  State<NativeTileHole> createState() => _NativeTileHoleState();
}

class _NativeTileHoleState extends State<NativeTileHole> {
  final _key = GlobalKey();
  bool _tickerOn = true;
  double devicePixelRatio = 1;

  RenderBox? get renderBox =>
      _key.currentContext?.findRenderObject() as RenderBox?;

  bool get visible => mounted && _tickerOn;

  @override
  void initState() {
    super.initState();
    NativeMultiviewTiles._register(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Off on a covered route, and off for a tile hidden under full screen
    // (the screen wraps hidden tiles in TickerMode(enabled: false)).
    _tickerOn = TickerMode.valuesOf(context).enabled;
    devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    SchedulerBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    NativeMultiviewTiles._unregister(this);
    super.dispose();
  }

  // Own repaint boundary: the clear must be its own small picture, drawn after
  // what is behind it. Inside a bigger cached picture it would only clear that
  // picture's pixels.
  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: _Hole(key: _key));
}

class _Hole extends LeafRenderObjectWidget {
  const _Hole({super.key});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHole();
}

class _RenderHole extends RenderBox {
  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas
        .drawRect(offset & size, Paint()..blendMode = BlendMode.clear);
  }
}
