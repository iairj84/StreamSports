/// Decides when a stream that reports itself as playing has produced no
/// picture for long enough to call the feed dead.
///
/// Some providers sell a channel whose playlist entry is valid and whose
/// player reaches READY while nothing is ever drawn — an audio-only stub, or a
/// video track whose decoder outputs no frame. That is the black screen that
/// "works": the app has no error to react to, so it sits on black until the
/// viewer gives up. The evidence (video format present, rendered frame count)
/// comes from the decoder, and this rule turns it into a verdict.
///
/// Pure and clock-free: the caller hands in samples and the time, exactly like
/// [BufferingFailoverWatcher], so a channel change, a pause and a real dead
/// feed are told apart by the caller. [picture] must be true when there is no
/// evidence either way (before the first native sample), because a feed is only
/// called dead on positive proof.
///
/// Deliberately limited to a *missing* picture: a provider that sends a real
/// black (or "no signal") video loop renders frames like any other stream, and
/// no counter can tell that apart from a dark scene. Only pixel inspection of
/// the decoder output could, and this player draws into a Flutter texture that
/// exposes none.
class PictureWatchdog {
  PictureWatchdog({this.grace = const Duration(seconds: 10)});

  /// How long a playing stream may go without a picture before it counts as
  /// dead. Long enough for a slow first keyframe, short enough that a viewer
  /// does not sit on black for an ad break's worth of time.
  final Duration grace;

  int? _blankSince;

  /// Start over — a new stream, or a seek that may bring a new decoder.
  void reset() => _blankSince = null;

  /// Feed every health update. True once the picture has been missing for
  /// [grace], and again on every later update while it still is, so the caller
  /// does not need to latch the verdict itself.
  bool observe({
    required bool playing,
    required bool picture,
    required int atMs,
  }) {
    if (!playing || picture) {
      _blankSince = null;
      return false;
    }
    final since = _blankSince ??= atMs;
    return atMs - since >= grace.inMilliseconds;
  }
}
