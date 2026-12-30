// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer;

import static androidx.media3.common.Player.REPEAT_MODE_ALL;
import static androidx.media3.common.Player.REPEAT_MODE_OFF;

import android.os.Handler;
import android.os.Looper;
import android.view.SurfaceHolder;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.common.TrackGroup;
import androidx.media3.common.TrackSelectionOverride;
import androidx.media3.common.Tracks;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;
import io.flutter.view.TextureRegistry.SurfaceProducer;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * A class responsible for managing video playback using {@link ExoPlayer}.
 *
 * <p>It provides methods to control playback, adjust volume, and handle seeking.
 */
public abstract class VideoPlayer implements VideoPlayerInstanceApi {
  @NonNull protected final VideoPlayerCallbacks videoPlayerEvents;
  @Nullable protected final SurfaceProducer surfaceProducer;
  @Nullable private DisposeHandler disposeHandler;
  @Nullable private ExoPlayerEventListener exoPlayerEventListener;
  @NonNull protected ExoPlayer exoPlayer;
  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi @Nullable protected DefaultTrackSelector trackSelector;
  // VesperTV patch: Multiview tile output, bound before prepare. Null for other players.
  @Nullable protected SurfaceHolder nativeSurfaceHolder;
  // StreamSports: Multiview grid frame saver and source frame-rate probe. Null elsewhere.
  @Nullable protected FrameThinning frameThinning;
  @Nullable protected FrameRateProbe frameRateProbe;
  // StreamSports: rolling live MPEG-TS copy, attached to the main platform player only.
  @Nullable private Timeshift timeshift;

  private final Handler mainHandler = new Handler(Looper.getMainLooper());
  private boolean isDisposed = false;
  private long lastDiagnosticAt;

  // VesperTV port: Live buffer reserve, and Gradual — start at once, then play
  // slightly slow until a cushion covers the provider's gaps. IPTV live TS
  // arrives in bursts with several seconds of silence between them, at
  // real-time speed, so a reserve held at start never grows by itself.
  @Nullable private LiveBufferLoadControl liveBufferLoadControl;
  private boolean liveGradual;
  private boolean cushionSlow;
  private static final float CUSHION_SPEED = 0.96f;
  private static final long CUSHION_SAMPLE_MS = 1000;
  private static final long CUSHION_LOW_MS = 1500;
  private static final long CUSHION_OK_MS = 3000;
  private final long[] cushionSamples = new long[60];
  private int cushionCount;
  private int cushionNext;

  /** A closure-compatible signature since {@link java.util.function.Supplier} is API level 24. */
  public interface ExoPlayerProvider {
    /**
     * Returns a new {@link ExoPlayer}.
     *
     * @return new instance.
     */
    @NonNull
    ExoPlayer get();
  }

  /** A handler to run when dispose is called. */
  public interface DisposeHandler {
    void onDispose();
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  // Error thrown for this-escape warning on JDK 21+ due to
  // https://bugs.openjdk.org/browse/JDK-8015831.
  // Keeping behavior as-is and addressing the warning could cause a regression:
  // https://github.com/flutter/packages/pull/10193
  @SuppressWarnings("this-escape")
  public VideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @Nullable SurfaceProducer surfaceProducer,
      @NonNull ExoPlayerProvider exoPlayerProvider) {
    this.videoPlayerEvents = events;
    this.surfaceProducer = surfaceProducer;
    exoPlayer = exoPlayerProvider.get();

    // Try to get the track selector from the ExoPlayer if it was built with one
    if (exoPlayer.getTrackSelector() instanceof DefaultTrackSelector) {
      trackSelector = (DefaultTrackSelector) exoPlayer.getTrackSelector();
    }

    nativeSurfaceHolder = options.nativeSurfaceHolder;

    // ExoPlayer releases these CPU/Wi-Fi locks when paused, stopped or released.
    // Needed for streaming audio while the phone screen is off.
    exoPlayer.setWakeMode(C.WAKE_MODE_NETWORK);
    exoPlayer.setHandleAudioBecomingNoisy(true);
    // A native Multiview tile binds its SurfaceView holder before prepare, so the decoder starts
    // on the real output and never draws into the unused Flutter texture.
    if (nativeSurfaceHolder != null) exoPlayer.setVideoSurfaceHolder(nativeSurfaceHolder);
    exoPlayer.setMediaItem(mediaItem);
    exoPlayer.prepare();
    exoPlayerEventListener = createExoPlayerEventListener(exoPlayer, surfaceProducer);
    exoPlayer.addListener(exoPlayerEventListener);
    setAudioAttributes(exoPlayer, options.mixWithOthers);
  }

