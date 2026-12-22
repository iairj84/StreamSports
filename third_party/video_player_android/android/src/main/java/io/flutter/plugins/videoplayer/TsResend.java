// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Ported from VesperTV (GPL-3.0-only); adapted for StreamSports under the
// repository LICENSE (GNU GPL v3). See third_party/video_player_android/PATCHES.md.
// VesperTV patch: a live MPEG-TS stream reopened by us (a dropped connection)
// doesn't play its resent part twice. The provider's server resends its buffer
// to a new connection (~8-30 s), starting that far back on the same clock. After
// our own reopen, each stream (PID) drops its packets until its decode time
// (DTS, else PTS; PCR for a PID without PES) passes the last one received before
// the drop; the stream then continues where it stopped.
//
// Only a small step back is a resend: a first time more than MAX_BACK_90K behind,
// or any time ahead, opens that PID at once (an encoder restart with another
// clock, a gap). PIDs the old stream didn't have are never held.
package io.flutter.plugins.videoplayer;

import android.util.Log;
import androidx.annotation.NonNull;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;

final class TsResend {
  static final String TAG = "VesperReopen";
  private static final int TS = 188;
  private static final long WRAP = 1L << 33;
  /** A step back up to this (90 kHz) after a reopen is the server resending: 30 s. */
  static final long MAX_BACK_90K = 30L * 90_000;
  /** No packet of a held PID in this many bytes: it is gone (a new program), stop holding. */
  private static final long GONE_BYTES = 4L << 20;
  /** Never hold more than this, whatever the times say. */
  private static final long MAX_DROP_BYTES = 256L << 20;

  /**
   * Packets in a row with the next one's sync byte where it belongs. Under MIN_TS_RUN when the
   * connection drops, the stream isn't MPEG-TS (a radio's MP3 through the same source: a 0x47
   * byte now and then is no packet) and nothing is held.
   */
  private long tsRun;

  private static final long MIN_TS_RUN = 50;

  /** Last decode time (90 kHz) of a PES start, per PID. */
  private final HashMap<Integer, Long> lastPes = new HashMap<>();
  /** Last PCR base (90 kHz), per PID. */
  private final HashMap<Integer, Long> lastPcr = new HashMap<>();

  private static final class Gate {
    final long last;
    final boolean byPes;

    Gate(long last, boolean byPes) {
      this.last = last;
      this.byPes = byPes;
    }
  }

  /** While holding: PIDs still waiting to pass their last time. */
  private final HashMap<Integer, Gate> gates = new HashMap<>();
  private boolean holding;
  private long droppedBytes;
  private long sinceGatedPacket;
  private long resent90k;

  /** Bytes of a packet split between two reads. */
  private final byte[] carry = new byte[TS];
  private int carryLen;

  private byte[] out = new byte[64 * 1024 + TS];
  private int outLen;

  // Last packet parsed.
  private int pid;
  private long pesTime;
  private long pcr;

  /** Totals for the log and the tests. */
  long lastDroppedBytes;
  long lastResent90k;
  int reopens;

  /**
   * Our connection was reopened: hold every known PID until it passes where it stopped. The old
   * connection's unfinished packet is dropped.
   */
  void reopened() {
    carryLen = 0;
    gates.clear();
    for (Map.Entry<Integer, Long> e : lastPes.entrySet()) {
      gates.put(e.getKey(), new Gate(e.getValue(), true));
    }
    for (Map.Entry<Integer, Long> e : lastPcr.entrySet()) {
      if (!gates.containsKey(e.getKey())) gates.put(e.getKey(), new Gate(e.getValue(), false));
    }
    holding = !gates.isEmpty() && tsRun >= MIN_TS_RUN;
    if (!holding) gates.clear();
    droppedBytes = 0;
    sinceGatedPacket = 0;
    resent90k = 0;
    reopens++;
  }

  boolean holding() {
    return holding;
  }

  /**
   * [n] bytes read at buf[off]. True = keep them all as they are; false = keep [out] up to
   * [outLen] instead (whole packets only while holding).
   */
  boolean filter(@NonNull byte[] buf, int off, int n) {
    if (!holding) {
      track(buf, off, n);
      return true;
    }
    if (out.length < n + TS) out = new byte[n + TS];
    outLen = 0;
    int i = off;
    int end = off + n;
    while (i < end) {
      if (!holding) {
        // Every PID is past where it stopped: the rest as it is.
        System.arraycopy(buf, i, out, outLen, end - i);
        outLen += end - i;
        track(buf, i, end - i);
        return false;
      }
      byte[] p;
      int at;
      if (carryLen > 0) {
        int k = Math.min(TS - carryLen, end - i);
        System.arraycopy(buf, i, carry, carryLen, k);
        carryLen += k;
        i += k;
        if (carryLen < TS) break;
        p = carry;
        at = 0;
        carryLen = 0;
      } else {
        if (buf[i] != 0x47) {
          i++; // Lost sync: skip to the next packet start.
          continue;
        }
        if (end - i < TS) {
          System.arraycopy(buf, i, carry, 0, end - i);
          carryLen = end - i;
          break;
        }
        p = buf;
        at = i;
        i += TS;
      }
      if (p[at] != 0x47) continue;
      if (keepWhileHolding(p, at)) {
        System.arraycopy(p, at, out, outLen, TS);
        outLen += TS;
      }
    }
    return false;
  }

