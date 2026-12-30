// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.texture;

import android.content.Context;
import android.os.Handler;
import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RestrictTo;
import androidx.annotation.VisibleForTesting;
import androidx.media3.common.MediaItem;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.video.VideoRendererEventListener;
import io.flutter.plugins.videoplayer.AudioLevelMeter;
import io.flutter.plugins.videoplayer.BufferBudget;
import io.flutter.plugins.videoplayer.ExoPlayerEventListener;
import io.flutter.plugins.videoplayer.FrameRateProbe;
import io.flutter.plugins.videoplayer.FrameThinning;
import io.flutter.plugins.videoplayer.MultiviewBudget;
import io.flutter.plugins.videoplayer.ThinningVideoRenderer;
import io.flutter.plugins.videoplayer.VideoAsset;
import io.flutter.plugins.videoplayer.VideoPlayer;
import io.flutter.plugins.videoplayer.VideoPlayerCallbacks;
import io.flutter.plugins.videoplayer.VideoPlayerOptions;
import io.flutter.view.TextureRegistry.SurfaceProducer;
import java.util.ArrayList;

/**
 * A subclass of {@link VideoPlayer} that adds functionality related to texture view as a way of
 * displaying the video in the app.
 *
 * <p>It manages the lifecycle of the texture and ensures that the video is properly displayed on
 * the texture.
 */
public final class TextureVideoPlayer extends VideoPlayer implements SurfaceProducer.Callback {
  // True when the ExoPlayer instance has a null surface.
  private boolean needsSurface = true;
  // VesperTV patch: output goes to a MultiviewTiles SurfaceView, not the Flutter texture.
  private boolean tile = false;

