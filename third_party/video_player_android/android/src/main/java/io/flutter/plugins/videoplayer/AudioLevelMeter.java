package io.flutter.plugins.videoplayer;

import android.os.SystemClock;
import androidx.annotation.Nullable;
import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Collections;
import java.util.Map;
import java.util.WeakHashMap;

/**
 * Measures how loud the decoded audio actually is, so the host side can tell a feed that is
 * playing from one that is playing silence.
 *
 * <p>Some providers sell a channel that resolves, reports READY, renders video frames — a black or
 * "no signal" slide — and sends nothing audible. Nothing in ExoPlayer's counters shows that: the
 * picture counters climb and the timeline advances. The only place the difference is visible is the
 * PCM going into the audio sink, which is what this processor sees.
 *
 * <p>It is a pure passthrough: the samples are measured from a duplicate and copied to the output
 * untouched, so playback, volume, tunneling and every later processor behave exactly as before.
 * Only PCM is judged. A passthrough bitstream (AC3, E-AC3) never reaches an audio processor, and a
 * stream with no audio track at all produces no buffers, so in both cases {@link #silentMs()}
 * reports -1 and the host side declines to call the feed dead — the same "positive proof only"
 * rule the picture check follows.
 */
@UnstableApi
public final class AudioLevelMeter extends BaseAudioProcessor {
  /** -45 dBFS on 16-bit PCM: about 0.6% of full scale, far below speech or music. */
  private static final int LOUD_16BIT = 184;

  /** The same -45 dBFS for float output. */
  private static final float LOUD_FLOAT = 0.0056f;

  /**
   * Which meter belongs to which player. Built inside the player supplier, read back from the
   * health call, so the two never have to know about each other; a weak key means a released
   * player cannot be kept alive by this map.
   */
  private static final Map<ExoPlayer, AudioLevelMeter> BY_PLAYER =
      Collections.synchronizedMap(new WeakHashMap<ExoPlayer, AudioLevelMeter>());

  private volatile long lastLoudMs = 0;
  private volatile long startedMs = 0;
  private volatile boolean sawPcm = false;
  private volatile int peakMilli = 0;

  public static void bind(@Nullable ExoPlayer player, @Nullable AudioLevelMeter meter) {
    if (player != null && meter != null) {
      BY_PLAYER.put(player, meter);
    }
  }

  @Nullable
  public static AudioLevelMeter of(@Nullable ExoPlayer player) {
    return player == null ? null : BY_PLAYER.get(player);
  }

  /** Whether PCM has ever reached the sink, i.e. whether a silence verdict is possible at all. */
  public boolean sawPcm() {
    return sawPcm;
  }

  /** Milliseconds since the last buffer with real audio, or -1 when nothing was ever measured. */
  public long silentMs() {
    if (!sawPcm) {
      return -1;
    }
    // Measured from the first sample, not from boot: a stream that has only
    // just started has not been silent for the uptime of the device.
    final long measuredFrom = Math.max(lastLoudMs, startedMs);
    return Math.max(0, SystemClock.elapsedRealtime() - measuredFrom);
  }

  /** Peak of the most recent buffer, in thousandths of full scale (0-1000). */
  public int peakMilli() {
    return peakMilli;
  }

  @Override
  protected AudioProcessor.AudioFormat onConfigure(AudioProcessor.AudioFormat inputAudioFormat) {
    // Same format out: this processor observes, it never resamples or remixes.
    return inputAudioFormat;
  }

  @Override
  public void queueInput(ByteBuffer inputBuffer) {
    if (!inputBuffer.hasRemaining()) {
      return;
    }
    measure(inputBuffer.duplicate().order(ByteOrder.nativeOrder()), inputAudioFormat.encoding);
    replaceOutputBuffer(inputBuffer.remaining()).put(inputBuffer).flip();
  }

  private void measure(ByteBuffer samples, int encoding) {
    if (encoding == C.ENCODING_PCM_16BIT) {
      int peak = 0;
      while (samples.remaining() >= 2) {
        int value = Math.abs((int) samples.getShort());
        if (value > peak) {
          peak = value;
        }
      }
      if (!sawPcm) startedMs = SystemClock.elapsedRealtime();
      sawPcm = true;
      peakMilli = Math.min(1000, peak * 1000 / 32768);
      if (peak >= LOUD_16BIT) {
        lastLoudMs = SystemClock.elapsedRealtime();
      }
    } else if (encoding == C.ENCODING_PCM_FLOAT) {
      float peak = 0f;
      while (samples.remaining() >= 4) {
        float value = Math.abs(samples.getFloat());
        if (value > peak) {
          peak = value;
        }
      }
      if (!sawPcm) startedMs = SystemClock.elapsedRealtime();
      sawPcm = true;
      peakMilli = (int) Math.min(1000f, peak * 1000f);
      if (peak >= LOUD_FLOAT) {
        lastLoudMs = SystemClock.elapsedRealtime();
      }
    }
    // Anything else is a passthrough bitstream: leave sawPcm alone so the
    // verdict stays "not judged" rather than "silent".
  }
}
