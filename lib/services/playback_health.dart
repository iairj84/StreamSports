import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:video_player_hdr/video_player_hdr.dart';
import 'picture_watchdog.dart';
import 'playback_timeline.dart';
import 'subtitle_tracks.dart';

enum StreamPhase {
  idle,
  connecting,
  buffering,
  recovering,
  playing,
  paused,
  suppressed,
  failed,

  /// Playing — the clock moves and audio may be fine — but nothing is being
  /// drawn. See [PictureWatchdog]: the provider's black-screen placeholder.
  noPicture
}

/// How many times the picture stopped while the stream was meant to be
/// playing, and for how long in total. Pure and clock-free: the caller hands
/// in the samples, so a channel change, a paused player and a real stall are
/// told apart by the caller rather than guessed here.
class StallCounter {
  int count = 0;

  /// Completed stall time only. A stall still running is added by
  /// [totalMsAt].
  int totalMs = 0;
  int? _startedAt;

  /// [stalled] is the player's own "waiting for data" state. Repeated samples
  /// inside one stall do not count twice; leaving it closes the stall.
  void observe({required bool stalled, required int atMs}) {
    if (stalled) {
      if (_startedAt == null) {
        count++;
        _startedAt = atMs;
      }
    } else if (_startedAt case final startedAt?) {
      totalMs += atMs - startedAt;
      _startedAt = null;
    }
  }

  /// Completed time plus the stall in progress at [atMs].
  int totalMsAt(int atMs) =>
      totalMs + (_startedAt == null ? 0 : atMs - _startedAt!);

  void reset() {
    count = 0;
    totalMs = 0;
    _startedAt = null;
  }
}

/// Whether a published phase is a stall: the picture stopped while the stream
/// was meant to be playing. Connecting is a first start and recovery has its
/// own evidence in the health fields, so neither is counted here.
bool isStallPhase(StreamPhase phase) => phase == StreamPhase.buffering;

/// Whether the player measured PCM and has heard nothing above the noise floor
/// for [minSilentMs].
///
/// False whenever there is no evidence: a passthrough bitstream (AC3, E-AC3)
/// never reaches an audio processor, a stream with no audio track produces no
/// samples, and a player build without the meter reports no `audioPcm` at all.
/// A channel that cannot be measured must never be called silent.
bool audioIsSilent(Map<String, dynamic>? native, {int minSilentMs = 2000}) {
  if (native == null || native['audioPcm'] != true) return false;
  final silent = native['audioSilentMs'];
  return silent is num && silent >= minSilentMs;
}

@immutable
class StreamHealth {
  const StreamHealth(this.phase,
      {this.seconds = 0,
      this.bufferSeconds = 0,
      this.attempt = 0,
      this.maxAttempts = 3,
      this.retrySeconds = 0,
      this.refilling = false,
      this.stalls = 0,
      this.stallSeconds = 0,
      this.error,
      this.detail,
      this.noSound = false});
  final StreamPhase phase;
  final bool refilling;
  final int seconds, bufferSeconds, attempt, maxAttempts, retrySeconds;

  /// Session counters — across channel changes, not per stream: "it keeps
  /// buffering" is a complaint about the evening, not about one channel.
  final int stalls, stallSeconds;
  final String? error, detail;

  /// True when the feed was judged dead for sending silence rather than for
  /// drawing nothing, so the card can say "no sound" instead of "no picture".
  final bool noSound;
  @override
  bool operator ==(Object other) =>
      other is StreamHealth &&
      other.phase == phase &&
      other.seconds == seconds &&
      other.bufferSeconds == bufferSeconds &&
      other.attempt == attempt &&
      other.maxAttempts == maxAttempts &&
      other.retrySeconds == retrySeconds &&
      other.refilling == refilling &&
      other.stalls == stalls &&
      other.stallSeconds == stallSeconds &&
      other.error == error &&
      other.detail == detail &&
      other.noSound == noSound;
  @override
  int get hashCode => Object.hash(phase, seconds, bufferSeconds, attempt,
      maxAttempts, retrySeconds, refilling, stalls, stallSeconds, error, detail,
      noSound);
}

class PlaybackHealthBridge {
  static final _intent = Expando<bool>();
  static void rememberIntent(
      VideoPlayerHdrController controller, bool playing) {
    _intent[controller] = playing;
  }

