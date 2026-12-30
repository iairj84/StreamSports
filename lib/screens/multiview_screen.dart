import '../services/playlist_manager.dart';
import '../utils/guarded_dialog.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player_hdr/video_player_hdr.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/channel.dart';
import '../services/app_preferences.dart';
import '../services/immersive_system_ui.dart';
import '../services/device_memory_service.dart';
import '../services/multiview_overload.dart';
import '../services/multiview_session.dart';
import '../services/playback_health.dart';
import '../services/playback_service.dart';
import '../services/playback_timeline.dart';
import '../services/storage_service.dart';
import '../services/subtitle_tracks.dart';
import '../utils/refresh_rate.dart';
import '../widgets/hold_to_activate.dart';
import '../widgets/multiview_channel_picker.dart';
import '../widgets/native_tile_hole.dart';
import '../widgets/player_dialog.dart';
import '../widgets/tv_menu_tile.dart';
import '../utils/tv_theme.dart';

enum _MultiviewLayout {
  automatic,
  sideBySide,
  stacked,
  grid,
  spotlight,
  oneUp
}

/// An independent, bounded playback session. Opening/closing this route is the
/// ownership boundary: the normal preview stops before any grid player opens.
class MultiviewScreen extends StatefulWidget {
  const MultiviewScreen(
      {super.key, this.initialChannel, this.additionalChannel, this.session});

  /// True while at least one Multiview route is mounted. The kickoff banner
  /// stays hidden then: pushing a player over live tile streams would leave
  /// them running behind it, and there is no safe Watch action inside
  /// Multiview. Hiding does not consume the reminder.
  static final ValueNotifier<bool> active = ValueNotifier<bool>(false);
  static int _activeCount = 0;
  final Channel? initialChannel;
  final Channel? additionalChannel;
  @visibleForTesting
  final MultiviewSession? session;
  @override
  State<MultiviewScreen> createState() => _MultiviewScreenState();
}

