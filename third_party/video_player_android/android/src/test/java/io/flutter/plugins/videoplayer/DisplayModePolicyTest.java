package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;

import java.util.List;
import org.junit.Test;

/** Refresh-rate mode choice for Multiview, kept free of Android types. */
public final class DisplayModePolicyTest {
  private static DisplayModePolicy.Mode mode(int id, int width, int height, double refresh) {
    return new DisplayModePolicy.Mode(id, width, height, refresh);
  }

  @Test
  public void fiftyFpsChoosesFiftyHertzAtTheCurrentResolution() {
    DisplayModePolicy.Mode current = mode(1, 1920, 1080, 60.0);
    List<DisplayModePolicy.Mode> modes =
        List.of(
            current,
            mode(2, 1920, 1080, 50.0),
            mode(3, 1920, 1080, 100.0),
            mode(4, 3840, 2160, 50.0));
    assertEquals(2, DisplayModePolicy.pick(modes, current, 49.87));
    assertEquals(2, DisplayModePolicy.pick(modes, current, 25.0));
  }

  @Test
  public void sixtyAndFiftyNineNineFourChooseTheSixtyFamily() {
    DisplayModePolicy.Mode current = mode(1, 1920, 1080, 50.0);
    List<DisplayModePolicy.Mode> modes =
        List.of(
            current,
            mode(2, 1920, 1080, 59.94),
            mode(3, 1920, 1080, 60.0));
    assertEquals(2, DisplayModePolicy.pick(modes, current, 59.94));
    assertEquals(3, DisplayModePolicy.pick(modes, current, 60.0));
    assertEquals(3, DisplayModePolicy.pick(modes, current, 30.0));
  }

  @Test
  public void filmAndUnknownRatesLeaveTheDisplayAlone() {
    DisplayModePolicy.Mode current = mode(1, 1920, 1080, 60.0);
    List<DisplayModePolicy.Mode> modes =
        List.of(current, mode(2, 1920, 1080, 24.0), mode(3, 1920, 1080, 50.0));
    assertEquals(-1, DisplayModePolicy.pick(modes, current, 24.0));
    assertEquals(-1, DisplayModePolicy.pick(modes, current, 23.976));
    assertEquals(-1, DisplayModePolicy.pick(modes, current, 12.5));
    assertEquals(-1, DisplayModePolicy.pick(modes, current, 0));
  }

  @Test
  public void missingModeAtTheCurrentResolutionIsNoChange() {
    DisplayModePolicy.Mode current = mode(1, 1280, 720, 60.0);
    List<DisplayModePolicy.Mode> modes = List.of(mode(2, 1920, 1080, 50.0));
    assertEquals(-1, DisplayModePolicy.pick(modes, current, 50.0));
    assertEquals(-1, DisplayModePolicy.pick(List.of(), current, 50.0));
    assertEquals(-1, DisplayModePolicy.pick(List.of(current), null, 50.0));
  }
}
