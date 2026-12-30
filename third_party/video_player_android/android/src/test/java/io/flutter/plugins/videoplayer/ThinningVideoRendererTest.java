package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

/** The frame saver's credit policy without a real decoder. */
public final class ThinningVideoRendererTest {
  private static boolean skip(
      ThinningVideoRenderer.Thinner thinner,
      boolean enabled,
      boolean strong,
      boolean interlaced,
      double fps,
      boolean keyFrame,
      boolean dependedOn) {
    return thinner.shouldSkip(enabled, strong, interlaced, fps, keyFrame, dependedOn);
  }

  @Test
  public void halfThinningKeepsOneFrameInTwo() {
    ThinningVideoRenderer.Thinner thinner = new ThinningVideoRenderer.Thinner();
    int skipped = 0;
    for (int i = 0; i < 10; i++) {
      if (skip(thinner, true, false, false, 50, false, false)) skipped++;
    }
    assertEquals(5, skipped);
  }

  @Test
  public void strongThinningKeepsOneFrameInThree() {
    ThinningVideoRenderer.Thinner thinner = new ThinningVideoRenderer.Thinner();
    int skipped = 0;
    for (int i = 0; i < 9; i++) {
      if (skip(thinner, true, true, false, 60, false, false)) skipped++;
    }
    assertEquals(6, skipped);
  }

  @Test
  public void keyframesAndReferencedFramesAreNeverSkipped() {
    ThinningVideoRenderer.Thinner thinner = new ThinningVideoRenderer.Thinner();
    for (int i = 0; i < 20; i++) {
      assertFalse(skip(thinner, true, false, false, 50, true, true));
      assertFalse(skip(thinner, true, false, false, 50, false, true));
    }
  }

  @Test
  public void disabledInterlacedAndLowFrameRateStreamsAreUntouched() {
    ThinningVideoRenderer.Thinner thinner = new ThinningVideoRenderer.Thinner();
    // Build some credit first, then prove every gate leaves frames alone and resets the credit.
    assertTrue(skip(thinner, true, false, false, 50, false, false));
    assertFalse(skip(thinner, false, false, false, 50, false, false));
    assertFalse(skip(thinner, true, false, true, 50, false, false));
    assertFalse(skip(thinner, true, false, false, 40, false, false));
    assertFalse(skip(thinner, true, false, false, 25, false, false));
    // Re-enabled: the first frame is skippable again, not the second of an old pair.
    assertTrue(skip(thinner, true, false, false, 50, false, false));
    assertFalse(skip(thinner, true, false, false, 50, false, false));
  }

  private static byte[] hevcSps(int flagsByte) {
    byte[] nal = new byte[2 + 7 + 4];
    nal[0] = (byte) (33 << 1);
    nal[1] = 0x01;
    nal[2] = 0x01; // vps_id 0, max_sub_layers_minus1 0, temporal nesting 1
    nal[3] = 0x01; // profile_space 0, tier 0, profile_idc 1
    nal[8] = (byte) flagsByte; // progressive bit 7, interlaced bit 6
    return nal;
  }

  @Test
  public void interlacedOrUnknownHevcSpsIsNeverThinned() {
    assertFalse(ThinningVideoRenderer.interlacedHevcSps(hevcSps(0x80)));
    assertTrue(ThinningVideoRenderer.interlacedHevcSps(hevcSps(0x40)));
    assertTrue(ThinningVideoRenderer.interlacedHevcSps(hevcSps(0xC0)));
    assertTrue(ThinningVideoRenderer.interlacedHevcSps(hevcSps(0x00)));
    assertTrue(ThinningVideoRenderer.interlacedHevcSps(new byte[] {0x42, 0x01}));
    // A non-SPS NAL (type 1) is unreadable: do not thin.
    assertTrue(
        ThinningVideoRenderer.interlacedHevcSps(
            new byte[] {0x02, 0x01, 1, 1, 0, 0, 0, 0, (byte) 0x80}));
    // Emulation-prevention bytes are removed before reading the SPS flags.
    assertFalse(
        ThinningVideoRenderer.interlacedHevcSps(
            new byte[] {0x42, 0x01, 0x01, 0x01, 0, 0, 3, 0, 0, (byte) 0x80}));
  }

  @Test
  public void frameThinningSwitchAndCounterAreShared() {
    FrameThinning thinning = new FrameThinning();
    assertFalse(thinning.isOn());
    assertFalse(thinning.isStrong());
    assertEquals(0, thinning.thinned());
    thinning.setOn(true);
    thinning.setStrong(true);
    thinning.countThinned();
    thinning.countThinned();
    assertTrue(thinning.isOn());
    assertTrue(thinning.isStrong());
    assertEquals(2, thinning.thinned());
  }
}