  public void setDisposeHandler(@Nullable DisposeHandler handler) {
    disposeHandler = handler;
  }

  @NonNull
  protected abstract ExoPlayerEventListener createExoPlayerEventListener(
      @NonNull ExoPlayer exoPlayer, @Nullable SurfaceProducer surfaceProducer);

  private static void setAudioAttributes(ExoPlayer exoPlayer, boolean isMixMode) {
    exoPlayer.setAudioAttributes(
        new AudioAttributes.Builder().setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
        !isMixMode);
  }

  /**
   * Helper method to extract a long value from a Format field, returning null if the value is
   * Format.NO_VALUE.
   *
   * @param value The format value to check.
   * @return The value as a Long, or null if it's Format.NO_VALUE.
   */
  private static Long getFormatValue(int value) {
    return value != Format.NO_VALUE ? (long) value : null;
  }

  /**
   * Helper method to extract a double value from a Format field, returning null if the value is
   * Format.NO_VALUE.
   *
   * @param value The format value to check.
   * @return The value as a Double, or null if it's Format.NO_VALUE.
   */
  private static Double getFormatValue(double value) {
    return value != Format.NO_VALUE ? value : null;
  }

  @Override
  public void play() {
    exoPlayer.play();
    if (exoPlayerEventListener != null) exoPlayerEventListener.playRequested();
  }

  @Override
  public void pause() {
    if (exoPlayerEventListener != null) exoPlayerEventListener.pauseRequested();
    exoPlayer.pause();
  }

  @Override
  public void setLooping(boolean looping) {
    exoPlayer.setRepeatMode(looping ? REPEAT_MODE_ALL : REPEAT_MODE_OFF);
  }

  @Override
  public void setVolume(double volume) {
    float bracketedValue = (float) Math.max(0.0, Math.min(1.0, volume));
    exoPlayer.setVolume(bracketedValue);
  }

  @Override
  public void setPlaybackSpeed(double speed) {
    // We do not need to consider pitch and skipSilence for now as we do not handle them and
    // therefore never diverge from the default values.
    final PlaybackParameters playbackParameters = new PlaybackParameters((float) speed);

    exoPlayer.setPlaybackParameters(playbackParameters);
  }

  @Override
  public long getCurrentPosition() {
    return exoPlayer.getCurrentPosition();
  }

  @Override
  public long getBufferedPosition() {
    return exoPlayer.getBufferedPosition();
  }

  @Override
  public void seekTo(long position) {
    // video_player_hdr's play() seeks a zero-duration live stream to 0 when resuming.
    // With a copy active that would throw away the paused position and reopen at the
    // copy's read head; the copy's own jump methods move the load instead.
    if (timeshiftHoldsSeek()) return;
    exoPlayer.seekTo(position);
  }

  /** Attaches the rolling copy from the main player's asset; null for other players. */
  public void attachTimeshift(@Nullable Timeshift copy) {
    if (timeshift != copy) releaseTimeshift();
    timeshift = copy;
  }

  /**
   * Live TV pause & rewind: a rolling copy of [minutes] (0 = off). Returns null when on, else
   * why not. Main player, live, progressive MPEG-TS only (Dart asks only for live channels).
   */
  @Nullable
  public String setTimeshift(boolean on, int minutes) {
    Timeshift copy = timeshift;
    if (copy == null) return "not a single stream (HLS)";
    if (!on || minutes <= 0) {
      copy.switchOff();
      return "switched off";
    }
    if (!isTimeshiftLiveStream()) return "not live";
    return copy.arm(minutes);
  }

