import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/services/playback_health.dart';

void main() {
  Map<String, dynamic> measured(int silentMs) =>
      {'audioPcm': true, 'audioSilentMs': silentMs};

  test('silence is only claimed when PCM was actually measured', () {
    // No native sample yet: no evidence, so no verdict.
    expect(silentTooLong(playing: true, native: null), isFalse);
    // A passthrough bitstream (AC3/E-AC3) never reaches the meter.
    expect(
        silentTooLong(
            playing: true,
            native: {'audioPcm': false, 'audioSilentMs': 600000}),
        isFalse);
    // A player build without the meter reports no audioPcm at all.
    expect(
        silentTooLong(playing: true, native: {'audioSilentMs': 600000}),
        isFalse);
    // A missing count is not silence either.
    expect(silentTooLong(playing: true, native: {'audioPcm': true}), isFalse);
    expect(silentTooLong(playing: true, native: measured(-1)), isFalse);
  });

  test('one ten-second grace, with nothing in front of it', () {
    // The meter already reports how long the sound has been gone, so the
    // verdict is this boundary and nothing else: no two-second "is it quiet
    // right now?" check that would push the card to twelve seconds.
    expect(kSilenceGrace, const Duration(seconds: 10));
    expect(silentTooLong(playing: true, native: measured(0)), isFalse);
    expect(silentTooLong(playing: true, native: measured(1999)), isFalse);
    expect(silentTooLong(playing: true, native: measured(9000)), isFalse);
    expect(silentTooLong(playing: true, native: measured(9999)), isFalse);
    expect(silentTooLong(playing: true, native: measured(10000)), isTrue);
    expect(silentTooLong(playing: true, native: measured(60000)), isTrue);
  });

  test('a stream that is not playing is never called silent', () {
    // Buffering, connecting and a pause have their own reasons and their own
    // cards; silence only counts while the stream claims to be playing.
    expect(silentTooLong(playing: false, native: measured(60000)), isFalse);
  });
}
