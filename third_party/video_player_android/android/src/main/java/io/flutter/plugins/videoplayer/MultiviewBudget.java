// VesperTV patch: Multiview grid limits (track selection and per-tile buffer).
package io.flutter.plugins.videoplayer;

import android.content.Context;
import androidx.annotation.NonNull;
import androidx.annotation.OptIn;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;

/**
 * Limits for Multiview grid players. Each tile gets a track budget and a per-tile buffer cap.
 *
 * <p>Track constraints only select existing adaptive variants; they never transcode, open another
 * connection, or affect a fixed-quality feed (which has a single video track).
 */
@OptIn(markerClass = UnstableApi.class)
public final class MultiviewBudget {
  private MultiviewBudget() {}

  private static final int FOUR_TILE_WIDTH = 960;
  private static final int FOUR_TILE_HEIGHT = 540;
  private static final int FOUR_TILE_FRAME_RATE = 30;
  private static final int TWO_TILE_WIDTH = 1920;
  private static final int TWO_TILE_HEIGHT = 1080;
  private static final int NO_FRAME_RATE_CAP = Integer.MAX_VALUE;

  /** Enough for ~3-5 s of a 4K/high-bitrate feed; used on small-RAM devices. */
  private static final int SMALL_DEVICE_BYTES = 16 * 1024 * 1024;

  /** A larger device keeps the 4 s resume threshold well inside the byte cap. */
  private static final int DEVICE_BYTES = 32 * 1024 * 1024;

  /**
   * Track limits for {@code screens} visible tiles (four or more keeps the four-tile budget).
   *
   * <p>Two screens get 1080p at the feed's own frame rate. The old 720p/30 limit made a 50 fps
   * adaptive feed switch to its 25/30 fps rendition (regular judder) and helped no fixed stream.
   * Four tiles still share decoders and the GPU, so they keep the lighter 540p/30 budget.
   */
  public static void apply(@NonNull DefaultTrackSelector selector, int screens) {
    boolean fourUp = screens >= 4;
    int width = fourUp ? FOUR_TILE_WIDTH : TWO_TILE_WIDTH;
    int height = fourUp ? FOUR_TILE_HEIGHT : TWO_TILE_HEIGHT;
    int frameRate = fourUp ? FOUR_TILE_FRAME_RATE : NO_FRAME_RATE_CAP;
    var current = selector.getParameters();
    if (current.maxVideoWidth == width && current.maxVideoHeight == height
        && current.maxVideoFrameRate == frameRate) return;
    selector.setParameters(current.buildUpon()
        .setMaxVideoSize(width, height).setMaxVideoFrameRate(frameRate));
  }

  /**
   * Byte cap for one grid player's buffer; every tile gets one even on a large-RAM device.
   * Small-RAM devices keep 16 MB (Android low-RAM flag or under 2.5 GB total RAM).
   */
  public static int gridPlayerBytes(@NonNull Context context) {
    return BufferBudget.isSmallDevice(context) ? SMALL_DEVICE_BYTES : DEVICE_BYTES;
  }
}