  private boolean isTimeshiftLiveStream() {
    return exoPlayer.isCurrentMediaItemLive() || exoPlayer.getDuration() == C.TIME_UNSET;
  }

  /**
   * The player must not seek the live stream itself once a copy is armed: an
   * early pause before the first read adopts the connection would otherwise let
   * video_player_hdr's resume-to-zero workaround reopen the network.
   */
  private boolean timeshiftHoldsSeek() {
    Timeshift copy = timeshift;
    return copy != null && copy.isArmed() && isTimeshiftLiveStream();
  }

  /** Armed and started: the player is reading the rolling copy. */
  public boolean isTimeshiftActive() {
    Timeshift copy = timeshift;
    return copy != null && copy.isActive() && isTimeshiftLiveStream();
  }

  @Nullable
  public Map<String, Object> timeshiftState() {
    Timeshift copy = timeshift;
    if (copy == null || isDisposed) return null;
    return copy.state(exoPlayer.getTotalBufferedDuration());
  }

  /** Moves the picture by [deltaMs] in the copy; returns state after, or null. */
  @Nullable
  public Map<String, Object> timeshiftJump(long deltaMs) {
    Timeshift copy = timeshift;
    if (copy == null || isDisposed) return null;
    long behind = copy.jump(deltaMs, exoPlayer.getTotalBufferedDuration());
    if (behind < 0) return null;
    resetTimeshiftLoad();
    Map<String, Object> state = copy.state(0);
    state.put("behindMs", behind);
    return state;
  }

  /**
   * Timeline seek on the rolling copy: [position] is offset from the window's oldest byte,
   * adjusted for a sliding [originalStart]. Returns false when no copy is active.
   */
  public boolean timeshiftSeek(long position, @Nullable Long originalStart, boolean liveOnly) {
    Timeshift copy = timeshift;
    if (copy == null || isDisposed) return false;
    if (liveOnly && !isTimeshiftLiveStream()) return false;
    Map<String, Object> state = copy.state(exoPlayer.getTotalBufferedDuration());
    if (!Boolean.TRUE.equals(state.get("on"))) return false;
    long available = number(state.get("availableMs"));
    long oldest = number(state.get("oldestMs"));
    long target = position;
    if (originalStart != null) target += originalStart - oldest;
    target = Math.max(0, Math.min(available, target));
    long behind = Math.max(0, available - target);
    long landed = copy.jumpToBehind(behind);
    if (landed < 0) return false;
    resetTimeshiftLoad();
    return true;
  }

  /** Jumps to the live edge of the active copy and returns whether it moved. */
  public boolean timeshiftGoLive() {
    Timeshift copy = timeshift;
    if (copy == null || isDisposed) return false;
    long landed = copy.jumpToLive();
    if (landed < 0) return false;
    resetTimeshiftLoad();
    return true;
  }

  /** A new load at the copy's pending offset: seekTo(0) when not already at 0. */
  private void resetTimeshiftLoad() {
    if (exoPlayer.getCurrentPosition() == 0) {
      exoPlayer.stop();
      exoPlayer.prepare();
    } else {
      exoPlayer.seekTo(0);
    }
    if (exoPlayerEventListener != null) exoPlayerEventListener.timeshiftJumped();
  }

  private static long number(Object value) {
    return value instanceof Number ? ((Number) value).longValue() : 0L;
  }

  private void releaseTimeshift() {
    Timeshift copy = timeshift;
    if (copy != null) copy.release();
  }

  public void enableLiveRecovery() {
    if (exoPlayerEventListener != null) exoPlayerEventListener.enableLiveRecovery();
  }