  /**
   * Creates a texture video player.
   *
   * @param context application context.
   * @param events event callbacks.
   * @param surfaceProducer produces a texture to render to.
   * @param asset asset to play.
   * @param options options for playback.
   * @return a video player instance.
   */
  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @NonNull
  public static TextureVideoPlayer create(
      @NonNull Context context,
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull VideoAsset asset,
      @NonNull VideoPlayerOptions options) {
    // mixWithOthers marks a Multiview grid tile (VideoPlayerOptions has no grid field yet).
    // Only grid tiles get the frame saver and the frame-rate probe.
    final boolean grid = options.mixWithOthers;
    final FrameThinning thinning = grid ? new FrameThinning() : null;
    final FrameRateProbe frameRateProbe = grid ? new FrameRateProbe() : null;
    return new TextureVideoPlayer(
        events,
        surfaceProducer,
        asset.getMediaItem(),
        options,
        () -> {
          ExoPlayer.Builder builder = new ExoPlayer.Builder(context);
          DefaultLoadControl.Builder loadControlBuilder = new DefaultLoadControl.Builder();
          // Only Multiview uses texture players (the main player is a
          // platform view), so this is Multiview's buffer policy.
          // Xtream live is progressive .ts: it arrives at real-time speed,
          // so the cushion never grows beyond what's held before playback
          // (re)starts. The old 500 ms start thresholds meant any network
          // hiccup over ~0.5 s rebuffered, then resumed after another
          // 0.5 s — repeated micro-stutter. ~2.5 s to start / 4 s after a
          // rebuffer is in line with what other IPTV players hold. The old
          // 90-120 s min/max did nothing for progressive live (it can never
          // fill ahead of real time) — back to modest values.
          loadControlBuilder.setBufferDurationsMs(
              /* minBufferMs= */ 15_000,
              /* maxBufferMs= */ 30_000,
              /* bufferForPlaybackMs= */ 2_500,
              /* bufferForPlaybackAfterRebufferMs= */ 4_000);
          BufferBudget.apply(
              context, loadControlBuilder, BufferBudget.TEXTURE_PLAYER_BYTES);
          if (options.backBufferDurationMs != null) {
            if (options.backBufferDurationMs < 0) {
              throw new IllegalArgumentException("backBufferDurationMs must be at least 0");
            }
            if (options.backBufferDurationMs > 0) {
              // Clamp the value to ensure it fits within the int range expected by
              // DefaultLoadControl.
              int backBufferInt =
                  (int) Math.min(options.backBufferDurationMs.longValue(), Integer.MAX_VALUE);
              loadControlBuilder.setBackBuffer(backBufferInt, /* retainBackBufferFromKeyframe= */ true);
            }
          }
          // mixWithOthers marks a Multiview grid tile (VideoPlayerOptions has
          // no grid field yet). Bound each tile's buffer even on larger devices:
          // 16 MB held only ~3-5 s of a 4K/high-bitrate feed, too close to the
          // 4 s resume threshold; MultiviewBudget picks 16 or 32 MB by RAM.
          if (options.mixWithOthers) {
            loadControlBuilder.setTargetBufferBytes(MultiviewBudget.gridPlayerBytes(context));
            loadControlBuilder.setPrioritizeTimeOverSizeThresholds(false);
          }
          builder.setLoadControl(loadControlBuilder.build());
          androidx.media3.exoplayer.trackselection.DefaultTrackSelector trackSelector =
              new androidx.media3.exoplayer.trackselection.DefaultTrackSelector(context);
          if (options.mixWithOthers) {
            // The visible screen count arrives after initialize()/prepare(), so
            // a grid tile starts at the strict limit; the layout call raises two
            // screens to 1080p at the feed's own frame rate right after. Fixed
            // streams ignore this; adaptive feeds pick a lighter variant if needed.
            MultiviewBudget.apply(trackSelector, 4);
          }
          // Same audio setup as PlatformViewVideoPlayer.create() — see that
          // class's own doc comment for the full HDMI-passthrough/
          // setVolume() story. This class didn't need it when every
          // texture-view instance was a single always-visible stream, but
          // Multiview switched to texture views (see multiview_screen.dart's
          // own doc comment on the CPU cost of platform views) without
          // carrying this fix along — left every Multiview cell on the
          // stock, Context-aware AudioSink and no FFmpeg-decoder
          // preference, silently reintroducing both bugs this was written
          // to avoid.
          // Measures the PCM the sink is fed, so the host side can tell a feed
          // that plays from one that plays silence — see AudioLevelMeter.
          final AudioLevelMeter audioMeter = new AudioLevelMeter();
          DefaultRenderersFactory renderersFactory =
              new DefaultRenderersFactory(context) {
                @Override
                protected void buildVideoRenderers(
                    Context rendererContext,
                    int extensionMode,
                    MediaCodecSelector selector,
                    boolean fallback,
                    @Nullable Handler handler,
                    @Nullable VideoRendererEventListener listener,
                    long joiningMs,
                    ArrayList<Renderer> out) {
                  if (!grid) {
                    super.buildVideoRenderers(
                        rendererContext,
                        extensionMode,
                        selector,
                        fallback,
                        handler,
                        listener,
                        joiningMs,
                        out);
                    return;
                  }
                  // The stock MediaCodec video renderer becomes the thinning one; extension
                  // renderers stay as they are.
                  ArrayList<Renderer> stock = new ArrayList<>();
                  super.buildVideoRenderers(
                      rendererContext,
                      extensionMode,
                      selector,
                      fallback,
                      handler,
                      listener,
                      joiningMs,
                      stock);
                  ThinningVideoRenderer.replaceStockRenderer(
                      stock,
                      out,
                      rendererContext,
                      getCodecAdapterFactory(),
                      selector,
                      fallback,
                      handler,
                      listener,
                      joiningMs,
                      thinning);
                }

                @Nullable
                @Override
                protected AudioSink buildAudioSink(
                    Context context,
                    boolean enableFloatOutput,
                    boolean enableAudioOutputPlaybackParams) {
                  //noinspection deprecation — deliberate: see the comment above.
                  return new DefaultAudioSink.Builder()
                      .setEnableFloatOutput(enableFloatOutput)
                      .setEnableAudioOutputPlaybackParameters(enableAudioOutputPlaybackParams)
                      .setAudioProcessors(new AudioProcessor[] {audioMeter})
                      .build();
                }
              };
          // ON, not PREFER — see PlatformViewVideoPlayer.create()'s own doc
          // comment for the full story (real Multiview instability traced
          // to PREFER needlessly software-decoding plain AAC instead of
          // using the hardware decoder).
          renderersFactory.setExtensionRendererMode(
              DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON);
          // Next decoder on a failed start — see PlatformViewVideoPlayer.
          renderersFactory.setEnableDecoderFallback(true);
          // A frozen live tile (playing, clock not advancing) is failed after 4 s instead of
          // media3's default 10 s, so ExoPlayerEventListener's in-place recovery kicks in sooner.
          builder.setStuckPlayingDetectionTimeoutMs(4_000);
          builder
              .setTrackSelector(trackSelector)
              .setMediaSourceFactory(asset.getMediaSourceFactory(context))
              .setRenderersFactory(renderersFactory);
          ExoPlayer builtPlayer = builder.build();
          AudioLevelMeter.bind(builtPlayer, audioMeter);
          if (frameRateProbe != null) {
            builtPlayer.setVideoFrameMetadataListener(frameRateProbe);
          }
          return builtPlayer;
        },
        thinning,
        frameRateProbe);
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @VisibleForTesting
  public TextureVideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @NonNull ExoPlayerProvider exoPlayerProvider) {
    this(
        events,
        surfaceProducer,
        mediaItem,
        options,
        exoPlayerProvider,
        new FrameThinning(),
        new FrameRateProbe());
  }

