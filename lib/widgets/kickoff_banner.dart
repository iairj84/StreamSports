import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../models/sports.dart';
import '../services/kickoff_reminders.dart';
import 'sports_filter_picker.dart' show sportIcon;

/// Top-of-app banner for a followed team's game starting soon.
///
/// Mounted once in the root overlay so it works from any screen. On TVs it is
/// passive text with no buttons: taking focus or arrow keys from the remote
/// would be worse than missing a tap target. On phones and tablets, Watch
/// appears only once channel matching knows a channel.
///
/// Always returns a [Positioned] so the root Stack keeps its alignment.
class KickoffBanner extends StatefulWidget {
  const KickoffBanner({
    super.key,
    required this.reminders,
    required this.hidden,
    required this.isTelevision,
    required this.onWatch,
    this.suspended,
    this.clock,
    this.displayDuration = const Duration(seconds: 15),
  });

  final KickoffReminders reminders;

  /// Settings off or the Sports hub hidden.
  final bool hidden;

  final bool isTelevision;

  /// Opens the reminder's channel. Not called on TV, where no Watch button is
  /// drawn, or when the channel is unknown.
  final void Function(KickoffReminder reminder) onWatch;

  /// While true (Multiview is open), the banner is hidden without counting as
  /// shown or dismissed.
  final ValueListenable<bool>? suspended;

  final DateTime Function()? clock;

  /// How long each game stays on screen before it is marked dismissed.
  final Duration displayDuration;

  @override
  State<KickoffBanner> createState() => _KickoffBannerState();
}

class _KickoffBannerState extends State<KickoffBanner>
    with WidgetsBindingObserver {
  String? _shownKey;
  bool _suspended = false;
  bool _paused = false;
  Timer? _hideTimer;
  Timer? _countdownTimer;

  bool get _blocked => widget.hidden || _suspended || _paused;

  static bool _isPaused(AppLifecycleState? state) =>
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.detached;

  DateTime get _now => widget.clock?.call() ?? DateTime.now();

  KickoffReminder? get _current {
    if (_blocked) return null;
    final active = widget.reminders.active;
    return active.isEmpty ? null : active.first;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _paused = _isPaused(WidgetsBinding.instance.lifecycleState);
    _suspended = widget.suspended?.value ?? false;
    widget.reminders.addListener(_onChanged);
    widget.suspended?.addListener(_onSuspended);
    _syncTimers();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    final paused = _isPaused(state);
    if (paused == _paused) return;
    _paused = paused;
    _syncTimers();
    setState(() {});
  }

  @override
  void didUpdateWidget(KickoffBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.reminders, widget.reminders)) {
      oldWidget.reminders.removeListener(_onChanged);
      widget.reminders.addListener(_onChanged);
    }
    if (!identical(oldWidget.suspended, widget.suspended)) {
      oldWidget.suspended?.removeListener(_onSuspended);
      widget.suspended?.addListener(_onSuspended);
      _suspended = widget.suspended?.value ?? false;
    }
    _syncTimers();
  }

  void _onChanged() {
    if (!mounted) return;
    _syncTimers();
    setState(() {});
  }

  void _onSuspended() {
    if (!mounted) return;
    _suspended = widget.suspended?.value ?? false;
    _syncTimers();
    setState(() {});
  }

  /// Runs the per-game show timer only while that game is actually visible.
  /// A channel arriving later or a rebuild does not reset it.
  void _syncTimers() {
    final current = _current;
    final key = current?.key;
    if (key == _shownKey) return;
    _hideTimer?.cancel();
    _countdownTimer?.cancel();
    _hideTimer = null;
    _countdownTimer = null;
    _shownKey = key;
    if (current == null) return;
    _hideTimer = Timer(widget.displayDuration, () {
      if (!mounted || _blocked) return;
      if (_current?.key == current.key) {
        widget.reminders.dismiss(current);
      }
    });
    _countdownTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.reminders.removeListener(_onChanged);
    widget.suspended?.removeListener(_onSuspended);
    _hideTimer?.cancel();
    _countdownTimer?.cancel();
    super.dispose();
  }

  String _countdown(SportsGame game, DateTime now) {
    final minutes = (game.start.difference(now).inSeconds / 60).ceil();
    if (minutes <= 0) return tr('Kicks off now');
    if (game.league.isField) {
      return tr('Starts in {minutes} min', {'minutes': minutes});
    }
    return tr('Kicks off in {minutes} min', {'minutes': minutes});
  }

  void _watch(KickoffReminder reminder) {
    widget.reminders.dismiss(reminder);
    widget.onWatch(reminder);
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    if (current == null) {
      return const Positioned(
          top: 0, left: 0, right: 0, child: SizedBox.shrink());
    }
    final game = current.game;
    final countdown = _countdown(game, _now);
    const titleColor = Color(0xFFE8ECF2);
    const mutedColor = Color(0xFFB8C0CC);
    const actionColor = Color(0xFF9BD7FF);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Align(
            alignment: Alignment.topCenter,
            child: Semantics(
              liveRegion: true,
              container: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Material(
                  color: const Color(0xF01A1C22),
                  elevation: 6,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                    child: Row(children: [
                      Icon(
                          sportIcon(game.league.espnPath.split('/').first),
                          size: 20,
                          color: mutedColor),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(game.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: titleColor,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            Text(countdown,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: mutedColor, fontSize: 12)),
                          ],
                        ),
                      ),
                      if (!widget.isTelevision && current.channel != null)
                        TextButton(
                          key: const ValueKey('kickoff-watch'),
                          onPressed: () => _watch(current),
                          style: TextButton.styleFrom(
                              foregroundColor: actionColor,
                              visualDensity: VisualDensity.compact),
                          child: Text(tr('Watch')),
                        ),
                      if (!widget.isTelevision)
                        ExcludeFocus(
                          child: IconButton(
                            key: const ValueKey('kickoff-dismiss'),
                            onPressed: () =>
                                widget.reminders.dismiss(current),
                            tooltip: tr('Dismiss'),
                            iconSize: 18,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, color: mutedColor),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