  /** Switches this player's Multiview frame saver; false when the player has none. */
  public boolean setFrameThinning(boolean on, boolean strong) {
    FrameThinning thinning = frameThinning;
    if (thinning == null) return false;
    boolean wasOn = thinning.isOn();
    thinning.setOn(on);
    thinning.setStrong(strong);
    FrameRateProbe probe = frameRateProbe;
    if (probe != null && wasOn && !on) {
      // Silent tiles were measured through thinning; once audible, measure the full-rate
      // source again before matching the display refresh rate.
      probe.reset();
    }
    return true;
  }

  public java.util.Map<String, Object> playbackHealth() {
    java.util.Map<String, Object> data = new java.util.HashMap<>();
    data.put("state", exoPlayer.getPlaybackState());
    data.put("playWhenReady", exoPlayer.getPlayWhenReady());
    data.put("playing", exoPlayer.isPlaying());
    data.put("suppression", exoPlayer.getPlaybackSuppressionReason());
    data.put("bufferedMs", Math.max(0, exoPlayer.getBufferedPosition() - exoPlayer.getCurrentPosition()));
    // Picture evidence for the host side's dead-feed check. A provider can sell
    // a channel whose entry resolves and whose player reports READY while
    // nothing is ever drawn: an audio-only stub, or a video track whose decoder
    // outputs no frame. The Flutter value object only knows size and position,
    // so these two facts are the only place the difference is visible.
    Format pictureFormat = exoPlayer.getVideoFormat();
    data.put("hasVideo", pictureFormat != null);
    data.put("videoWidth", pictureFormat == null ? 0 : pictureFormat.width);
    data.put("videoHeight", pictureFormat == null ? 0 : pictureFormat.height);
    androidx.media3.exoplayer.DecoderCounters pictureCounters =
        exoPlayer.getVideoDecoderCounters();
    if (pictureCounters != null) {
      pictureCounters.ensureUpdated();
      data.put("videoFrames", pictureCounters.renderedOutputBufferCount);
      data.put("droppedFrames", pictureCounters.droppedBufferCount);
      data.put("skippedFrames", pictureCounters.skippedOutputBufferCount);
      data.put("queuedFrames", pictureCounters.queuedInputBufferCount);
    }
    if (pictureFormat != null && pictureFormat.frameRate > 0) {
      data.put("videoFrameRate", pictureFormat.frameRate);
    }
    FrameThinning thinning = frameThinning;
    if (thinning != null) data.put("thinned", thinning.thinned());
    FrameRateProbe probe = frameRateProbe;
    if (probe != null) {
      double sourceFps = probe.fps();
      if (sourceFps > 0) data.put("sourceFps", sourceFps);
    }
    // Sound is the other half of the same evidence. A provider placeholder often
    // keeps decoding a black slide — the picture counters above climb normally —
    // while sending nothing audible, so only the PCM the sink was fed shows it.
    // Deliberately "not judged" (audioPcm false) for a passthrough bitstream or
    // a stream with no audio track: a channel that cannot be measured must never
    // be called silent.
    AudioLevelMeter audioMeter = AudioLevelMeter.of(exoPlayer);
    data.put("hasAudio", exoPlayer.getAudioFormat() != null);
    data.put("audioPcm", audioMeter != null && audioMeter.sawPcm());
    data.put("audioSilentMs", audioMeter == null ? -1 : audioMeter.silentMs());
    data.put("audioPeak", audioMeter == null ? -1 : audioMeter.peakMilli());
    if (exoPlayerEventListener != null) data.putAll(exoPlayerEventListener.recoverySnapshot());
    // Explicit ADB opt-in only. No URLs, credentials or per-frame callbacks.
    long now = android.os.SystemClock.elapsedRealtime();
    if (android.util.Log.isLoggable("IPTVPlayback", android.util.Log.DEBUG)
        && now - lastDiagnosticAt >= 2000) {
      lastDiagnosticAt = now;
      androidx.media3.exoplayer.DecoderCounters c = exoPlayer.getVideoDecoderCounters();
      Format f = exoPlayer.getVideoFormat();
      if (c != null) {
        c.ensureUpdated();
        android.util.Log.d("IPTVPlayback", "t=" + now
            + " player=" + System.identityHashCode(exoPlayer)
            + " position=" + exoPlayer.getCurrentPosition()
            + " state=" + exoPlayer.getPlaybackState()
            + " playing=" + exoPlayer.isPlaying()
            + " tunneled=" + exoPlayer.isTunnelingEnabled()
            + " speed=" + exoPlayer.getPlaybackParameters().speed
            + " buffer=" + data.get("bufferedMs")
            + " format=" + (f == null ? "unknown" : f.width + "x" + f.height + "@" + f.frameRate)
            + " input=" + c.queuedInputBufferCount
            + " decoderInit=" + c.decoderInitCount
            + " decoderRelease=" + c.decoderReleaseCount
            + " rendered=" + c.renderedOutputBufferCount
            + " audioPcm=" + data.get("audioPcm")
            + " audioSilentMs=" + data.get("audioSilentMs")
            + " audioPeak=" + data.get("audioPeak")
            + " dropped=" + c.droppedBufferCount
            + " skipped=" + c.skippedOutputBufferCount
            + " thinned=" + (frameThinning == null ? 0 : frameThinning.thinned())
            + " sourceFps=" + (frameRateProbe == null ? -1 : frameRateProbe.fps())
            + " processingOffset=" + c.totalVideoFrameProcessingOffsetUs
            + " processingCount=" + c.videoFrameProcessingOffsetCount);
      }
    }
    return data;
  }

