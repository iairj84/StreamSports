package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import androidx.media3.common.Format;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

/** Frame rate from the first frames' timestamps, without a decoder. */
@RunWith(RobolectricTestRunner.class)
public final class FrameRateProbeTest {
  private static long[] even(long startUs, long stepUs, int count) {
    long[] times = new long[count];
    for (int i = 0; i < count; i++) times[i] = startUs + i * stepUs;
    return times;
  }

  private static long[] alternating(long startUs, long shortUs, long longUs, int count) {
    long[] times = new long[count];
    for (int i = 0; i < count; i++) {
      times[i] = i == 0 ? startUs : times[i - 1] + (i % 2 == 1 ? shortUs : longUs);
    }
    return times;
  }

  @Test
  public void fiftyFpsFromEvenAndUnevenTimestamps() {
    assertEquals(50.0, FrameRateProbe.fromTimes(even(0, 20_000, 16)), 0.01);
    // 17/23 ms alternating: the average gap is 20 ms, but a median gap would say 58.8 fps.
    assertEquals(50.0, FrameRateProbe.fromTimes(alternating(0, 17_000, 23_000, 17)), 0.01);
  }

  @Test
  public void oneDroppedFrameDoesNotChangeTheEstimate() {
    long[] times = even(0, 20_000, 16);
    for (int i = 8; i < times.length; i++) times[i] += 20_000; // one 40 ms gap
    assertEquals(50.0, FrameRateProbe.fromTimes(times), 0.3);
  }

  @Test
  public void probeNeedsSixteenFramesAndRestartsOnBackwardTimestamp() {
    FrameRateProbe probe = new FrameRateProbe();
    Format format = new Format.Builder().setSampleMimeType("video/avc").build();
    for (int i = 0; i < 15; i++) {
      probe.onVideoFrameAboutToBeRendered(i * 20_000L, 0, format, null);
    }
    assertEquals(-1.0, probe.fps(), 0.0);
    probe.onVideoFrameAboutToBeRendered(15 * 20_000L, 0, format, null);
    assertTrue(probe.fps() > 49 && probe.fps() < 51);

    // A seek/restart goes back in time: the estimate clears until 16 new frames.
    probe.onVideoFrameAboutToBeRendered(0, 0, format, null);
    for (int i = 1; i < 15; i++) {
      probe.onVideoFrameAboutToBeRendered(i * 33_333L, 0, format, null);
    }
    probe.onVideoFrameAboutToBeRendered(15 * 33_333L, 0, format, null);
    assertTrue(probe.fps() > 29 && probe.fps() < 31);
  }

  @Test
  public void resetLetsItMeasureFullRateAfterThinningTurnsOff() {
    FrameRateProbe probe = new FrameRateProbe();
    Format format = new Format.Builder().setSampleMimeType("video/avc").build();
    // A silent, strongly thinned 60 fps tile looks like 20 fps to the probe.
    for (int i = 0; i < 16; i++) {
      probe.onVideoFrameAboutToBeRendered(i * 50_000L, 0, format, null);
    }
    assertTrue(probe.fps() > 19 && probe.fps() < 21);

    probe.reset();
    assertEquals(-1.0, probe.fps(), 0.0);
    // Once audible and unthinned, the full 60 fps source is measured again.
    for (int i = 0; i < 16; i++) {
      probe.onVideoFrameAboutToBeRendered(i * 16_667L, 0, format, null);
    }
    assertTrue(probe.fps() > 59 && probe.fps() < 61);
  }
}
