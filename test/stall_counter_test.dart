import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/playback_health.dart';
import 'package:nox_iptv/widgets/player_chrome.dart';
import 'package:nox_iptv/widgets/player_stream_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('repeated samples inside one stall count once and time it', () {
    final counter = StallCounter();
    counter.observe(stalled: false, atMs: 0);
    counter.observe(stalled: true, atMs: 1000);
    counter.observe(stalled: true, atMs: 2000);
    expect(counter.count, 1, reason: 'one stall, sampled twice');
    expect(counter.totalMsAt(5000), 4000, reason: 'still running');
    counter.observe(stalled: false, atMs: 6000);
    expect(counter.totalMs, 5000);
    expect(counter.totalMsAt(9000), 5000,
        reason: 'a finished stall stops growing');
  });

  test('two stalls add up, and reset clears the session', () {
    final counter = StallCounter();
    counter.observe(stalled: true, atMs: 0);
    counter.observe(stalled: false, atMs: 2000);
    counter.observe(stalled: true, atMs: 7000);
    counter.observe(stalled: false, atMs: 11000);
    expect(counter.count, 2);
    expect(counter.totalMs, 6000);

    counter.reset();
    expect(counter.count, 0);
    expect(counter.totalMsAt(50000), 0);
  });

  test('only buffering counts as a stall for the session counters', () {
    expect(isStallPhase(StreamPhase.buffering), isTrue);
    for (final phase in [
      StreamPhase.connecting,
      StreamPhase.recovering,
      StreamPhase.playing,
      StreamPhase.paused,
      StreamPhase.idle,
    ]) {
      expect(isStallPhase(phase), isFalse, reason: '$phase is not a stall');
    }
  });

  test('the readout says None until something has actually stalled', () {
    expect(stallFields(const StreamHealth(StreamPhase.playing)), [
      ('Stalls (session)', 'None'),
      ('Stalled total', 'None'),
    ]);

    final stalled = stallFields(
        const StreamHealth(StreamPhase.buffering, stalls: 3, stallSeconds: 95));
    expect(stalled.first.$1, 'Stalls (session)');
    expect(stalled.first.$2, '3');
    expect(stalled.last.$1, 'Stalled total');
    expect(stalled.last.$2, playerTime(95000));
  });

  test('health equality follows the stall counters', () {
    expect(const StreamHealth(StreamPhase.playing, stalls: 1),
        isNot(const StreamHealth(StreamPhase.playing)));
    expect(
        const StreamHealth(StreamPhase.playing, stalls: 1, stallSeconds: 4),
        const StreamHealth(StreamPhase.playing, stalls: 1, stallSeconds: 4));
  });
}