  @NonNull
  public ExoPlayer getExoPlayer() {
    return exoPlayer;
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public @NonNull NativeAudioTrackData getAudioTracks() {
    List<ExoPlayerAudioTrackData> audioTracks = new ArrayList<>();

    // Get the current tracks from ExoPlayer
    Tracks tracks = exoPlayer.getCurrentTracks();

    // Iterate through all track groups
    for (int groupIndex = 0; groupIndex < tracks.getGroups().size(); groupIndex++) {
      Tracks.Group group = tracks.getGroups().get(groupIndex);

      // Only process audio tracks
      if (group.getType() == C.TRACK_TYPE_AUDIO) {
        for (int trackIndex = 0; trackIndex < group.length; trackIndex++) {
          Format format = group.getTrackFormat(trackIndex);
          boolean isSelected = group.isTrackSelected(trackIndex);

          // Create audio track data with metadata
          ExoPlayerAudioTrackData audioTrack =
              new ExoPlayerAudioTrackData(
                  (long) groupIndex,
                  (long) trackIndex,
                  format.label,
                  format.language,
                  isSelected,
                  getFormatValue(format.bitrate),
                  getFormatValue(format.sampleRate),
                  getFormatValue(format.channelCount),
                  format.codecs != null ? format.codecs : null);

          audioTracks.add(audioTrack);
        }
      }
    }
    return new NativeAudioTrackData(audioTracks);
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public void selectAudioTrack(long groupIndex, long trackIndex) {
    if (trackSelector == null) {
      throw new IllegalStateException("Cannot select audio track: track selector is null");
    }

    // Get current tracks
    Tracks tracks = exoPlayer.getCurrentTracks();

    if (groupIndex < 0 || groupIndex >= tracks.getGroups().size()) {
      throw new IllegalArgumentException(
          "Cannot select audio track: groupIndex "
              + groupIndex
              + " is out of bounds (available groups: "
              + tracks.getGroups().size()
              + ")");
    }

    Tracks.Group group = tracks.getGroups().get((int) groupIndex);

    // Verify it's an audio track
    if (group.getType() != C.TRACK_TYPE_AUDIO) {
      throw new IllegalArgumentException(
          "Cannot select audio track: group at index "
              + groupIndex
              + " is not an audio track (type: "
              + group.getType()
              + ")");
    }

    // Verify the track index is valid
    if (trackIndex < 0 || (int) trackIndex >= group.length) {
      throw new IllegalArgumentException(
          "Cannot select audio track: trackIndex "
              + trackIndex
              + " is out of bounds (available tracks in group: "
              + group.length
              + ")");
    }

    // Get the track group and create a selection override
    TrackGroup trackGroup = group.getMediaTrackGroup();
    TrackSelectionOverride override = new TrackSelectionOverride(trackGroup, (int) trackIndex);

    // Apply the track selection override
    trackSelector.setParameters(
        trackSelector.buildUponParameters().setOverrideForType(override).build());
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public void setAudioTrackTypeDisabled(boolean disabled) {
    if (trackSelector == null) {
      throw new IllegalStateException(
          "Cannot set audio track type disabled: track selector is null");
    }
    // Only ever called once, right after creation — see this method's own
    // Dart-side doc comment (pigeons/messages.dart) for why toggling an
    // already-playing instance isn't safe.
    trackSelector.setParameters(
        trackSelector.buildUponParameters().setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, disabled).build());
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public @NonNull NativeVideoTrackData getVideoTracks() {
    List<ExoPlayerVideoTrackData> videoTracks = new ArrayList<>();

    // Get the current tracks from ExoPlayer
    Tracks tracks = exoPlayer.getCurrentTracks();

    // Iterate through all track groups
    for (int groupIndex = 0; groupIndex < tracks.getGroups().size(); groupIndex++) {
      Tracks.Group group = tracks.getGroups().get(groupIndex);

      // Only process video tracks
      if (group.getType() == C.TRACK_TYPE_VIDEO) {
        for (int trackIndex = 0; trackIndex < group.length; trackIndex++) {
          Format format = group.getTrackFormat(trackIndex);
          boolean isSelected = group.isTrackSelected(trackIndex);

          // Create video track data with metadata
          ExoPlayerVideoTrackData videoTrack =
              new ExoPlayerVideoTrackData(
                  (long) groupIndex,
                  (long) trackIndex,
                  format.label,
                  isSelected,
                  getFormatValue(format.bitrate),
                  getFormatValue(format.width),
                  getFormatValue(format.height),
                  getFormatValue(format.frameRate),
                  format.codecs != null ? format.codecs : null);

          videoTracks.add(videoTrack);
        }
      }
    }
    return new NativeVideoTrackData(videoTracks);
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public void enableAutoVideoQuality() {
    if (trackSelector == null) {
      throw new IllegalStateException("Cannot enable auto video quality: track selector is null");
    }

    // Clear video track override to enable adaptive streaming
    trackSelector.setParameters(
        trackSelector.buildUponParameters().clearOverridesOfType(C.TRACK_TYPE_VIDEO).build());
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @Override
  public void selectVideoTrack(long groupIndex, long trackIndex) {
    if (trackSelector == null) {
      throw new IllegalStateException("Cannot select video track: track selector is null");
    }

    // Get current tracks
    Tracks tracks = exoPlayer.getCurrentTracks();

    if (groupIndex < 0 || groupIndex >= tracks.getGroups().size()) {
      throw new IllegalArgumentException(
          "Cannot select video track: groupIndex "
              + groupIndex
              + " is out of bounds (available groups: "
              + tracks.getGroups().size()
              + ")");
    }

    Tracks.Group group = tracks.getGroups().get((int) groupIndex);

    // Verify it's a video track
    if (group.getType() != C.TRACK_TYPE_VIDEO) {
      throw new IllegalArgumentException(
          "Cannot select video track: group at index "
              + groupIndex
              + " is not a video track (type: "
              + group.getType()
              + ")");
    }

    // Verify the track index is valid
    if (trackIndex < 0 || (int) trackIndex >= group.length) {
      throw new IllegalArgumentException(
          "Cannot select video track: trackIndex "
              + trackIndex
              + " is out of bounds (available tracks in group: "
              + group.length
              + ")");
    }

    // Get the track group and create a selection override
    TrackGroup trackGroup = group.getMediaTrackGroup();
    TrackSelectionOverride override = new TrackSelectionOverride(trackGroup, (int) trackIndex);

    // Check if the new track has different dimensions than the current track
    Format currentFormat = exoPlayer.getVideoFormat();
    Format newFormat = trackGroup.getFormat((int) trackIndex);
    boolean dimensionsChanged =
        currentFormat == null
            || currentFormat.width != newFormat.width
            || currentFormat.height != newFormat.height;

    // When video dimensions change, we need to force a complete renderer reset to avoid
    // surface rendering issues. We do this by temporarily disabling the video track type,
    // which causes ExoPlayer to release the current video renderer and MediaCodec decoder.
    // After a brief delay, we re-enable video with the new track selection, which creates
    // a fresh renderer properly configured for the new dimensions.
    //
    // Why is this necessary?
    // When switching between video tracks with different resolutions (e.g., 720p to 1080p),
    // the existing video surface and MediaCodec decoder may not properly reconfigure for the
    // new dimensions. This can cause visual glitches where the video appears in the wrong
    // position (e.g., top-left corner) or the old surface remains partially visible.
    // By disabling the video track type, we force ExoPlayer to completely release the
    // current renderer and decoder, ensuring a clean slate for the new resolution.
    //
    // References:
    // - ExoPlayer TrackSelection documentation:
    //   https://developer.android.com/media/media3/exoplayer/track-selection
    // - DefaultTrackSelector.setParameters() for track type disabling:
    //
    // https://developer.android.com/reference/androidx/media3/exoplayer/trackselection/DefaultTrackSelector.Parameters.Builder#setTrackTypeDisabled(int,boolean)
    // - This approach is necessary because ExoPlayer doesn't provide a direct API to force
    //   a renderer reset when dimensions change. Disabling and re-enabling the track type
    //   is the recommended way to ensure proper resource cleanup and reinitialization.
    // TODO(nateshmbhat): Remove this workaround once Media3 provides a supported
    // renderer reset path or reliable resolution-changing track switches.
    // https://github.com/flutter/flutter/issues/183824
    if (dimensionsChanged) {
      final boolean wasPlaying = exoPlayer.isPlaying();
      final long currentPosition = exoPlayer.getCurrentPosition();

      // Disable video track type to force renderer release
      trackSelector.setParameters(
          trackSelector
              .buildUponParameters()
              .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true)
              .build());

      // Re-enable video with the new track selection after allowing renderer to release.
      //
      // Why 150ms delay?
      // This delay is necessary to allow the MediaCodec decoder and video renderer to fully
      // release their resources before we attempt to create new ones. Without this delay,
      // the new decoder may be initialized before the old one is completely released, leading
      // to resource conflicts and rendering artifacts. The 150ms value was determined through
      // empirical testing across various Android devices and provides a reliable balance
      // between responsiveness and ensuring complete resource cleanup. Shorter delays (e.g.,
      // 50-100ms) were found to still cause glitches on some devices, while longer delays
      // would unnecessarily impact user experience.
      mainHandler.postDelayed(
          () -> {
            // Guard against player disposal during the delay. The isDisposed flag
            // is the authoritative check; the trackSelector null-check is kept for
            // safety even though it is set in the constructor.
            if (isDisposed || trackSelector == null) {
              return;
            }

            trackSelector.setParameters(
                trackSelector
                    .buildUponParameters()
                    .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, false)
                    .setOverrideForType(override)
                    .build());

            // Restore playback state
            exoPlayer.seekTo(currentPosition);
            if (wasPlaying) {
              exoPlayer.play();
            }
          },
          150);
      return;
    }

    // Apply the track selection override normally if dimensions haven't changed
    trackSelector.setParameters(
        trackSelector.buildUponParameters().setOverrideForType(override).build());
  }

  /** The wrapper created with this player's load control; null before it exists. */
  public void setLoadControl(@NonNull LiveBufferLoadControl control) {
    liveBufferLoadControl = control;
  }

  /**
   * Settings > Playback > Live buffer. A negative value selects Gradual: no reserve, normal fast
   * start, then {@link #cushionTick} earns the cushion by playing at 96 % speed. The raw value is
   * passed through because Off (0) and Gradual (-1) differ in the load control: Off holds a stall
   * for its floor, Gradual resumes at once.
   */
  void setLiveBuffer(long ms) {
    if (liveBufferLoadControl != null) {
      liveBufferLoadControl.setLiveReserveMs(ms);
    }
    liveGradual = ms < 0;
    resetCushion();
    if (liveGradual) {
      mainHandler.postDelayed(cushionTick, CUSHION_SAMPLE_MS);
    }
  }

  boolean isLiveGradual() {
    return liveGradual;
  }

  boolean isCushionSlow() {
    return cushionSlow;
  }

  private final Runnable cushionTick =
      new Runnable() {
        @Override
        public void run() {
          if (isDisposed || !liveGradual) {
            return;
          }
          final int state = exoPlayer.getPlaybackState();
          if (!exoPlayer.isCurrentMediaItemLive()) {
            setCushionSlow(false);
          } else if (exoPlayer.getPlayWhenReady()
              && (state == Player.STATE_READY || state == Player.STATE_BUFFERING)) {
            // A stall counts as an empty buffer.
            final long buffered =
                state == Player.STATE_READY ? exoPlayer.getTotalBufferedDuration() : 0;
            cushionSamples[cushionNext] = buffered;
            cushionNext = (cushionNext + 1) % cushionSamples.length;
            cushionCount = Math.min(cushionCount + 1, cushionSamples.length);
            long low = Long.MAX_VALUE;
            for (int i = 0; i < cushionCount; i++) {
              low = Math.min(low, cushionSamples[i]);
            }
            if (!cushionSlow && low < CUSHION_LOW_MS) {
              setCushionSlow(true);
            } else if (cushionSlow
                && cushionCount == cushionSamples.length
                && low >= CUSHION_OK_MS) {
              setCushionSlow(false);
            }
          }
          mainHandler.postDelayed(this, CUSHION_SAMPLE_MS);
        }
      };

  /**
   * Speed is the player's clock, not a video rate: ExoPlayer time-stretches the decoded audio
   * (pitch kept) and releases video frames against it, so picture and sound stay in sync. A
   * passthrough receiver cannot be slowed down, which is why this fork keeps every track decoded.
   */
  private void setCushionSlow(boolean slow) {
    if (cushionSlow == slow) {
      return;
    }
    final float current = exoPlayer.getPlaybackParameters().speed;
    // Never override a speed the viewer chose.
    if (current != 1f && current != CUSHION_SPEED) {
      return;
    }
    cushionSlow = slow;
    exoPlayer.setPlaybackParameters(new PlaybackParameters(slow ? CUSHION_SPEED : 1f));
    android.util.Log.i("VesperCushion", slow ? "building reserve" : "reserve ok");
  }

  private void resetCushion() {
    mainHandler.removeCallbacks(cushionTick);
    setCushionSlow(false);
    cushionCount = 0;
    cushionNext = 0;
    for (int i = 0; i < cushionSamples.length; i++) {
      cushionSamples[i] = 0;
    }
  }

  public void dispose() {
    isDisposed = true;
    liveGradual = false;
    mainHandler.removeCallbacksAndMessages(null);
    if (disposeHandler != null) {
      disposeHandler.onDispose();
    }
    if (exoPlayerEventListener != null) {
      exoPlayerEventListener.dispose();
      // VesperTV: detached before release. A 4K stream's release can pass
      // ExoPlayer's 500 ms timeout (Fire Stick), which reports an error, and
      // the in-place recovery then re-prepared the released player on the
      // main thread ("Ignoring messages sent after release").
      exoPlayer.removeListener(exoPlayerEventListener);
      exoPlayerEventListener = null;
    }
    exoPlayer.release();
    // After release: no loader reads the ring any more; the files go.
    releaseTimeshift();
  }
}
