import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/services/playback_health.dart';

void main() {
  test('silence is only claimed when PCM was actually measured', () {
    // No native sample yet: no evidence, so no verdict.
    expect(audioIsSilent(null), isFalse);
    // A passthrough bitstream (AC3/E-AC3) never reaches the meter.
    expect(audioIsSilent({'audioPcm': false, 'audioSilentMs': 600000}), isFalse);
    // A player build without the meter reports no audioPcm at all.
    expect(audioIsSilent({'audioSilentMs': 600000}), isFalse);
    // Measured, but only quiet for a moment: a real broadcast does that.
    expect(audioIsSilent({'audioPcm': true, 'audioSilentMs': 400}), isFalse);
    expect(audioIsSilent({'audioPcm': true, 'audioSilentMs': 2500}), isTrue);
    // A missing count is not silence either.
    expect(audioIsSilent({'audioPcm': true}), isFalse);
  });
}