  byte[] out() {
    return out;
  }

  int outLen() {
    return outLen;
  }

  private boolean keepWhileHolding(byte[] p, int at) {
    parse(p, at);
    Gate g = gates.get(pid);
    if (g == null) {
      remember();
      if ((sinceGatedPacket += TS) > GONE_BYTES) done("held streams gone");
      return true;
    }
    sinceGatedPacket = 0;
    long t = g.byPes ? pesTime : pcr;
    if (t >= 0) {
      long d = diff(t, g.last);
      if (d > 0 || d < -MAX_BACK_90K) {
        // Past where it stopped (or not a resend at all): this PID plays from here.
        gates.remove(pid);
        remember();
        if (gates.isEmpty()) done(null);
        return true;
      }
      resent90k = Math.max(resent90k, -d);
    }
    // Resent (or the rest of a resent PES): already received.
    droppedBytes += TS;
    if (droppedBytes > MAX_DROP_BYTES) done("too much held");
    return false;
  }

  private void done(String why) {
    holding = false;
    gates.clear();
    lastDroppedBytes = droppedBytes;
    lastResent90k = resent90k;
    if (droppedBytes > 0 || why != null) {
      Log.i(
          TAG,
          String.format(
              Locale.US,
              "after the reopen: dropped %d KB resent (%.1f s already received)%s",
              droppedBytes / 1024,
              resent90k / 90_000.0,
              why == null ? "" : ", " + why));
    }
  }

  /** Tracks the stream's times, packets split between reads included. */
  private void track(byte[] buf, int off, int n) {
    int i = off;
    int end = off + n;
    if (carryLen > 0) {
      int k = Math.min(TS - carryLen, n);
      System.arraycopy(buf, i, carry, carryLen, k);
      carryLen += k;
      i += k;
      if (carryLen < TS) return;
      carryLen = 0;
      if (carry[0] == 0x47) {
        parse(carry, 0);
        remember();
      }
    }
    while (i < end) {
      if (buf[i] != 0x47) {
        tsRun = 0;
        i++;
        continue;
      }
      if (end - i < TS) {
        System.arraycopy(buf, i, carry, 0, end - i);
        carryLen = end - i;
        return;
      }
      if (i + TS < end && buf[i + TS] != 0x47) {
        tsRun = 0;
        i++; // A 0x47 inside something else, not a packet start.
        continue;
      }
      tsRun++;
      parse(buf, i);
      remember();
      i += TS;
    }
  }

  private void remember() {
    if (pesTime >= 0) lastPes.put(pid, pesTime);
    if (pcr >= 0) lastPcr.put(pid, pcr);
  }

  /** One packet at p[at]: [pid], [pesTime] (a PES start's DTS / PTS) and [pcr], -1 = none. */
  private void parse(byte[] p, int at) {
    pid = ((p[at + 1] & 0x1F) << 8) | (p[at + 2] & 0xFF);
    pesTime = -1;
    pcr = -1;
    boolean start = (p[at + 1] & 0x40) != 0;
    int afc = (p[at + 3] >> 4) & 3;
    int payload = at + 4;
    if (afc == 2 || afc == 3) {
      int len = p[at + 4] & 0xFF;
      if (len > 0 && len <= 183 && (p[at + 5] & 0x10) != 0 && len >= 7) {
        pcr =
            ((long) (p[at + 6] & 0xFF) << 25)
                | ((p[at + 7] & 0xFF) << 17)
                | ((p[at + 8] & 0xFF) << 9)
                | ((p[at + 9] & 0xFF) << 1)
                | ((p[at + 10] & 0xFF) >> 7);
      }
      payload = at + 5 + len;
    }
    if (!start || afc == 2 || afc == 0 || payload + 14 > at + TS) return;
    if (p[payload] != 0 || p[payload + 1] != 0 || p[payload + 2] != 1) return;
    int streamId = p[payload + 3] & 0xFF;
    // No optional header: program stream map, padding, private 2, ECM / EMM, directory...
    if (streamId == 0xBC
        || streamId == 0xBE
        || streamId == 0xBF
        || streamId == 0xF0
        || streamId == 0xF1
        || streamId == 0xFF
        || streamId == 0xF2
        || streamId == 0xF8) return;
    if ((p[payload + 6] & 0xC0) != 0x80) return;
    int flags = (p[payload + 7] >> 6) & 3;
    if (flags == 2) {
      pesTime = timestamp(p, payload + 9);
    } else if (flags == 3 && payload + 19 <= at + TS) {
      pesTime = timestamp(p, payload + 14); // DTS: in decode order, never back for B-frames
    }
  }

  private static long timestamp(byte[] p, int i) {
    return ((long) ((p[i] >> 1) & 7) << 30)
        | ((p[i + 1] & 0xFF) << 22)
        | (((p[i + 2] & 0xFF) >> 1) << 15)
        | ((p[i + 3] & 0xFF) << 7)
        | ((p[i + 4] & 0xFF) >> 1);
  }

  /** a - b on the 33-bit clock, in [-2^32, 2^32). */
  static long diff(long a, long b) {
    long d = (a - b) & (WRAP - 1);
    return d >= WRAP / 2 ? d - WRAP : d;
  }
}
