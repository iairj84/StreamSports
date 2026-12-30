// Ported from VesperTV (NoXqc/VesperTV) DisplayModes.kt's DisplayModePicker, GPL-3.0.
// Adapted for StreamSports Multiview: refresh rate only, 50/60 Hz families.
package io.flutter.plugins.videoplayer;

import java.util.List;

/**
 * Chooses a display mode for one Multiview stream's rate without changing display resolution.
 *
 * <p>Only broadcast 50/60 Hz families switch: 25/50 fps to 50 Hz, 30/60/59.94 fps to 60/59.94 Hz.
 * Film 24p stays on the current mode, since many TVs dislike 24 Hz and one small tile does not
 * justify a mode switch.
 */
final class DisplayModePolicy {
  private DisplayModePolicy() {}

  private static final double[] STANDARD_RATES = {
    23.976, 24.0, 25.0, 29.97, 30.0, 50.0, 59.94, 60.0
  };

  static final class Mode {
    final int id;
    final int width;
    final int height;
    final double refresh;

    Mode(int id, int width, int height, double refresh) {
      this.id = id;
      this.width = width;
      this.height = height;
      this.refresh = refresh;
    }
  }

  /** The broadcast/film rate a measured fps is closest to, or 0 when it is not near one. */
  static double snap(double fps) {
    if (fps <= 0) return 0;
    double best = 0;
    double bestDelta = Double.MAX_VALUE;
    for (double rate : STANDARD_RATES) {
      double delta = Math.abs(rate - fps);
      if (delta < bestDelta) {
        bestDelta = delta;
        best = rate;
      }
    }
    return bestDelta <= 1.0 ? best : 0;
  }

  /**
   * Returns the display mode id to request, or -1 to leave the display alone. The returned mode
   * always has the current mode's width and height.
   */
  static int pick(List<Mode> modes, Mode current, double fps) {
    if (modes.isEmpty() || current == null) return -1;
    double video = snap(fps);
    if (video <= 0) return -1;
    double wanted;
    if (video == 25.0 || video == 50.0) {
      wanted = 50.0;
    } else if (video == 29.97 || video == 59.94) {
      wanted = 59.94;
    } else if (video == 30.0 || video == 60.0) {
      wanted = 60.0;
    } else {
      return -1;
    }

    Mode chosen = null;
    int chosenMultiple = Integer.MAX_VALUE;
    double chosenDelta = Double.MAX_VALUE;
    for (Mode mode : modes) {
      if (mode.width != current.width || mode.height != current.height) continue;
      for (int multiple = 1; multiple <= 5; multiple++) {
        double rate = mode.refresh / multiple;
        double delta = Math.abs(rate - wanted);
        if (delta > wanted * 0.002 + 0.06) continue;
        if (chosen == null
            || multiple < chosenMultiple
            || (multiple == chosenMultiple && delta < chosenDelta)) {
          chosen = mode;
          chosenMultiple = multiple;
          chosenDelta = delta;
        }
      }
    }
    return chosen == null ? -1 : chosen.id;
  }
}
