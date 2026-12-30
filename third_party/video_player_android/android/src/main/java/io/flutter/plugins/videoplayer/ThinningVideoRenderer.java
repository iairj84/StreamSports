// Ported from VesperTV (NoXqc/VesperTV) ThinningVideoRenderer.java, GPL-3.0.
// Adapted for StreamSports Multiview's frame saver.
package io.flutter.plugins.videoplayer;

import android.content.Context;
import android.os.Handler;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.container.NalUnitUtil;
import androidx.media3.decoder.DecoderInputBuffer;
import androidx.media3.exoplayer.DecoderReuseEvaluation;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.FormatHolder;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer;
import androidx.media3.exoplayer.video.VideoRendererEventListener;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;

/**
 * Halves what a silent Multiview screen decodes when {@link FrameThinning} is on: frames no other
 * frame depends on (H.264 nal_ref_idc 0, HEVC sub-layer non-reference) are skipped before the
 * decoder, evenly, so a 50/60 fps channel plays at about 25/30 fps. A box's hardware decoder has a
 * fixed budget shared by every screen; on a Homatics Box R 4K Plus (S905X4) three 1080p50 H.264
 * screens plus one HEVC showed 6-7 fps each with full buffers, and closing one restored 50 fps.
 *
 * <p>Untouched: streams at 40 fps or less, interlaced or unreadable-SPS H.264/HEVC, keyframes,
 * and any frame whose first slice says another frame depends on it. Other codecs are treated as
 * depended on.
 */
@OptIn(markerClass = UnstableApi.class)
public final class ThinningVideoRenderer extends MediaCodecVideoRenderer {
  private final FrameThinning thinning;
  @Nullable private Format format;
  private boolean interlaced;

  /** Recent sample timestamps (any order), for the stream's frame rate. */
  private final long[] recent = new long[32];
  private int recentCount;
  private int recentNext;

  private final Thinner thinner = new Thinner();
  private byte[] scratch = new byte[0];

  /** Pure credit policy, kept apart from the decoder so it can be tested without a codec. */
  static final class Thinner {
    private double credit;

    void reset() {
      credit = 0;
    }

    /** Returns true when this frame should be skipped before decoding. */
    boolean shouldSkip(
        boolean enabled,
        boolean strong,
        boolean interlaced,
        double fps,
        boolean keyFrame,
        boolean dependedOn) {
      if (!enabled || interlaced || fps <= 40) {
        credit = 0;
        return false;
      }
      // Even spacing: +0.5 (or +1/3 for strong) per frame; keep one when the credit reaches 1.
      credit += strong ? 1.0 / 3 : 0.5;
      if (credit >= 1) {
        credit -= 1;
        return false;
      }
      if (keyFrame || dependedOn) {
        // Cannot skip this one: count it as kept (credit goes negative) so the next droppable
        // frames make up for it, capped so a run of reference frames does not bank drops.
        credit = Math.max(credit - 1, -1);
        return false;
      }
      return true;
    }
  }

  public ThinningVideoRenderer(@NonNull Builder builder, @NonNull FrameThinning thinning) {
    super(builder);
    this.thinning = thinning;
  }

  @Nullable
  @Override
  protected DecoderReuseEvaluation onInputFormatChanged(@NonNull FormatHolder holder)
      throws ExoPlaybackException {
    format = holder.format;
    interlaced = isInterlaced(format);
    recentCount = 0;
    recentNext = 0;
    thinner.reset();
    return super.onInputFormatChanged(holder);
  }

  @Override
  protected boolean shouldDiscardDecoderInputBuffer(@NonNull DecoderInputBuffer buffer) {
    if (super.shouldDiscardDecoderInputBuffer(buffer)) return true;
    Format f = format;
    if (f == null || buffer.data == null || buffer.isEncrypted()) return false;
    recent[recentNext] = buffer.timeUs;
    recentNext = (recentNext + 1) % recent.length;
    if (recentCount < recent.length) recentCount++;
    boolean keyFrame = buffer.isKeyFrame();
    boolean depended = keyFrame || isDependedOn(buffer.data, f);
    if (!thinner.shouldSkip(
        thinning.isOn(), thinning.isStrong(), interlaced, fps(), keyFrame, depended)) {
      return false;
    }
    buffer.clear();
    thinning.countThinned();
    return true;
  }

  /** Frames a second from the recent timestamps (B-frames arrive out of order). */
  private double fps() {
    if (recentCount < 8) return 0;
    long min = Long.MAX_VALUE, max = Long.MIN_VALUE;
    for (int i = 0; i < recentCount; i++) {
      min = Math.min(min, recent[i]);
      max = Math.max(max, recent[i]);
    }
    return max > min ? (recentCount - 1) * 1_000_000.0 / (max - min) : 0;
  }

  /** Whether the frame's first slice is referenced by another frame (true when unsure). */
  private boolean isDependedOn(ByteBuffer data, Format f) {
    boolean avc = MimeTypes.VIDEO_H264.equals(f.sampleMimeType);
    boolean hevc = MimeTypes.VIDEO_H265.equals(f.sampleMimeType);
    if (!avc && !hevc) return true;
    ByteBuffer d = data.asReadOnlyBuffer();
    d.flip();
    int n = d.remaining();
    if (scratch.length < n) scratch = new byte[n + n / 4];
    d.get(scratch, 0, n);
    for (int i = 0; i + 3 < n; i++) {
      if (scratch[i] != 0 || scratch[i + 1] != 0 || scratch[i + 2] != 1) continue;
      int h = i + 3;
      int type = avc ? scratch[h] & 0x1f : (scratch[h] >> 1) & 0x3f;
      boolean slice = avc ? type == 1 || type == 5 : type <= 31;
      if (!slice) continue;
      int end = h + 1;
      while (end + 2 < n
          && !(scratch[end] == 0
              && scratch[end + 1] == 0
              && (scratch[end + 2] == 1 || scratch[end + 2] == 0))) {
        end++;
      }
      if (end + 2 >= n) end = n;
      return NalUnitUtil.isDependedOn(scratch, h, end - h, f);
    }
    return true;
  }

