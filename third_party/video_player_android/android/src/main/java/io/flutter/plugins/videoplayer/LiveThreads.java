// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Ported from VesperTV (GPL-3.0-only); adapted for StreamSports under the
// repository LICENSE (GNU GPL v3). See third_party/video_player_android/PATCHES.md.
package io.flutter.plugins.videoplayer;

import android.os.Process;

/**
 * The threads that take a live channel off the network run at the video's priority.
 *
 * <p>They ran at the normal one (0) while Dart's workers have the screen's (-10, from the main
 * thread that made them): with a guide or a playlist being read, a 4K channel's data waited on the
 * box unread (1-2 MB) and the picture ran dry at its start.
 */
final class LiveThreads {
  private LiveThreads() {}

  /** The calling thread, from now on. */
  static void first() {
    try {
      Process.setThreadPriority(Process.THREAD_PRIORITY_VIDEO);
    } catch (RuntimeException ignored) {
      // Not allowed here: as before.
    }
  }
}