class _MultiviewScreenState extends State<MultiviewScreen>
    with WidgetsBindingObserver {
  late final MultiviewSession _session;
  final _nodes =
      List.generate(4, (i) => FocusNode(debugLabel: 'multiview-cell-$i'));
  final _back = FocusNode(debugLabel: 'multiview-back');
  final _layoutNode = FocusNode(debugLabel: 'multiview-layout');
  final _muteNode = FocusNode(debugLabel: 'multiview-mute');
  final _helpNode = FocusNode(debugLabel: 'multiview-help');
  final _optionsNode = FocusNode(debugLabel: 'multiview-options');
  final _changeNode = FocusNode(debugLabel: 'multiview-change');
  final _focused = ValueNotifier<int>(0);
  final _touchChrome = ValueNotifier<bool>(true);
  Timer? _chromeTimer;
  VoidCallback? _releaseSystemUi;

  void _showTouchControls() {
    if (_tv) return;
    _touchChrome.value = true;
    _chromeTimer?.cancel();
    _chromeTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      if (_dialog) {
        _showTouchControls();
      } else {
        _touchChrome.value = false;
      }
    });
  }

  void _tapCell(int i) {
    final revealOnly =
        !_tv && !_touchChrome.value && _session.cells[i].channel != null;
    _showTouchControls();
    if (!revealOnly) _activate(i);
  }

  late final Listenable _chromeChanges;
  late final List<Listenable> _cellChanges;
  final _audible = List.generate(4, (_) => ValueNotifier<bool>(false));
  void _syncAudioIndicators() {
    for (var i = 0; i < _audible.length; i++) {
      _audible[i].value = _session.active == i && !_session.muted;
    }
    _applyFrameSaver();
    _scheduleRefreshOnActiveChange();
  }

  /// Multiview decoder health: frame saver, automatic lighter copies, and
  /// refresh-rate matching. All state is per Multiview screen.
  final _overload = MultiviewOverloadTracker();
  final _thinned = <VideoPlayerHdrController, int>{};
  late String _frameSaverMode;
  Timer? _healthTimer;
  Timer? _refreshPoll;
  int _refreshRevision = 0;
  int? _lastActiveCell;
  Object? _lastActivePlayer;
  double? _refreshRequested;
  bool _sampling = false;
  bool _lighterBusy = false;

  /// Applies the frame saver to silent tiles only. The audible/selected tile
  /// always keeps every frame; 3+ screens thin silent tiles a little harder.
  void _applyFrameSaver() {
    final visible = _session.cells.take(_count).toList();
    final playing = visible.where((cell) => cell.controller != null).length;
    _overload.notePlayingCount(playing);
    final thinSilent = _frameSaverMode == 'always' ||
        (_frameSaverMode == 'auto' && _overload.saverEngaged);
    final activeControllers = {
      for (final cell in visible)
        if (cell.controller != null) cell.controller!,
    };
    _thinned.removeWhere(
        (controller, _) => !activeControllers.contains(controller));
    for (var i = 0; i < visible.length; i++) {
      final controller = visible[i].controller;
      if (controller == null) continue;
      final want = !thinSilent || i == _session.active
          ? 0
          : (playing >= 3 ? 2 : 1);
      if (_thinned[controller] == want) continue;
      _thinned[controller] = want;
      unawaited(_sendFrameThinning(controller, want));
    }
  }

  Future<void> _sendFrameThinning(
      VideoPlayerHdrController controller, int want) async {
    final playerId = SubtitleTracks.playerIdOf(controller);
    if (playerId < 0) return;
    try {
      await PlaybackTimelineBridge.channel.invokeMethod<bool>(
          'setFrameThinning', {
        'playerId': playerId,
        'on': want > 0,
        'strong': want == 2,
      }).timeout(const Duration(seconds: 1));
    } catch (_) {
      // Another platform or a released player keeps its current rate.
    }
  }

  /// Samples DecoderCounters every 10 s. A tile is starved when it drops about
  /// 10 frames/s while holding 3+ s of buffer (decoder latency, not provider).
  Future<void> _sampleHealth() async {
    if (_sampling || _leaving || !_ready || !mounted) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null &&
        lifecycle != AppLifecycleState.resumed &&
        lifecycle != AppLifecycleState.inactive) {
      return;
    }
    _sampling = true;
    try {
      final samples = <MultiviewCellSample>[];
      final heights = <int, int>{};
      final sampledChannels = <int, String>{};
      final fpsByCell = <int, double>{};
      for (var i = 0; i < _count; i++) {
        final cell = _session.cells[i];
        final controller = cell.controller;
        final channel = cell.channel;
        if (controller == null ||
            channel == null ||
            !controller.value.isInitialized) {
          continue;
        }
        final data = await PlaybackHealthBridge.read(controller);
        if (!mounted || _leaving) return;
        if (!identical(_session.cells[i].controller, controller) ||
            _session.cells[i].channel?.id != channel.id) {
          continue;
        }
        if (data == null) continue;
        final height = (data['videoHeight'] as num?)?.toInt() ?? 0;
        final fps = (data['sourceFps'] as num?)?.toDouble() ?? 0;
        final dropped = (data['droppedFrames'] as num?)?.toInt() ?? 0;
        final buffered = (data['bufferedMs'] as num?)?.toInt() ?? 0;
        final thinned = (data['thinned'] as num?)?.toInt() ?? 0;
        if (height > 0) {
          heights[i] = height;
          sampledChannels[i] = channel.id;
          MultiviewCopyHeights.record(channel, height);
        }
        if (fps > 0) fpsByCell[i] = fps;
        samples.add(MultiviewCellSample(
          index: i,
          player: controller,
          channelId: channel.id,
          live: Channel.isLiveId(channel.rawId),
          height: height,
          dropped: dropped,
          bufferedMs: buffered,
          thinned: thinned,
        ));
      }
      if (!mounted || _leaving) return;
      final active = _session.active;
      final verdict = _overload.observe(
        samples: samples,
        activeIndex: active,
        mode: _frameSaverMode,
        lighterBusy: _lighterBusy,
      );
      _applyFrameSaver();
      switch (verdict.action) {
        case MultiviewOverloadAction.engageSaver:
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: Duration(seconds: 6),
            content: Text(
                'Frame saver on: silent screens skip every other frame so this box can keep up.'),
          ));
        case MultiviewOverloadAction.tryLighterCopy:
          final target = verdict.target;
          if (target != null) {
            unawaited(_tryLighterCopy(
                target, heights[target] ?? 0, sampledChannels[target]));
          }
        case MultiviewOverloadAction.showHint:
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: Duration(seconds: 10),
            content: Text(
                'This box can\'t decode this many full-HD screens at once. Close a screen, or pick an HD or SD version of a channel.'),
          ));
        case MultiviewOverloadAction.none:
          break;
      }
      final activeFps = fpsByCell[active];
      if (activeFps != null && activeFps > 0) {
        await _maybeMatchRefreshForActive(activeFps);
      }
    } finally {
      _sampling = false;
    }
  }

  /// Moves one silent live tile above 720p to a known lighter copy. It never
  /// probes a stream, so it never opens an extra provider connection.
  Future<void> _tryLighterCopy(
      int index, int currentHeight, String? sampledChannelId) async {
    if (_lighterBusy || _leaving || !mounted) return;
    if (index == _session.active || index < 0 || index >= _count) return;
    final cell = _session.cells[index];
    final channel = cell.channel;
    if (channel == null ||
        channel.id != sampledChannelId ||
        !Channel.isLiveId(channel.rawId) ||
        currentHeight <= 720) {
      return;
    }
    final manager = context.read<PlaylistManager>();
    final candidates = manager.lighterCopyCandidatesFor(channel);
    final occupiedIds = <String>{};
    final occupiedUrls = <String>{};
    for (var i = 0; i < _count; i++) {
      if (i == index) continue;
      final other = _session.cells[i];
      final otherChannel = other.channel;
      if (otherChannel == null) continue;
      if (other.loading ||
          other.controller != null ||
          i == _session.active) {
        occupiedIds.add(otherChannel.id);
        occupiedUrls.add(otherChannel.url);
      }
    }
    final pick = MultiviewLighterCopy.pick(
      channel: channel,
      currentHeight: currentHeight,
      candidates: candidates,
      occupiedIds: occupiedIds,
      occupiedUrls: occupiedUrls,
      triedIds: _overload.lighterTried,
    );
    if (pick == null) {
      debugPrint('Multiview: no lighter copy for ${channel.name}');
      return;
    }
    _lighterBusy = true;
    _overload.markTried(pick.id);
    try {
      debugPrint(
          'Multiview: screen ${index + 1} ${channel.name} -> lighter copy ${pick.name}');
      await _assign(index, pick);
      if (!mounted || _leaving) return;
      var after = _session.cells[index];
      final opened = after.channel?.id == pick.id &&
          after.controller != null &&
          after.error == null;
      if (opened) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(
              'Screen ${index + 1} now plays a lighter copy: ${pick.name}'),
        ));
        return;
      }
      // The lighter copy did not open: put the original working channel back
      // and report the failure instead of claiming success.
      debugPrint(
          'Multiview: lighter copy ${pick.name} failed; restoring ${channel.name}');
      await _assign(index, channel);
      if (!mounted || _leaving) return;
      after = _session.cells[index];
      final restored = after.channel?.id == channel.id &&
          after.controller != null &&
          after.error == null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(restored
            ? 'Screen ${index + 1} could not open a lighter copy; still on ${channel.name}.'
            : 'Screen ${index + 1} could not open a lighter copy or restore ${channel.name}.'),
      ));
    } finally {
      _lighterBusy = false;
    }
  }

  /// Refresh-rate matching follows the audible tile (fullscreen selects its
  /// own sound). It never changes resolution and only switches 50/60 Hz families.
  void _scheduleRefreshOnActiveChange() {
    if (!_tv) return;
    final index = _session.active;
    final controller = index >= 0 && index < _session.cells.length
        ? _session.cells[index].controller
        : null;
    if (index == _lastActiveCell && identical(controller, _lastActivePlayer)) {
      return;
    }
    _lastActiveCell = index;
    _lastActivePlayer = controller;
    _refreshPoll?.cancel();
    _refreshPoll = null;
    final revision = ++_refreshRevision;
    if (controller == null) {
      unawaited(_resetDisplayRefresh());
      return;
    }
    if (!_ready || _leaving) return;
    _refreshPoll =
        Timer(const Duration(seconds: 2), () => _pollRefresh(revision, 0));
  }

  Future<void> _pollRefresh(int revision, int attempt) async {
    if (!mounted || _leaving || !_tv || revision != _refreshRevision) return;
    final index = _session.active;
    if (index < 0 || index >= _count) return;
    final cell = _session.cells[index];
    final controller = cell.controller;
    if (controller == null ||
        cell.channel == null ||
        !controller.value.isInitialized) {
      if (attempt < 5) {
        _refreshPoll = Timer(const Duration(seconds: 2),
            () => _pollRefresh(revision, attempt + 1));
      }
      return;
    }
    final data = await PlaybackHealthBridge.read(controller);
    if (!mounted || _leaving || revision != _refreshRevision) return;
    if (!identical(_session.cells[index].controller, controller)) return;
    final fps = (data?['sourceFps'] as num?)?.toDouble() ?? 0;
    if (fps > 0) {
      await _maybeMatchRefreshForActive(fps);
      return;
    }
    if (attempt < 5) {
      _refreshPoll = Timer(const Duration(seconds: 2),
          () => _pollRefresh(revision, attempt + 1));
    }
  }

  Future<void> _maybeMatchRefreshForActive(double fps) async {
    if (!mounted || _leaving || !_tv) return;
    final target = multiviewRefreshTarget(fps);
    if (target == null) {
      if (_refreshRequested != null) await _resetDisplayRefresh();
      return;
    }
    if (_refreshRequested == target) return;
    _refreshRequested = target;
    await NativeMultiviewTiles.matchRefresh(target);
  }

  Future<void> _resetDisplayRefresh() async {
    if (_refreshRequested == null) return;
    _refreshRequested = null;
    await NativeMultiviewTiles.resetRefresh();
  }

  _MultiviewLayout _layout = _MultiviewLayout.automatic;
  bool _fillVideo = false;

  /// Which cell takes the large slot in [_MultiviewLayout.spotlight].
  int _bigIndex = 0;

  static int _countFor(_MultiviewLayout layout) =>
      layout == _MultiviewLayout.grid || layout == _MultiviewLayout.spotlight
          ? 4
          : 2;
  int get _count => _countFor(_layout);
  bool get _fourUp => _count == 4;

  /// Cell rectangles, in cell order, for the active layout. Only Spotlight
  /// gives screens different sizes: the enlarged screen takes two thirds of
  /// the width and the other three stack beside it.
  List<Rect> _slots(Rect area) {
    Rect cell(double left, double top, double width, double height) =>
        Rect.fromLTWH(area.left + area.width * left,
            area.top + area.height * top, area.width * width,
            area.height * height);
    return switch (_layout) {
      _MultiviewLayout.stacked => [cell(0, 0, 1, .5), cell(0, .5, 1, .5)],
      // One larger screen on top, one smaller below.
      _MultiviewLayout.oneUp => [
        cell(0, 0, 1, 2 / 3),
        cell(0, 2 / 3, 1, 1 / 3)
      ],
      _MultiviewLayout.sideBySide => [cell(0, 0, .5, 1), cell(.5, 0, .5, 1)],
      _MultiviewLayout.automatic => area.height > area.width
          ? [cell(0, 0, 1, .5), cell(0, .5, 1, .5)]
          : [cell(0, 0, .5, 1), cell(.5, 0, .5, 1)],
      _MultiviewLayout.grid => [
        cell(0, 0, .5, .5),
        cell(.5, 0, .5, .5),
        cell(0, .5, .5, .5),
        cell(.5, .5, .5, .5)
      ],
      _MultiviewLayout.spotlight => _spotlightSlots(cell),
    };
  }

  List<Rect> _spotlightSlots(
      Rect Function(double, double, double, double) cell) {
    final rects = List<Rect>.filled(4, Rect.zero);
    final small = [
      for (var i = 0; i < 4; i++)
        if (i != _bigIndex) i
    ];
    rects[_bigIndex] = cell(0, 0, 2 / 3, 1);
    for (var i = 0; i < small.length; i++) {
      rects[small[i]] = cell(2 / 3, i / 3, 1 / 3, 1 / 3);
    }
    return rects;
  }
  int? _fullscreen;
  bool _ready = false, _dialog = false, _leaving = false, _smallDevice = true;
  bool get _tv => context.read<AppPreferences>().isTelevision;

  @override
  void initState() {
    super.initState();
    MultiviewScreen._activeCount++;
    MultiviewScreen.active.value = true;
    final storage = context.read<StorageService>();
    _layout = _MultiviewLayout.values.firstWhere(
        (layout) => layout.name == storage.getMultiviewLayout(),
        orElse: () => _MultiviewLayout.automatic);
    _fillVideo = storage.getMultiviewFill();
    _frameSaverMode = storage.getMultiviewFrameSaver();
    _session = widget.session ??
        MultiviewSession(
            httpHeadersForChannel:
                context.read<PlaylistManager>().playbackHeaders,
            resolveChannel:
                context.read<PlaylistManager>().resolvePlaybackChannel);
    unawaited(_session.setVisibleCount(_count));
    _chromeChanges = Listenable.merge([_session, _focused, ..._session.cells]);
    _syncAudioIndicators();
    _session.addListener(_syncAudioIndicators);
    _cellChanges = [
      for (var i = 0; i < _session.cells.length; i++)
        Listenable.merge([_session.cells[i], _audible[i]])
    ];
    if (!_tv) _releaseSystemUi = ImmersiveSystemUi.acquire();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _start() async {
    // Await release of the existing preview, including its provider connection.
    await context.read<PlaybackService>().stop();
    if (!mounted) return;
    await WakelockPlus.enable();
    if (!mounted) return;
    setState(() => _ready = true);
    _showTouchControls();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodes[widget.initialChannel == null ? 0 : 1].requestFocus();
    });
    if (widget.initialChannel != null) {
      // Register both intentions before yielding. The session serialises their
      // connections and cancels an older assignment if the user changes a tile.
      unawaited(_assign(0, widget.initialChannel!));
      if (widget.additionalChannel != null) {
        unawaited(_assign(1, widget.additionalChannel!));
      }
    }
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(
        const Duration(seconds: 10), (_) => _sampleHealth());
    _scheduleRefreshOnActiveChange();
    final memory = await DeviceMemoryService.getMemoryInfo();
    if (mounted) {
      setState(() => _smallDevice =
          memory == null || memory.isLowRamDevice || memory.totalMemGB < 3);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_session.suspend(true));
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_session.suspend(false));
      _scheduleRefreshOnActiveChange();
    }
  }

  @override
  void dispose() {
    MultiviewScreen._activeCount--;
    MultiviewScreen.active.value = MultiviewScreen._activeCount > 0;
    WidgetsBinding.instance.removeObserver(this);
    _healthTimer?.cancel();
    _refreshPoll?.cancel();
    _refreshRevision++;
    unawaited(_resetDisplayRefresh());
    _releaseSystemUi?.call();
    _session.removeListener(_syncAudioIndicators);
    _session.dispose();
    for (final audible in _audible) {
      audible.dispose();
    }
    for (final n in _nodes) {
      n.dispose();
    }
    _back.dispose();
    _layoutNode.dispose();
    _muteNode.dispose();
    _helpNode.dispose();
    _optionsNode.dispose();
    _changeNode.dispose();
    _focused.dispose();
    _chromeTimer?.cancel();
    _touchChrome.dispose();
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  int _viewIntent = 0;
  Future<void> _exit() async {
    ++_viewIntent;
    if (_fullscreen != null) {
      final i = _fullscreen!;
      setState(() => _fullscreen = null);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodes[i].requestFocus();
      });
      return;
    }
    if (_leaving) return;
    setState(() => _leaving = true);
    _healthTimer?.cancel();
    _refreshPoll?.cancel();
    _refreshPoll = null;
    _refreshRevision++;
    unawaited(_resetDisplayRefresh());
    await _session.close();
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _assign(int i, Channel c) async {
    try {
      await _session.assign(i, c);
    } on StateError catch (e) {
      if (!mounted || _leaving) return;
      if (_dialog) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
        return;
      }
      _dialog = true;
      await showGuardedDialog<void>(
          context: context,
          builder: (_) => PlayerDialog(
              title: 'Another stream cannot be opened',
              icon: Icons.info_outline,
              child: Padding(
                  padding: const EdgeInsets.all(16), child: Text(e.message))));
      _dialog = false;
      if (mounted) _nodes[i].requestFocus();
    }
  }

  Future<void> _pick(int i) async {
    if (_dialog || !_ready || _leaving) return;
    _dialog = true;
    final chosen = await Navigator.of(context).push<Channel>(PageRouteBuilder(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => MultiviewChannelPicker(
              screenNumber: i + 1,
              currentChannel: _session.cells[i].channel,
              unavailableReason: (c) => _session.problemFor(i, c),
              selectedIds: {
                for (var j = 0; j < 4; j++)
                  if (j != i &&
                      _session.cells[j].channel != null &&
                      (_session.cells[j].loading ||
                          _session.cells[j].controller != null))
                    _session.cells[j].channel!.id
              },
            )));
    _dialog = false;
    if (!mounted) return;
    _nodes[i].requestFocus();
    final cell = _session.cells[i];
    final unchanged = chosen?.url == cell.channel?.url &&
        cell.controller?.value.isInitialized == true &&
        cell.error == null;
    if (chosen != null && !unchanged) await _assign(i, chosen);
  }

  void _activate(int i) {
    _focused.value = i;
    final c = _session.cells[i];
    if (_leaving || _dialog) return;
    if (c.channel == null) {
      _pick(i);
    } else if (c.error != null) {
      _actions(i);
    } else if (_session.active != i || _session.muted) {
      _session.selectAudio(i);
    } else if (c.controller?.value.isInitialized == true) {
      if (_fullscreen == null) _expand(i);
    }
  }

  Future<void> _expand(int i) async {
    if (_leaving ||
        _dialog ||
        _session.cells[i].controller?.value.isInitialized != true) {
      return;
    }
    final intent = ++_viewIntent;
    await _session.selectAudio(i);
    if (mounted && !_leaving && intent == _viewIntent) {
      setState(() => _fullscreen = i);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_leaving && intent == _viewIntent) {
          _nodes[i].requestFocus();
        }
      });
    }
  }

  Future<void> _actions(int i) async {
    if (_dialog) return;
    _dialog = true;
    final c = _session.cells[i];
    final action = await showGuardedDialog<String>(
        context: context,
        builder: (ctx) => SwallowHeldActivate(
            child: PlayerDialog(
                title: 'Screen ${i + 1}',
                subtitle: c.channel?.name,
                icon: Icons.live_tv_outlined,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (c.controller?.value.isInitialized == true)
                    TvMenuTile(
                        icon: _session.active == i && !_session.muted
                            ? Icons.volume_off_outlined
                            : Icons.volume_up_outlined,
                        title: _session.active == i && !_session.muted
                            ? 'Mute'
                            : 'Listen to this channel',
                        onTap: () => Navigator.pop(ctx, 'audio')),
                  if (c.controller?.value.isInitialized == true &&
                      _fullscreen == null)
                    TvMenuTile(
                        icon: Icons.fullscreen,
                        title: 'Fullscreen',
                        onTap: () => Navigator.pop(ctx, 'full')),
                  if (_fourUp)
                    TvMenuTile(
                        key: const ValueKey('multiview-enlarge'),
                        icon: _layout == _MultiviewLayout.spotlight &&
                                _bigIndex == i
                            ? Icons.grid_view_outlined
                            : Icons.aspect_ratio,
                        title: _layout == _MultiviewLayout.spotlight &&
                                _bigIndex == i
                            ? 'Restore equal sizes'
                            : 'Enlarge this screen',
                        onTap: () => Navigator.pop(ctx, 'enlarge')),
                  TvMenuTile(
                      icon: Icons.swap_horiz,
                      title:
                          c.channel == null ? 'Add channel' : 'Change channel',
                      autofocus: true,
                      onTap: () => Navigator.pop(ctx, 'change')),
                  if (c.channel != null)
                    TvMenuTile(
                        icon: Icons.refresh,
                        title: 'Reconnect',
                        onTap: () => Navigator.pop(ctx, 'retry')),
                  if (c.channel != null)
                    TvMenuTile(
                        icon: Icons.close,
                        title: 'Remove channel',
                        onTap: () => Navigator.pop(ctx, 'remove')),
                ]))));
    _dialog = false;
    if (!mounted) return;
    _nodes[i].requestFocus();
    switch (action) {
      case 'audio':
        if (_session.active == i && !_session.muted) {
          await _session.toggleMute();
        } else {
          await _session.selectAudio(i);
        }
      case 'full':
        await _expand(i);
      case 'enlarge':
        if (_layout == _MultiviewLayout.spotlight && _bigIndex == i) {
          await _layoutTo(_MultiviewLayout.grid);
        } else {
          _bigIndex = i;
          await _layoutTo(_MultiviewLayout.spotlight);
        }
      case 'change':
        await _pick(i);
      case 'retry':
        if (c.channel != null) await _assign(i, c.channel!);
      case 'remove':
        await _session.clear(i);
        if (_fullscreen == i && mounted) await _exit();
    }
  }

  Future<void> _layouts() async {
    if (_dialog) return;
    _dialog = true;
    final selected = await showGuardedDialog<_MultiviewLayout>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => PlayerDialog(
                title: 'Screen layout',
                icon: Icons.grid_view,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final option in [
                    (
                      _MultiviewLayout.automatic,
                      Icons.screen_rotation_outlined,
                      'Automatic',
                      'Two screens · follows device orientation'
                    ),
                    (
                      _MultiviewLayout.sideBySide,
                      Icons.view_column_outlined,
                      'Side by side',
                      'Two screens · left and right'
                    ),
                    (
                      _MultiviewLayout.stacked,
                      Icons.view_agenda_outlined,
                      'Stacked',
                      'Two screens · top and bottom'
                    ),
                    (
                      _MultiviewLayout.oneUp,
                      Icons.view_day_outlined,
                      'One big, one small',
                      'Two screens · large picture on top'
                    ),
                    (
                      _MultiviewLayout.grid,
                      Icons.grid_view,
                      '4 screens',
                      _smallDevice
                          ? 'Use SD or 720p feeds for smoother playback'
                          : 'Four equal screens'
                    ),
                    (
                      _MultiviewLayout.spotlight,
                      Icons.picture_in_picture_alt_outlined,
                      'One big, three small',
                      'Four screens · enlarge any screen'
                    ),
                  ])
                    TvMenuTile(
                        icon: option.$2,
                        title: option.$3,
                        subtitle: option.$4,
                        trailing: _layout == option.$1
                            ? const Icon(Icons.check, size: 18)
                            : const SizedBox.shrink(),
                        autofocus: _layout == option.$1,
                        onTap: () => Navigator.pop(ctx, option.$1)),
                  const Divider(height: 1),
                  TvMenuTile(
                      key: const ValueKey('multiview-fill'),
                      icon: Icons.fit_screen,
                      title: 'Fill screens',
                      subtitle: _fillVideo
                          ? 'Fills each video area · edges are cropped'
                          : 'Off · keeps the complete picture visible',
                      trailing: Icon(
                          _fillVideo
                              ? Icons.check_box_outlined
                              : Icons.check_box_outline_blank,
                          size: 20),
                      onTap: () {
                        setState(() => _fillVideo = !_fillVideo);
                        update(() {});
                        unawaited(context
                            .read<StorageService>()
                            .setMultiviewFill(_fillVideo));
                      }),
                  if (_count == 4)
                    const Padding(
                        padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Text('Two-screen layouts close screens 3 and 4.',
                            style: TextStyle(
                                fontSize: 11, color: Colors.white60))),
                ]))));
    _dialog = false;
    if (!mounted || selected == null) return;
    await _layoutTo(selected);
  }

  /// Applies [selected] from either the layout dialog or a screen's own
  /// enlarge action, keeping open streams and the visible cells in step.
  Future<void> _layoutTo(_MultiviewLayout selected) async {
    final count = _countFor(selected);
    if (count != _count) await _session.setVisibleCount(count);
    if (!mounted) return;
    setState(() {
      _layout = selected;
      _focused.value = _focused.value.clamp(0, count - 1);
    });
    _applyFrameSaver();
    unawaited(context.read<StorageService>().setMultiviewLayout(selected.name));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodes[_focused.value].requestFocus();
    });
  }

  Future<void> _help() async {
    if (_dialog) return;
    _dialog = true;
    await showGuardedDialog<void>(
        context: context,
        builder: (_) => const PlayerDialog(
            title: 'Multiview',
            icon: Icons.grid_view,
            child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                    'Add a channel to each screen. The speaker icon marks the channel you hear.\n\n'
                    'Choose another screen to listen to it, then select it again for fullscreen. Channel options let you change, reconnect or remove it.\n\n'
                    'Each channel needs a provider connection. Other devices count too.\n\n'
                    'Two screens are recommended on smaller TVs. For four screens, choose SD or 720p feeds.\n\n'
                    'Screen options also enlarge one screen while the other three stay visible.'))));
    _dialog = false;
  }

  /// Nearest cell in [direction] by centre distance, so the remote follows
  /// the on-screen geometry for every layout, including Spotlight's sizes.
  int? _neighbor(int i, Offset direction, List<Rect> slots) {
    final from = slots[i].center;
    int? best;
    var bestScore = double.infinity;
    for (var j = 0; j < _count; j++) {
      if (j == i) continue;
      final delta = slots[j].center - from;
      final along = delta.dx * direction.dx + delta.dy * direction.dy;
      if (along <= 1) continue;
      final across = (delta.dx * -direction.dy + delta.dy * direction.dx).abs();
      final score = along + across * 2;
      if (score < bestScore) {
        bestScore = score;
        best = j;
      }
    }
    return best;
  }

  /// Left/Right between stacked screens has no horizontal neighbour, so with
  /// two cells fall back to the other one. Sideways moves are what hand over
  /// the sound, and a stacked pair only ever has that one other cell.
  int? _sideways(int i, int direction, List<Rect> slots) {
    final neighbor = _neighbor(i, Offset(direction.toDouble(), 0), slots);
    if (neighbor != null || _count != 2) return neighbor;
    return i == 0 ? 1 : 0;
  }

  /// Moving onto a screen gives it the sound, whichever arrow moved the cursor:
  /// the cursor and the speaker never disagree, and Select stays free to mean
  /// fullscreen. Mute still wins, and leaving the grid for the chrome never
  /// changes the sound.
  void _followAudio(int i) {
    if (_dialog || _leaving || _fullscreen != null || _session.muted) return;
    final cell = _session.cells[i];
    if (cell.channel == null || cell.controller?.value.isInitialized != true) {
      return;
    }
    if (_session.active != i) unawaited(_session.selectAudio(i));
  }

  KeyEventResult _key(int i, KeyEvent e, List<Rect> slots) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.info) {
      _actions(i);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      final next =
          _fullscreen == null ? _neighbor(i, const Offset(0, -1), slots) : null;
      if (next == null) {
        _back.requestFocus();
      } else {
        _nodes[next].requestFocus();
        _followAudio(next);
      }
    } else if (k == LogicalKeyboardKey.arrowDown) {
      final next =
          _fullscreen == null ? _neighbor(i, const Offset(0, 1), slots) : null;
      if (next == null) {
        _changeNode.requestFocus();
      } else {
        _nodes[next].requestFocus();
        _followAudio(next);
      }
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      final next = _fullscreen == null ? _sideways(i, -1, slots) : null;
      if (next != null) {
        _nodes[next].requestFocus();
        _followAudio(next);
      }
    } else if (k == LogicalKeyboardKey.arrowRight) {
      final next = _fullscreen == null ? _sideways(i, 1, slots) : null;
      if (next != null) {
        _nodes[next].requestFocus();
        _followAudio(next);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _primaryLabel(int i) {
    final cell = _session.cells[i];
    if (cell.channel == null) return 'Add channel';
    if (cell.error != null) return 'Channel options';
    if (cell.loading) return 'Connecting…';
    if (_session.active != i || _session.muted) return 'Listen to this channel';
    return _fullscreen == null
        ? 'Watch fullscreen'
        : 'Back returns to multiview';
  }

  Widget _cell(int i, List<Rect> slots, Size area) => RepaintBoundary(
        key: ValueKey('multiview-surface-$i'),
        child: ListenableBuilder(
          listenable: _cellChanges[i],
          builder: (_, __) {
            final cell = _session.cells[i];
            final sound =
                _session.active == i && !_session.muted && cell.channel != null;
            final initialized = cell.controller?.value.isInitialized == true;
            return Focus(
              onKeyEvent: (_, e) => _key(i, e, slots),
              child: HoldToActivate(
                onTap: () => _activate(i),
                onHold: cell.channel == null ? null : () => _actions(i),
                child: InkWell(
                  key: ValueKey('multiview-cell-$i'),
                  focusNode: _nodes[i],
                  onFocusChange: (on) {
                    if (on && mounted) _focused.value = i;
                  },
                  onTap: () => _tapCell(i),
                  onLongPress: cell.channel == null ? null : () => _actions(i),
                  child: CustomPaint(
                    key: ValueKey('multiview-focus-$i'),
                    foregroundPainter: _MultiviewFocusPainter(_nodes[i]),
                    child: Container(
                      color: const Color(0xFF0A0E13),
                      child: Stack(children: [
                        Positioned.fill(
                            child: Stack(
                                key: ValueKey('multiview-video-area-$i'),
                                fit: StackFit.expand,
                                children: [
                              if (initialized)
                                ClipRect(
                                  child: SizedBox.expand(
                                    child: FittedBox(
                                      fit: _fillVideo && _fullscreen == null
                                          ? BoxFit.cover
                                          : BoxFit.contain,
                                      child: SizedBox(
                                        width:
                                            cell.controller!.value.aspectRatio >
                                                    0
                                                ? cell.controller!.value
                                                        .aspectRatio *
                                                    100
                                                : 160,
                                        height:
                                            cell.controller!.value.aspectRatio >
                                                    0
                                                ? 100
                                                : 90,
                                        child: RepaintBoundary(
                                            child: cell.nativeTile
                                                ? NativeTileHole(
                                                    playerId: SubtitleTracks
                                                        .playerIdOf(
                                                            cell.controller!),
                                                    key: ObjectKey(
                                                        cell.controller))
                                                : VideoPlayerHdr(
                                                    cell.controller!,
                                                    key: ObjectKey(
                                                        cell.controller))),
                                      ),
                                    ),
                                  ),
                                ),
                              if (cell.channel == null)
                                Center(
                                    child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                      Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: const BoxDecoration(
                                              color: Color(0xFF182632),
                                              shape: BoxShape.circle),
                                          child: const Icon(Icons.add,
                                              color: Color(0xFF9BCEF4),
                                              size: 28)),
                                      const SizedBox(height: 10),
                                      Text('Add channel',
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleSmall),
                                      const SizedBox(height: 4),
                                      Text('Screen ${i + 1}',
                                          style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.white54)),
                                    ])),
                              if (cell.loading ||
                                  cell.error != null ||
                                  cell.controller?.value.isBuffering == true ||
                                  cell.controller?.value.isPlaying == false)
                                Center(
                                    child: Container(
                                        margin: const EdgeInsets.all(12),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                            color: const Color(0xE6111820),
                                            borderRadius:
                                                BorderRadius.circular(lookTokens(context).shapeFor(4))),
                                        child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                  cell.error == null
                                                      ? Icons.hourglass_top
                                                      : Icons.error_outline,
                                                  size: 17,
                                                  color:
                                                      const Color(0xFF9BCEF4)),
                                              const SizedBox(width: 8),
                                              Flexible(
                                                  child: Text(
                                                      cell.error ??
                                                          (cell.loading
                                                              ? 'Connecting…'
                                                              : cell.controller?.value
                                                                          .isBuffering ==
                                                                      true
                                                                  ? 'Buffering…'
                                                                  : 'Waiting for stream…'),
                                                      style: const TextStyle(
                                                          fontSize: 12))),
                                            ]))),
                            ])),
                        // Touch controls overlay the picture and hide together;
                        // they never change the dimensions of a video surface.
                        if (cell.channel != null && !_tv)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: _overlayChrome(
                              nodes: const [],
                              child: SafeArea(
                                top: false,
                                left: _fullscreen != null ||
                                    slots[i].left <= .5,
                                right: _fullscreen != null ||
                                    slots[i].right >= area.width - .5,
                                bottom: _fullscreen != null ||
                                    slots[i].bottom >= area.height - .5,
                                child: SizedBox(
                                  key: ValueKey('multiview-channel-label-$i'),
                                  height: 44,
                                  child: Row(children: [
                                    IconButton(
                                      tooltip: sound
                                          ? 'Mute this channel'
                                          : 'Listen to this channel',
                                      iconSize: 19,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 38, height: 44),
                                      onPressed: () {
                                        _focused.value = i;
                                        sound
                                            ? _session.toggleMute()
                                            : _session.selectAudio(i);
                                      },
                                      icon: Icon(
                                          sound
                                              ? Icons.volume_up
                                              : Icons.volume_off_outlined,
                                          color: sound
                                              ? const Color(0xFF9BCEF4)
                                              : Colors.white54),
                                    ),
                                    Expanded(
                                        child: Text(cell.channel!.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500))),
                                    IconButton(
                                      tooltip: _fullscreen == null
                                          ? 'Fullscreen'
                                          : 'Back to multiview',
                                      iconSize: 20,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 38, height: 44),
                                      onPressed: !initialized
                                          ? null
                                          : _fullscreen == null
                                              ? () => _expand(i)
                                              : _exit,
                                      icon: Icon(_fullscreen == null
                                          ? Icons.fullscreen
                                          : Icons.fullscreen_exit),
                                    ),
                                    IconButton(
                                      tooltip: 'Screen options',
                                      iconSize: 20,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 38, height: 44),
                                      onPressed: () {
                                        _focused.value = i;
                                        _actions(i);
                                      },
                                      icon: const Icon(Icons.more_horiz),
                                    ),
                                  ]),
                                ),
                              ),
                            ),
                          ),
                      ]),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );

  Widget _toolbar(bool narrow) => ListenableBuilder(
        listenable: _chromeChanges,
        builder: (_, __) => Focus(
          onKeyEvent: (_, e) {
            final nodes = [
              _back,
              if (_fullscreen == null) _layoutNode,
              _muteNode,
              _helpNode
            ];
            if (e is KeyUpEvent) return KeyEventResult.ignored;
            final k = e.logicalKey;
            if (k == LogicalKeyboardKey.arrowLeft ||
                k == LogicalKeyboardKey.arrowRight) {
              final at = nodes.indexWhere((n) => n.hasFocus);
              if (at >= 0) {
                nodes[(at + (k == LogicalKeyboardKey.arrowRight ? 1 : -1))
                        .clamp(0, nodes.length - 1)]
                    .requestFocus();
              }
              return KeyEventResult.handled;
            }
            if (k == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
            if (k == LogicalKeyboardKey.arrowDown) {
              _nodes[_fullscreen ?? _focused.value].requestFocus();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: SizedBox(
              height: _tv ? 40 : 44,
              child: Row(children: [
                IconButton(
                    focusNode: _back,
                    tooltip: _fullscreen == null
                        ? 'Exit multiview'
                        : 'Back to multiview',
                    onPressed: _exit,
                    icon: const Icon(Icons.arrow_back, size: 21)),
                Expanded(
                    child: Text(
                        _fullscreen == null
                            ? 'Multiview'
                            : 'Screen ${_fullscreen! + 1}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600))),
                if (_fullscreen == null)
                  TextButton.icon(
                      key: const ValueKey('multiview-layout'),
                      focusNode: _layoutNode,
                      onPressed: _layouts,
                      icon: Icon(
                          switch (_layout) {
                            _MultiviewLayout.sideBySide =>
                              Icons.view_column_outlined,
                            _MultiviewLayout.stacked =>
                              Icons.view_agenda_outlined,
                            _MultiviewLayout.oneUp =>
                              Icons.view_day_outlined,
                            _MultiviewLayout.automatic =>
                              MediaQuery.sizeOf(context).height >
                                      MediaQuery.sizeOf(context).width
                                  ? Icons.view_agenda_outlined
                                  : Icons.view_column_outlined,
                            _MultiviewLayout.grid => Icons.grid_view,
                            _MultiviewLayout.spotlight =>
                              Icons.picture_in_picture_alt_outlined,
                          },
                          size: 17),
                      label: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(narrow ? '$_count' : '$_count screens',
                            style: const TextStyle(fontSize: 12)),
                        const Icon(Icons.expand_more, size: 16),
                      ])),
                IconButton(
                    key: const ValueKey('multiview-mute'),
                    focusNode: _muteNode,
                    tooltip: _session.muted
                        ? 'Unmute screen ${_session.active + 1}'
                        : 'Mute screen ${_session.active + 1}',
                    onPressed: _session.toggleMute,
                    iconSize: 21,
                    icon: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_session.muted
                          ? Icons.volume_off_outlined
                          : Icons.volume_up_outlined),
                      const SizedBox(width: 4),
                      Text('${_session.active + 1}',
                          style: const TextStyle(fontSize: 11)),
                    ])),
                IconButton(
                    tooltip: 'Multiview help',
                    focusNode: _helpNode,
                    onPressed: _help,
                    iconSize: 20,
                    icon: const Icon(Icons.help_outline)),
              ])),
        ),
      );

  // Keep remote targets mounted so an explicit focus request can reveal them.
  // Only chrome rebuilds on focus changes; video geometry remains unchanged.
  Widget _overlayChrome(
          {required List<FocusNode> nodes, required Widget child}) =>
      ListenableBuilder(
        listenable: Listenable.merge([...nodes, _touchChrome]),
        child: Listener(
          onPointerDown: (_) => _showTouchControls(),
          child: ColoredBox(color: const Color(0xDC111820), child: child),
        ),
        builder: (_, child) {
          final visible =
              _tv ? nodes.any((node) => node.hasFocus) : _touchChrome.value;
          return IgnorePointer(
            ignoring: !visible,
            child: ExcludeSemantics(
              excluding: !visible,
              child: Opacity(opacity: visible ? 1 : 0, child: child),
            ),
          );
        },
      );

  Widget _remoteHelp() => ListenableBuilder(
      listenable: _chromeChanges,
      builder: (_, __) => SizedBox(
          height: 30,
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    decoration: BoxDecoration(
                        color: const Color(0xFF263644),
                        borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(3))),
                    child: Text(_fullscreen == null ? 'OK' : 'BACK',
                        style: const TextStyle(
                            fontSize: 10, fontWeight: FontWeight.w700))),
                const SizedBox(width: 7),
                Expanded(
                    child: Text(
                        _fullscreen == null
                            ? (_session.cells[_focused.value].channel != null
                                ? '${_session.cells[_focused.value].channel!.name} · ${_primaryLabel(_focused.value)}'
                                : _primaryLabel(_focused.value))
                            : 'Return to multiview',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70))),
                Focus(
                    onKeyEvent: (_, e) {
                      if (e is KeyUpEvent) {
                        return KeyEventResult.ignored;
                      }
                      if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                        _nodes[_fullscreen ?? _focused.value].requestFocus();
                        return KeyEventResult.handled;
                      }
                      if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
                        _changeNode.requestFocus();
                        return KeyEventResult.handled;
                      }
                      if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
                        _optionsNode.requestFocus();
                        return KeyEventResult.handled;
                      }
                      if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      TextButton.icon(
                        key: const ValueKey('multiview-change'),
                        focusNode: _changeNode,
                        onPressed: () => _pick(_fullscreen ?? _focused.value),
                        icon: const Icon(Icons.swap_horiz, size: 16),
                        label: Text(
                            'Screen ${(_fullscreen ?? _focused.value) + 1} · ${_session.cells[_fullscreen ?? _focused.value].channel == null ? 'Add channel' : 'Change channel'}',
                            style: const TextStyle(fontSize: 11)),
                      ),
                      TextButton.icon(
                        key: const ValueKey('multiview-options'),
                        focusNode: _optionsNode,
                        onPressed: () =>
                            _actions(_fullscreen ?? _focused.value),
                        icon: const Icon(Icons.tune, size: 15),
                        label: const Text('Options',
                            style: TextStyle(fontSize: 11)),
                      )
                    ])),
              ]))));

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: _leaving,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exit();
        },
        child: Scaffold(
            backgroundColor: const Color(0xFF111820),
            body: LayoutBuilder(builder: (context, box) {
              return Stack(children: [
                Positioned.fill(
                    child: !_ready || _leaving
                        ? Center(
                            child: Text(_leaving
                                ? 'Closing multiview…'
                                : 'Preparing multiview…'))
                        : LayoutBuilder(builder: (_, area) {
                            // Slots come from the layout, so screens can differ
                            // in size; each is still a stable sibling.
                            final slots = _slots(Rect.fromLTWH(
                                0, 0, area.maxWidth, area.maxHeight));
                            return Stack(children: [
                              for (var i = 0; i < _count; i++)
                                Positioned(
                                    left: _fullscreen == i ? 0 : slots[i].left,
                                    top: _fullscreen == i ? 0 : slots[i].top,
                                    width: _fullscreen == i
                                        ? area.maxWidth
                                        : slots[i].width,
                                    height: _fullscreen == i
                                        ? area.maxHeight
                                        : slots[i].height,
                                    child: TickerMode(
                                        enabled: _fullscreen == null ||
                                            _fullscreen == i,
                                        child: ExcludeFocus(
                                            excluding: _fullscreen != null &&
                                                _fullscreen != i,
                                            child: Offstage(
                                                offstage: _fullscreen != null &&
                                                    _fullscreen != i,
                                                child: _cell(i, slots,
                                                    area.biggest)))))
                            ]);
                          })),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: _overlayChrome(
                    nodes: [
                      _back,
                      _layoutNode,
                      _muteNode,
                      _helpNode,
                      _changeNode,
                      _optionsNode
                    ],
                    child: SafeArea(
                        bottom: false, child: _toolbar(box.maxWidth < 600)),
                  ),
                ),
                if (_tv)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _overlayChrome(
                      nodes: [
                        _back,
                        _layoutNode,
                        _muteNode,
                        _helpNode,
                        _changeNode,
                        _optionsNode
                      ],
                      child: _remoteHelp(),
                    ),
                  ),
              ]);
            })),
      );
}

/// Small neutral corner marks indicate remote focus only. Audio selection never
/// draws an outline around a stream, and focus changes only repaint this layer.
class _MultiviewFocusPainter extends CustomPainter {
  _MultiviewFocusPainter(this.focus) : super(repaint: focus);
  final FocusNode focus;
  @override
  void paint(Canvas canvas, Size size) {
    if (!focus.hasFocus) return;
    final pen = Paint()
      ..color = const Color(0xAAB8C4CD)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    const inset = 2.0, length = 9.0;
    final right = size.width - inset, bottom = size.height - inset;
    final path = Path()
      ..moveTo(inset, inset + length)
      ..lineTo(inset, inset)
      ..lineTo(inset + length, inset)
      ..moveTo(right - length, inset)
      ..lineTo(right, inset)
      ..lineTo(right, inset + length)
      ..moveTo(inset, bottom - length)
      ..lineTo(inset, bottom)
      ..lineTo(inset + length, bottom)
      ..moveTo(right - length, bottom)
      ..lineTo(right, bottom)
      ..lineTo(right, bottom - length);
    canvas.drawPath(path, pen);
  }

  @override
  bool shouldRepaint(_MultiviewFocusPainter oldDelegate) =>
      oldDelegate.focus != focus;
}