  private TextureVideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @NonNull ExoPlayerProvider exoPlayerProvider,
      @Nullable FrameThinning thinning,
      @Nullable FrameRateProbe frameRateProbe) {
    super(events, mediaItem, options, surfaceProducer, exoPlayerProvider);
    this.frameThinning = thinning;
    this.frameRateProbe = frameRateProbe;

    surfaceProducer.setCallback(this);

    // A native Multiview tile already bound its SurfaceHolder before prepare; the texture is
    // never used. Still ask for the surface: producer.release() releases it and threw when it
    // was never created.
    tile = options.nativeSurfaceHolder != null;
    if (tile) {
      surfaceProducer.getSurface();
      needsSurface = false;
      return;
    }

    Surface surface = surfaceProducer.getSurface();
    this.exoPlayer.setVideoSurface(surface);
    needsSurface = surface == null;
  }

  @NonNull
  @Override
  protected ExoPlayerEventListener createExoPlayerEventListener(
      @NonNull ExoPlayer exoPlayer, @Nullable SurfaceProducer surfaceProducer) {
    if (surfaceProducer == null) {
      throw new IllegalArgumentException(
          "surfaceProducer cannot be null to create an ExoPlayerEventListener for"
              + " TextureVideoPlayer.");
    }
    boolean surfaceProducerHandlesCropAndRotation = surfaceProducer.handlesCropAndRotation();
    return new TextureExoPlayerEventListener(
        exoPlayer, videoPlayerEvents, surfaceProducerHandlesCropAndRotation);
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceAvailable() {
    if (tile) return;
    if (needsSurface) {
      // TextureVideoPlayer must always set a surfaceProducer.
      assert surfaceProducer != null;
      exoPlayer.setVideoSurface(surfaceProducer.getSurface());
      needsSurface = false;
    }
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceCleanup() {
    if (tile) return;
    exoPlayer.setVideoSurface(null);
    needsSurface = true;
  }

  public void dispose() {
    // Super must be called first to ensure the player is released before the surface.
    super.dispose();

    // TextureVideoPlayer must always set a surfaceProducer.
    assert surfaceProducer != null;
    surfaceProducer.release();
  }
}
