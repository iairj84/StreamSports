package io.flutter.plugins.videoplayer;

import android.util.LongSparseArray;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.Timeline;
import androidx.media3.common.util.UnstableApi;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.util.HashMap;
import java.util.Map;

/** Reads the existing player's timeline. Never opens a stream or adds a player. */
@OptIn(markerClass = UnstableApi.class)
final class PlaybackTimelineBridge implements MethodChannel.MethodCallHandler {
  private final LongSparseArray<VideoPlayer> players;
  @Nullable private final File cacheDir;
  private final MethodChannel channel;

  PlaybackTimelineBridge(BinaryMessenger messenger, LongSparseArray<VideoPlayer> players) {
    this(messenger, players, null);
  }

  PlaybackTimelineBridge(
      BinaryMessenger messenger,
      LongSparseArray<VideoPlayer> players,
      @Nullable File cacheDir) {
    this.players = players;
    this.cacheDir = cacheDir;
    channel = new MethodChannel(messenger, "iptv-app/playback-timeline");
    channel.setMethodCallHandler(this);
  }

  void dispose() { channel.setMethodCallHandler(null); }

  /** Synthetic timeline for an active rolling live copy: 0 = oldest kept, duration = live edge. */
  static Map<String, Object> timeshiftSnapshot(Map<String, Object> state) {
    long available = Math.max(0, number(state.get("availableMs")));
    long behind = Math.max(0, number(state.get("behindMs")));
    long oldest = Math.max(0, number(state.get("oldestMs")));
    long position = Math.max(0, Math.min(available, available - behind));
    Map<String, Object> data = new HashMap<>();
    data.put("seekable", true);
    data.put("live", true);
    data.put("timeshift", true);
    data.put("duration", available);
    data.put("position", position);
    data.put("buffered", available);
    data.put("defaultPosition", available);
    data.put("windowStart", oldest);
    return data;
  }

  private static long number(Object value) {
    return value instanceof Number ? ((Number) value).longValue() : 0L;
  }

  static boolean canSeek(Player player) {
    return player.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)
        && player.isCurrentMediaItemSeekable() && player.getDuration() > 0;
  }

  static Map<String, Object> snapshot(Player player) {
    Map<String, Object> data = new HashMap<>();
    Timeline timeline = player.getCurrentTimeline();
    if (timeline.isEmpty()) return data;
    Timeline.Window window = timeline.getWindow(player.getCurrentMediaItemIndex(), new Timeline.Window());
    data.put("seekable", canSeek(player));
    data.put("live", player.isCurrentMediaItemLive());
    data.put("duration", Math.max(0, player.getDuration()));
    data.put("position", Math.max(0, player.getCurrentPosition()));
    data.put("buffered", Math.max(0, player.getBufferedPosition()));
    data.put("defaultPosition", Math.max(0, window.getDefaultPositionMs()));
    if (window.windowStartTimeMs != C.TIME_UNSET) data.put("windowStart", window.windowStartTimeMs);
    return data;
  }

  static boolean seek(Player player, long position, Long originalStart, boolean liveOnly) {
    if (!canSeek(player) || (liveOnly && !player.isCurrentMediaItemLive())) return false;
    Timeline timeline = player.getCurrentTimeline();
    if (timeline.isEmpty()) return false;
    Timeline.Window window = timeline.getWindow(player.getCurrentMediaItemIndex(), new Timeline.Window());
    // A sliding window can move while the viewer is dragging the scrubber.
    if (originalStart != null && window.windowStartTimeMs != C.TIME_UNSET) {
      position += originalStart - window.windowStartTimeMs;
    }
    player.seekTo(Math.max(0, Math.min(player.getDuration(), position)));
    return true;
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    if ("timeshiftBudget".equals(call.method)) {
      result.success(Timeshift.storageBudget(cacheDir));
      return;
    }
    Number id = call.argument("playerId");
    VideoPlayer video = id == null ? null : players.get(id.longValue());
    if (video == null) { result.success(null); return; }
    Player player = video.getExoPlayer();
    try {
      switch (call.method) {
        case "setTimeshift": {
          Number minutes = call.argument("minutes");
          String reason = video.setTimeshift(Boolean.TRUE.equals(call.argument("on")),
              minutes == null ? 0 : minutes.intValue());
          Map<String, Object> answer = new HashMap<>();
          answer.put("on", reason == null);
          if (reason != null) answer.put("reason", reason);
          result.success(answer);
          break;
        }
        case "timeshiftState":
          result.success(video.timeshiftState());
          break;
        case "timeshiftJump": {
          Number delta = call.argument("deltaMs");
          result.success(video.timeshiftJump(delta == null ? 0 : delta.longValue()));
          break;
        }
        case "configureRecovery":
          if (Boolean.TRUE.equals(call.argument("live"))) video.enableLiveRecovery();
          result.success(true);
          break;
        case "multiviewBudget":
          Number screens = call.argument("screens");
          boolean texture = video instanceof io.flutter.plugins.videoplayer.texture.TextureVideoPlayer;
          if (texture && screens != null && video.trackSelector != null) {
            MultiviewBudget.apply(video.trackSelector, screens.intValue());
          }
          result.success(texture);
          break;
        case "setFrameThinning":
          result.success(
              video.setFrameThinning(
                  Boolean.TRUE.equals(call.argument("on")),
                  Boolean.TRUE.equals(call.argument("strong"))));
          break;
        case "health": result.success(video.playbackHealth()); break;
        case "snapshot": {
          Map<String, Object> timeshift = video.timeshiftState();
          result.success(timeshift != null && Boolean.TRUE.equals(timeshift.get("on"))
              ? timeshiftSnapshot(timeshift) : snapshot(player));
          break;
        }
        case "seek":
          Number position = call.argument("position");
          Number start = call.argument("windowStart");
          if (position != null && video.isTimeshiftActive()) {
            result.success(video.timeshiftSeek(position.longValue(),
                start == null ? null : start.longValue(),
                Boolean.TRUE.equals(call.argument("liveOnly"))));
          } else {
            result.success(position != null && seek(player, position.longValue(),
                start == null ? null : start.longValue(),
                Boolean.TRUE.equals(call.argument("liveOnly"))));
          }
          break;
        case "goLive":
          if (video.isTimeshiftActive()) {
            result.success(video.timeshiftGoLive());
          } else {
            boolean allowed = player.isCurrentMediaItemLive()
                && player.isCommandAvailable(Player.COMMAND_SEEK_TO_DEFAULT_POSITION);
            if (allowed) player.seekToDefaultPosition();
            result.success(allowed);
          }
          break;
        default: result.notImplemented();
      }
    } catch (RuntimeException error) {
      result.error("timeline_unavailable", "Playback timeline changed", null);
    }
  }
}