  /** True when the format is H.264/HEVC coded as interlaced fields or its SPS is unreadable. */
  private static boolean isInterlaced(@Nullable Format f) {
    if (f == null) return false;
    if (MimeTypes.VIDEO_H264.equals(f.sampleMimeType)) return isInterlacedH264(f);
    if (MimeTypes.VIDEO_H265.equals(f.sampleMimeType)) return isInterlacedHevc(f);
    return false;
  }

  /** H.264 coded as fields (frame_mbs_only_flag 0), from the format's SPS. */
  private static boolean isInterlacedH264(@Nullable Format f) {
    if (f == null || !MimeTypes.VIDEO_H264.equals(f.sampleMimeType)) return false;
    if (f.initializationData.isEmpty()) return true;
    byte[] sps = f.initializationData.get(0);
    int header = 0;
    for (int i = 0; i + 3 < sps.length; i++) {
      if (sps[i] == 0 && sps[i + 1] == 0 && sps[i + 2] == 1) {
        header = i + 3;
        break;
      }
    }
    if (header >= sps.length || (sps[header] & 0x1f) != 7) return true;
    try {
      return !NalUnitUtil.parseSpsNalUnit(sps, header, sps.length).frameMbsOnlyFlag;
    } catch (RuntimeException e) {
      return true;
    }
  }

  /** HEVC SPS alongside VPS/PPS in initialization data; unreadable or missing SPS means no thin. */
  private static boolean isInterlacedHevc(@Nullable Format f) {
    if (f == null || f.initializationData.isEmpty()) return true;
    for (byte[] data : f.initializationData) {
      for (int i = 0; i + 3 < data.length; i++) {
        if (data[i] != 0 || data[i + 1] != 0 || data[i + 2] != 1) continue;
        int header = i + 3;
        if (header + 1 >= data.length) continue;
        if (((data[header] >> 1) & 0x3f) != 33) continue;
        int end = header + 1;
        while (end + 2 < data.length
            && !(data[end] == 0
                && data[end + 1] == 0
                && (data[end + 2] == 1 || data[end + 2] == 0))) {
          end++;
        }
        if (end + 2 >= data.length) end = data.length;
        return interlacedHevcSps(data, header, end);
      }
    }
    return true;
  }

  /** HEVC SPS NAL (2-byte header + RBSP). Requires progressive_source and no interlaced_source. */
  static boolean interlacedHevcSps(byte[] nal) {
    return nal == null || interlacedHevcSps(nal, 0, nal.length);
  }

  private static boolean interlacedHevcSps(byte[] data, int from, int to) {
    if (data == null || from < 0 || to > data.length || to - from < 2 + 7) return true;
    if (((data[from] >> 1) & 0x3f) != 33) return true;
    byte[] rbsp = rbsp(data, from + 2, to);
    if (rbsp.length < 7) return true;
    // profile_tier_level: byte 6 bit 7 is general_progressive_source_flag and
    // bit 6 is general_interlaced_source_flag (after the 2-byte NAL header).
    int flags = rbsp[6] & 0xff;
    boolean progressive = (flags & 0x80) != 0;
    boolean interlaced = (flags & 0x40) != 0;
    return !(progressive && !interlaced);
  }

  /** Removes emulation-prevention bytes (00 00 03) before reading SPS flags. */
  private static byte[] rbsp(byte[] data, int from, int to) {
    byte[] out = new byte[Math.max(0, to - from)];
    int n = 0;
    int zeros = 0;
    for (int i = from; i < to; i++) {
      int b = data[i] & 0xff;
      if (zeros >= 2 && b == 3) {
        zeros = 0;
        continue;
      }
      out[n++] = data[i];
      zeros = b == 0 ? zeros + 1 : 0;
    }
    return Arrays.copyOf(out, n);
  }

  /** Context-free factory for the renderers factory. */
  public static ThinningVideoRenderer create(
      Context context,
      MediaCodecAdapter.Factory adapterFactory,
      MediaCodecSelector selector,
      boolean fallback,
      @Nullable Handler handler,
      @Nullable VideoRendererEventListener listener,
      long joiningMs,
      FrameThinning thinning) {
    return new ThinningVideoRenderer(
        new Builder(context)
            .setCodecAdapterFactory(adapterFactory)
            .setMediaCodecSelector(selector)
            .setEnableDecoderFallback(fallback)
            .setAllowedJoiningTimeMs(joiningMs)
            .setEventHandler(handler)
            .setEventListener(listener)
            .setMaxDroppedFramesToNotify(50),
        thinning);
  }

  /** Replaces the stock video renderer in a DefaultRenderersFactory's output list. */
  public static void replaceStockRenderer(
      @Nullable ArrayList<Renderer> stock,
      @NonNull ArrayList<Renderer> out,
      Context context,
      MediaCodecAdapter.Factory adapterFactory,
      MediaCodecSelector selector,
      boolean fallback,
      @Nullable Handler handler,
      @Nullable VideoRendererEventListener listener,
      long joiningMs,
      FrameThinning thinning) {
    if (stock == null) return;
    for (Renderer renderer : stock) {
      if (renderer.getClass() == MediaCodecVideoRenderer.class) {
        out.add(
            create(
                context,
                adapterFactory,
                selector,
                fallback,
                handler,
                listener,
                joiningMs,
                thinning));
      } else {
        out.add(renderer);
      }
    }
  }
}