  static bool? intendedPlaying(VideoPlayerHdrController controller) =>
      _intent[controller];
  static Future<Map<String, dynamic>?> read(
      VideoPlayerHdrController controller) async {
    if (SubtitleTracks.playerIdOf(controller) < 0) return null;
    try {
      final data = await PlaybackTimelineBridge.channel
          .invokeMapMethod<String, dynamic>('health', {
        'playerId': SubtitleTracks.playerIdOf(controller)
      }).timeout(const Duration(seconds: 1));
      if (data?['playWhenReady'] is bool) {
        _intent[controller] = data!['playWhenReady'] as bool;
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> configure(
      VideoPlayerHdrController controller, bool live) async {
    if (SubtitleTracks.playerIdOf(controller) < 0) return false;
    try {
      return await PlaybackTimelineBridge.channel.invokeMethod<bool>(
              'configureRecovery', {
            'playerId': SubtitleTracks.playerIdOf(controller),
            'live': live
          }).timeout(const Duration(seconds: 1)) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

/// One lightweight status sampler for the shared player, not one per preview.
/// The native watchdog owns recovery (also while Flutter is backgrounded).
/// This notifier only rebuilds the small status overlay, never the Sports Hub.
class PlaybackHealthMonitor extends ValueNotifier<StreamHealth> {
  PlaybackHealthMonitor() : super(const StreamHealth(StreamPhase.idle));
  VideoPlayerHdrController? _controller;
  Timer? _timer;
  final _clock = Stopwatch()..start();
  Map<String, dynamic>? _native;
  bool _live = false, _configured = false, _reading = false, _disposed = false;
  int _generation = 0, _phaseAt = 0;
  Object? _flags;
  String? _error, _reconnecting;
  double lastVolume = 1;
  String? get lastFailure => _native?['lastFailure'] as String?;

  /// Session stall evidence, fed from every published phase so it covers the
  /// whole run rather than the seconds the info panel happens to be open.
  final StallCounter _stalls = StallCounter();

  /// Positive-evidence check for a feed that plays without a picture.
  final _picture = PictureWatchdog();

  /// The same check for sound, and the one that catches the commonest dead
  /// feed of all: a provider placeholder that keeps decoding a black slide
  /// (the picture counters climb, so nothing there ever looks wrong) while
  /// sending nothing audible. Ten seconds, the same as the picture rule: a
  /// placeholder is silent from its first frame, so there is nothing to wait
  /// for, and the master switch is the way out if a genuinely quiet passage
  /// is ever read this way.
  final _silence = PictureWatchdog(grace: const Duration(seconds: 10));

  /// Whether the verdict in hand rests on silence rather than a missing
  /// picture, so the card names the fault that was actually found.
  bool _silentOnly = false;

  /// Whether the no-picture verdict may be reached at all — Settings >
  /// Playback's master switch, off by default so a viewer whose feed it reads
  /// wrongly can stop it for every channel at once. While false the watchdog
  /// never runs and the phase stays whatever the stream is really doing.
  bool get noPictureEnabled => _noPictureEnabled;
  bool _noPictureEnabled = false;
  set noPictureEnabled(bool value) {
    if (value == _noPictureEnabled) return;
    _noPictureEnabled = value;
    _picture.reset();
    _silence.reset();
    _publish();
  }

  /// Set while the stream in hand is a music or radio feed the viewer asked
  /// to keep playing despite drawing nothing (Settings > Playback, and only
  /// while [noPictureEnabled]). The watchdog is then held back entirely, so
  /// the phase stays [StreamPhase.playing] and no failover is offered for a
  /// channel that works as intended.
  bool get pictureExempt => _pictureExempt;
  bool _pictureExempt = false;
  set pictureExempt(bool value) {
    if (value == _pictureExempt) return;
    _pictureExempt = value;
    _picture.reset();
    _silence.reset();
    _publish();
  }
  int get stallCount => _stalls.count;
  int get stallMillis => _stalls.totalMsAt(_clock.elapsedMilliseconds);
  void resetStalls() => _stalls.reset();

  void attach(VideoPlayerHdrController? controller, {required bool live}) {
    _controller?.removeListener(_changed);
    _timer?.cancel();
    _generation++;
    _controller = controller;
    _live = live;
    _picture.reset();
    _native = null;
    _configured = false;
    _flags = null;
    _phaseAt = _clock.elapsedMilliseconds;
    if (controller?.value.isInitialized == true &&
        !controller!.value.hasError) {
      lastVolume = controller.value.volume;
    }
    controller?.addListener(_changed);
    if (controller != null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    }
    _publish();
  }

  void updateExternal(String? error, String? reconnecting) {
    _error = error;
    _reconnecting = reconnecting;
    _publish();
  }

  void _changed() {
    final v = _controller?.value;
    if (v?.isInitialized == true && !v!.hasError) lastVolume = v.volume;
    final flags =
        (v?.isInitialized, v?.isBuffering, v?.isPlaying, v?.errorDescription);
    if (flags == _flags) return;
    _flags = flags;
    _publish();
  }

  Future<void> _poll() async {
    final c = _controller;
    if (_disposed || c == null || _reading) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null &&
        lifecycle != AppLifecycleState.resumed &&
        lifecycle != AppLifecycleState.inactive) {
      return;
    }
    _reading = true;
    final generation = _generation;
    if (!_configured) {
      final configured = await PlaybackHealthBridge.configure(c, _live);
      if (_disposed || generation != _generation) {
        _reading = false;
        return;
      }
      _configured = configured;
    }
    final data = await PlaybackHealthBridge.read(c);
    _reading = false;
    if (_disposed || generation != _generation) return;
    _native = data;
    _publish();
  }

  /// Whether the decoder has put a frame on screen for the current stream.
  ///
  /// True when there is no evidence either way: [native] is null before the
  /// first sample, and a plugin build without these fields must not turn a
  /// healthy channel into a dead one. An audio-only stream reports no video
  /// format, and a video track whose decoder never outputs a frame reports
  /// zero rendered frames — both are the black screen with nothing behind it.
  bool get _hasPicture {
    final native = _native;
    if (native == null) return true;
    if (native['hasVideo'] != true) return false;
    return ((native['videoFrames'] as num?) ?? 0) > 0;
  }

  void _publish() {
    if (_disposed) return;
    final v = _controller?.value;
    final native = _native;
    final error = _error ??
        v?.errorDescription ??
        (native?['failed'] == true
            ? (native?['lastFailure'] as String?)
            : null);
    final now = _clock.elapsedMilliseconds;
    var phase = StreamPhase.idle;
    if (error != null) {
      phase = StreamPhase.failed;
    } else if (_reconnecting != null) {
      phase = StreamPhase.recovering;
    } else if (v == null) {
      phase = StreamPhase.idle;
    } else if (v.isInitialized && native?['playWhenReady'] == false) {
      phase = StreamPhase.paused;
    } else if (native?['recovering'] == true) {
      phase = StreamPhase.recovering;
    } else if (!v.isInitialized) {
      phase = StreamPhase.connecting;
    } else if ((native?['suppression'] as num? ?? 0) != 0) {
      phase = StreamPhase.suppressed;
    } else if (v.isBuffering ||
        native?['state'] == 2 ||
        (native?['playWhenReady'] == true && native?['playing'] == false)) {
      phase = StreamPhase.buffering;
    } else if (v.isPlaying || native?['playing'] == true) {
      phase = StreamPhase.playing;
    } else {
      phase = StreamPhase.paused;
    }
    // A feed can report READY and "playing" while nothing is ever drawn, which
    // is the black screen that sells as a working channel. Only when playing —
    // a buffering or paused stream is missing its picture for a reason the
    // other phases already name — and only on native evidence, so an older
    // plugin build or a failed health read never invents a dead feed.
    if (_noPictureEnabled && !_pictureExempt) {
      final playing = phase == StreamPhase.playing;
      if (_picture.observe(
          playing: playing, picture: _hasPicture, atMs: now)) {
        phase = StreamPhase.noPicture;
        _silentOnly = false;
      } else if (_silence.observe(
          playing: playing,
          picture: !audioIsSilent(native),
          atMs: now)) {
        // Nothing to watch is the same dead feed whether the gap is pixels or
        // sound; only the wording on the card differs.
        phase = StreamPhase.noPicture;
        _silentOnly = true;
      }
    }
    if (phase != value.phase) _phaseAt = now;
    // A stall is the picture stopping while the stream was meant to play, so
    // only the buffering phase counts — connecting is a first start, and a
    // recovery has its own evidence in the health fields.
    _stalls.observe(stalled: isStallPhase(phase), atMs: now);
    final waiting = phase == StreamPhase.connecting ||
        phase == StreamPhase.buffering ||
        phase == StreamPhase.recovering;
    // How long the viewer has been looking at this, for the status card.
    final held = waiting || phase == StreamPhase.noPicture;
    final candidate = StreamHealth(phase,
        seconds: held ? (now - _phaseAt) ~/ 1000 : 0,
        bufferSeconds:
            waiting ? ((native?['bufferedMs'] as num? ?? 0) / 1000).floor() : 0,
        attempt: phase == StreamPhase.recovering
            ? (native?['attempt'] as num? ?? 0).toInt()
            : 0,
        maxAttempts: (native?['maxAttempts'] as num? ?? 3).toInt(),
        retrySeconds:
            waiting ? ((native?['retryInMs'] as num? ?? 0) / 1000).ceil() : 0,
        refilling: waiting && native?['refilling'] == true,
        stalls: _stalls.count,
        stallSeconds: _stalls.totalMsAt(now) ~/ 1000,
        error: error,
        detail: _reconnecting ?? (native?['lastFailure'] as String?),
        noSound: phase == StreamPhase.noPicture && _silentOnly);
    if (candidate != value) value = candidate;
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    _controller?.removeListener(_changed);
    _clock.stop();
    super.dispose();
  }
}
