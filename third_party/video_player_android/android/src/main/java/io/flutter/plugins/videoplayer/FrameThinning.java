// Ported from VesperTV (NoXqc/VesperTV) FrameThinning.java, GPL-3.0.
// Adapted for StreamSports Multiview's frame saver (see ThinningVideoRenderer).
package io.flutter.plugins.videoplayer;

import java.util.concurrent.atomic.AtomicLong;

/**
 * Switch and counter shared by Dart ({@code PlaybackTimelineBridge.setFrameThinning}) and one
 * Multiview player's {@link ThinningVideoRenderer}.
 */
public final class FrameThinning {
  private volatile boolean on;
  private volatile boolean strong;
  private final AtomicLong thinned = new AtomicLong();

  public void setOn(boolean value) {
    on = value;
  }

  /**
   * Keep 1 skippable frame in 3 instead of 1 in 2. Used for 3-4 silent screens so the screen with
   * the sound keeps its own frames.
   */
  public void setStrong(boolean value) {
    strong = value;
  }

  public boolean isStrong() {
    return strong;
  }

  public boolean isOn() {
    return on;
  }

  /** Frames skipped before decoding since the player was created. */
  public long thinned() {
    return thinned.get();
  }

  void countThinned() {
    thinned.incrementAndGet();
  }
}
