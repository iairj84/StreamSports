// Ported from VesperTV (NoXqc/VesperTV) FrameRateProbe.java, GPL-3.0.
// Adapted for StreamSports Multiview refresh-rate matching.
package io.flutter.plugins.videoplayer;

import android.media.MediaFormat;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.Format;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.video.VideoFrameMetadataListener;
import java.util.Arrays;

/**
 * Estimates a live stream's frame rate from the first frames' presentation timestamps. MPEG-TS
 * declares no frame rate, and counting rendered frames takes about 4 seconds; timestamps give an
 * answer within about 0.3 seconds, before the TV can switch display mode.
 */
@OptIn(markerClass = UnstableApi.class)
public final class FrameRateProbe implements VideoFrameMetadataListener {
  /** Frames used for the estimate. */
  private static final int FRAMES = 16;

  private final long[] times = new long[FRAMES];
  private int count;
  private volatile double fps = -1;

  /** Frames per second, or -1 until enough frames were seen. */
  double fps() {
    return fps;
  }

  /**
   * Starts measuring again. Called when frame thinning turns off, so a tile that was thinned
   * while silent reports its full source rate once it becomes audible.
   */
  void reset() {
    count = 0;
    fps = -1;
  }

  @Override
  public void onVideoFrameAboutToBeRendered(
      long presentationTimeUs,
      long releaseTimeNs,
      @NonNull Format format,
      @Nullable MediaFormat mediaFormat) {
    // A seek or restart goes back in time: start over, even after an estimate exists.
    if (count > 0 && presentationTimeUs <= times[count - 1]) reset();
    if (count >= FRAMES) return;
    times[count++] = presentationTimeUs;
    if (count == FRAMES) fps = fromTimes(times);
  }

  /**
   * 1 second over the average gap, leaving out one dropped frame (a gap over 1.6x the median) or
   * a repeated one (under 0.6x). Uneven 50 fps H.264 timestamps (for example 17/23 ms) otherwise
   * make a median-based estimate say 58.8 fps and pick a 60 Hz mode.
   */
  static double fromTimes(long[] t) {
    if (t.length < 2) return -1;
    long[] gaps = new long[t.length - 1];
    for (int i = 1; i < t.length; i++) gaps[i - 1] = t[i] - t[i - 1];
    long[] sorted = gaps.clone();
    Arrays.sort(sorted);
    long median = sorted[sorted.length / 2];
    if (median <= 0) return -1;
    long sum = 0;
    int n = 0;
    for (long g : gaps) {
      if (g * 10 >= median * 6 && g * 10 <= median * 16) {
        sum += g;
        n++;
      }
    }
    return n > 0 && sum > 0 ? 1_000_000.0 * n / sum : -1;
  }
}
