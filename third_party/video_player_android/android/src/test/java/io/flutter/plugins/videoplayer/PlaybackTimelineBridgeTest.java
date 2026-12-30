package io.flutter.plugins.videoplayer;

import static org.junit.Assert.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

import android.util.LongSparseArray;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.Timeline;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.util.Map;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 28)
public final class PlaybackTimelineBridgeTest {
  private ExoPlayer player;
  private long windowStart;

  @Before public void setUp() {
    player = mock(ExoPlayer.class);
    Timeline timeline = mock(Timeline.class);
    when(player.getCurrentTimeline()).thenReturn(timeline);
    when(timeline.isEmpty()).thenReturn(false);
    when(timeline.getWindow(anyInt(), any(Timeline.Window.class))).thenAnswer(call -> {
      Timeline.Window window = call.getArgument(1);
      window.windowStartTimeMs = windowStart;
      return window;
    });
    when(player.getDuration()).thenReturn(600000L);
    when(player.isCurrentMediaItemLive()).thenReturn(true);
    when(player.isCurrentMediaItemSeekable()).thenReturn(true);
    when(player.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)).thenReturn(true);
    windowStart = 1000000L;
  }
  @Test public void nonzeroLiveDurationDoesNotProveSeekability() {
    when(player.isCurrentMediaItemSeekable()).thenReturn(false);
    assertFalse(PlaybackTimelineBridge.canSeek(player));
    assertFalse(PlaybackTimelineBridge.seek(player, 120000, null, true));
    verify(player, never()).seekTo(anyLong());
    assertEquals(false, PlaybackTimelineBridge.snapshot(player).get("seekable"));
  }
  @Test public void releasedDragTracksTheMovingLiveWindow() {
    windowStart = 1010000L;
    assertTrue(PlaybackTimelineBridge.seek(player, 250000, 1000000L, true));
    verify(player).seekTo(240000L);
  }
  @Test public void expiredAndFuturePositionsClampToTheCurrentWindow() {
    assertTrue(PlaybackTimelineBridge.seek(player, -5000, null, true));
    verify(player).seekTo(0L);
    assertTrue(PlaybackTimelineBridge.seek(player, 900000, null, true));
    verify(player).seekTo(600000L);
  }
  @Test public void changedMediaOrMissingCommandCannotApplyAnOldLiveSeek() {
    when(player.isCurrentMediaItemLive()).thenReturn(false);
    assertFalse(PlaybackTimelineBridge.seek(player, 20000, null, true));
    when(player.isCurrentMediaItemLive()).thenReturn(true);
    when(player.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)).thenReturn(false);
    assertFalse(PlaybackTimelineBridge.seek(player, 20000, null, true));
    verify(player, never()).seekTo(anyLong());
  }
  @Test public void unknownWindowStartIsNotSentAsATimestamp() {
    windowStart = C.TIME_UNSET;
    Map<String, Object> data = PlaybackTimelineBridge.snapshot(player);
    assertFalse(data.containsKey("windowStart"));
    assertEquals(true, data.get("live"));
  }
  @Test public void timeshiftSnapshotIsASeekableLiveTimelineAnchoredAtOldest() {
    Map<String, Object> state = new java.util.HashMap<>();
    state.put("on", true);
    state.put("availableMs", 60000L);
    state.put("behindMs", 15000L);
    state.put("oldestMs", 5000000L);
    Map<String, Object> data = PlaybackTimelineBridge.timeshiftSnapshot(state);
    assertEquals(true, data.get("seekable"));
    assertEquals(true, data.get("live"));
    assertEquals(true, data.get("timeshift"));
    assertEquals(60000L, data.get("duration"));
    assertEquals(45000L, data.get("position"));
    assertEquals(60000L, data.get("buffered"));
    assertEquals(60000L, data.get("defaultPosition"));
    assertEquals(5000000L, data.get("windowStart"));
  }
  @Test public void timeshiftSnapshotClampsPositionToTheKeptWindow() {
    Map<String, Object> state = new java.util.HashMap<>();
    state.put("availableMs", 10000L);
    state.put("behindMs", 30000L);
    state.put("oldestMs", 100L);
    Map<String, Object> data = PlaybackTimelineBridge.timeshiftSnapshot(state);
    assertEquals(10000L, data.get("duration"));
    assertEquals(0L, data.get("position"));
  }
  @Test public void timeshiftBudgetNeedsNoActivePlayer() {
    File cache = new File(System.getProperty("java.io.tmpdir"));
    PlaybackTimelineBridge bridge = new PlaybackTimelineBridge(
        mock(BinaryMessenger.class), new LongSparseArray<>(), cache);
    MethodChannel.Result result = mock(MethodChannel.Result.class);
    bridge.onMethodCall(new MethodCall("timeshiftBudget", null), result);
    verify(result).success(any(Map.class));

    PlaybackTimelineBridge noCache = new PlaybackTimelineBridge(
        mock(BinaryMessenger.class), new LongSparseArray<>());
    MethodChannel.Result missing = mock(MethodChannel.Result.class);
    noCache.onMethodCall(new MethodCall("timeshiftBudget", null), missing);
    verify(missing).success(null);
  }

  @Test public void setFrameThinningReachesThinCapablePlayersOnly() {
    LongSparseArray<VideoPlayer> players = new LongSparseArray<>();
    var texture = mock(io.flutter.plugins.videoplayer.texture.TextureVideoPlayer.class);
    when(texture.getExoPlayer()).thenReturn(player);
    when(texture.setFrameThinning(true, true)).thenReturn(true);
    players.put(7L, texture);
    var platform = mock(VideoPlayer.class);
    when(platform.getExoPlayer()).thenReturn(player);
    when(platform.setFrameThinning(true, true)).thenReturn(false);
    players.put(8L, platform);
    PlaybackTimelineBridge bridge = new PlaybackTimelineBridge(mock(BinaryMessenger.class), players);

    MethodChannel.Result result = mock(MethodChannel.Result.class);
    Map<String, Object> args = new java.util.HashMap<>();
    args.put("playerId", 7);
    args.put("on", true);
    args.put("strong", true);
    bridge.onMethodCall(new MethodCall("setFrameThinning", args), result);
    verify(texture).setFrameThinning(true, true);
    verify(result).success(true);

    MethodChannel.Result platformResult = mock(MethodChannel.Result.class);
    args.put("playerId", 8);
    bridge.onMethodCall(new MethodCall("setFrameThinning", args), platformResult);
    verify(platform).setFrameThinning(true, true);
    verify(platformResult).success(false);
  }
}
