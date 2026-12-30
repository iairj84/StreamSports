package io.flutter.plugins.videoplayer;

import static org.junit.Assert.*;
import static org.mockito.Mockito.*;

import android.app.Activity;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

/** Native Multiview tile surfaces: claimed before prepare and moved by Dart rects. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 28)
public final class MultiviewTilesTest {
  private MultiviewTiles tiles;
  private ViewGroup content;
  private Activity activity;

  @Before
  public void setUp() {
    tiles = new MultiviewTiles(mock(BinaryMessenger.class));
    activity = Robolectric.buildActivity(Activity.class).setup().get();
    tiles.setActivity(activity);
    content = activity.findViewById(android.R.id.content);
  }

  @After
  public void tearDown() {
    tiles.dispose();
  }

  private void call(String name, Map<String, Object> arguments) {
    tiles.onMethodCall(new MethodCall(name, arguments), mock(MethodChannel.Result.class));
  }

  private void place(long... ids) {
    List<Map<String, Object>> list = new ArrayList<>();
    for (int i = 0; i < ids.length; i++) {
      Map<String, Object> tile = new HashMap<>();
      tile.put("playerId", ids[i]);
      tile.put("left", 10 + i * 100);
      tile.put("top", 20 + i * 50);
      tile.put("width", 320);
      tile.put("height", 180);
      tile.put("overlay", 0);
      list.add(tile);
    }
    Map<String, Object> args = new HashMap<>();
    args.put("tiles", list);
    call("setTiles", args);
  }

  private SurfaceView claim(long id) {
    call("nextIsTile", new HashMap<>());
    SurfaceHolder holder = tiles.claimTile(id);
    assertNotNull(holder);
    SurfaceView view = tiles.tileView(id);
    assertNotNull(view);
    return view;
  }

  @Test
  public void oneNextIsTileClaimsOnePlayerAndTexturePlayersStayTextures() {
    MethodChannel.Result result = mock(MethodChannel.Result.class);
    tiles.onMethodCall(new MethodCall("nextIsTile", new HashMap<>()), result);
    verify(result).success(true);
    assertNotNull(tiles.claimTile(1L));
    assertNull(tiles.claimTile(2L));
    assertEquals(1, content.getChildCount());
  }

  @Test
  public void withoutAnActivityNextIsTileRefusesSoThePlayerStaysOnTexture() {
    tiles.setActivity(null);
    MethodChannel.Result result = mock(MethodChannel.Result.class);
    tiles.onMethodCall(new MethodCall("nextIsTile", new HashMap<>()), result);
    verify(result).success(false);
    assertNull(tiles.claimTile(1L));
  }

  @Test
  public void clearTilesDropsAPendingTileRequest() {
    call("nextIsTile", new HashMap<>());
    tiles.clearTiles();
    assertNull(tiles.claimTile(1L));
    assertEquals(0, content.getChildCount());
  }

  @Test
  public void placedTileIsBehindFlutterAtItsPhysicalRect() {
    SurfaceView view = claim(7L);
    assertEquals(0, content.indexOfChild(view));
    place(7L);
    FrameLayout.LayoutParams params = (FrameLayout.LayoutParams) view.getLayoutParams();
    assertEquals(10, params.leftMargin);
    assertEquals(20, params.topMargin);
    assertEquals(320, params.width);
    assertEquals(180, params.height);
  }

  @Test
  public void unlistedTileMovesOffScreenWithoutResizing() {
    SurfaceView first = claim(7L);
    SurfaceView second = claim(8L);
    place(7L, 8L);
    place(7L);
    FrameLayout.LayoutParams stays = (FrameLayout.LayoutParams) first.getLayoutParams();
    assertEquals(10, stays.leftMargin);
    assertEquals(320, stays.width);
    FrameLayout.LayoutParams hidden = (FrameLayout.LayoutParams) second.getLayoutParams();
    assertTrue("left margin " + hidden.leftMargin, hidden.leftMargin > 20);
    assertEquals(320, hidden.width);
    assertEquals(180, hidden.height);
  }

  @Test
  public void movingATileKeepsTheSameSurfaceView() {
    SurfaceView view = claim(7L);
    place(7L);
    place(7L);
    assertSame(view, tiles.tileView(7L));
    assertEquals(1, content.getChildCount());
  }

  @Test
  public void disposalAndActivityDetachRemoveTileViews() {
    SurfaceView view = claim(7L);
    tiles.onPlayerDisposed(7L);
    assertNull(view.getParent());
    assertNull(tiles.tileView(7L));
    claim(8L);
    tiles.setActivity(null);
    assertEquals(0, content.getChildCount());
  }

  @Test
  public void resetRefreshHandsTheDisplayBackToTheTv() {
    MultiviewTiles.setPreferredDisplayModeIdForTest(activity, 7);
    assertEquals(7, activity.getWindow().getAttributes().preferredDisplayModeId);
    MethodChannel.Result result = mock(MethodChannel.Result.class);
    tiles.onMethodCall(new MethodCall("resetRefresh", null), result);
    assertEquals(0, activity.getWindow().getAttributes().preferredDisplayModeId);
    verify(result).success(null);
  }

  @Test
  public void detachingTheActivityClearsAPreferredDisplayMode() {
    MultiviewTiles.setPreferredDisplayModeIdForTest(activity, 5);
    tiles.setActivity(null);
    assertEquals(0, activity.getWindow().getAttributes().preferredDisplayModeId);
  }

  @Test
  public void matchRefreshWithoutAnActivityReportsNoChange() {
    tiles.setActivity(null);
    MethodChannel.Result result = mock(MethodChannel.Result.class);
    Map<String, Object> args = new HashMap<>();
    args.put("fps", 50.0);
    tiles.onMethodCall(new MethodCall("matchRefresh", args), result);
    verify(result).success(false);
  }
}
