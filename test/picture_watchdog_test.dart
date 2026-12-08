import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/services/picture_watchdog.dart';

void main() {
  final grace = const Duration(seconds: 10).inMilliseconds;

  test('a playing feed with no picture is dead only after the grace', () {
    final watchdog = PictureWatchdog();

    expect(watchdog.observe(playing: true, picture: false, atMs: 0), isFalse);
    expect(watchdog.observe(playing: true, picture: false, atMs: grace - 1),
        isFalse);
    expect(watchdog.observe(playing: true, picture: false, atMs: grace), isTrue);
    // Still dead: the caller does not have to latch the verdict.
    expect(
        watchdog.observe(playing: true, picture: false, atMs: grace + 1000),
        isTrue);
  });

  test('a picture arrives before the deadline and clears the clock', () {
    final watchdog = PictureWatchdog();

    expect(watchdog.observe(playing: true, picture: false, atMs: 0), isFalse);
    expect(watchdog.observe(playing: true, picture: true, atMs: 6000), isFalse);
    // The full grace again after the picture: a later stall of the picture is
    // not judged against time already spent before it appeared.
    expect(watchdog.observe(playing: true, picture: false, atMs: 7000), isFalse);
    expect(
        watchdog.observe(playing: true, picture: false, atMs: 7000 + grace - 1),
        isFalse);
    expect(watchdog.observe(playing: true, picture: false, atMs: 7000 + grace),
        isTrue);
  });

  test('a stream that is not playing is never called dead for a missing picture',
      () {
    final watchdog = PictureWatchdog();

    // Buffering, connecting and a pause all mean "not yet/not now", and the
    // health phases already name those reasons.
    for (var at = 0; at <= 60000; at += 1000) {
      expect(watchdog.observe(playing: false, picture: false, atMs: at),
          isFalse);
    }
    // Paused time does not add up to a verdict either: after a long pause the
    // clock starts again.
    expect(watchdog.observe(playing: true, picture: false, atMs: 61000), isFalse);
    expect(
        watchdog.observe(playing: true, picture: false, atMs: 61000 + grace),
        isTrue);
  });

  test('reset starts over, so a channel change cannot inherit a verdict', () {
    final watchdog = PictureWatchdog();

    expect(watchdog.observe(playing: true, picture: false, atMs: 0), isFalse);
    expect(watchdog.observe(playing: true, picture: false, atMs: grace), isTrue);

    watchdog.reset();
    expect(
        watchdog.observe(playing: true, picture: false, atMs: grace + 5000),
        isFalse);
  });
}
