package io.flutter.plugins.videoplayer;

import static org.junit.Assert.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

import android.app.ActivityManager;
import android.content.Context;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.util.ReflectionHelpers;

/** No streams opened. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 28)
public final class MultiviewBudgetTest {
  @Before
  public void setUp() {
    ReflectionHelpers.setStaticField(BufferBudget.class, "small", null);
  }

  @Test
  public void gridBudgetKeepsFallbackAndRestoresTwoScreenQuality() {
    var selector = mock(DefaultTrackSelector.class);
    var initial = new DefaultTrackSelector.Parameters.Builder()
        .setPreferredAudioLanguage("en").setMaxVideoSize(1920, 1080).build();
    when(selector.getParameters()).thenReturn(initial);
    doAnswer(call -> {
      var builder = (DefaultTrackSelector.Parameters.Builder) call.getArgument(0);
      when(selector.getParameters()).thenReturn(builder.build());
      return null;
    }).when(selector).setParameters(any(DefaultTrackSelector.Parameters.Builder.class));
    MultiviewBudget.apply(selector, 4);
    assertEquals(960, selector.getParameters().maxVideoWidth);
    assertEquals(540, selector.getParameters().maxVideoHeight);
    assertEquals(30, selector.getParameters().maxVideoFrameRate);
    assertTrue(selector.getParameters().exceedVideoConstraintsIfNecessary);
    assertEquals(initial.preferredAudioLanguages, selector.getParameters().preferredAudioLanguages);
    MultiviewBudget.apply(selector, 4);
    verify(selector, times(1)).setParameters(any(DefaultTrackSelector.Parameters.Builder.class));
    MultiviewBudget.apply(selector, 2);
    assertEquals(1920, selector.getParameters().maxVideoWidth);
    assertEquals(1080, selector.getParameters().maxVideoHeight);
    assertEquals(Integer.MAX_VALUE, selector.getParameters().maxVideoFrameRate);
    MultiviewBudget.apply(selector, 2);
    verify(selector, times(2)).setParameters(any(DefaultTrackSelector.Parameters.Builder.class));
  }

  private static Context device(long megabytes, boolean lowRam) {
    Context context = mock(Context.class);
    ActivityManager manager = mock(ActivityManager.class);
    when(context.getSystemService(Context.ACTIVITY_SERVICE)).thenReturn(manager);
    when(manager.isLowRamDevice()).thenReturn(lowRam);
    doAnswer(invocation -> {
      ActivityManager.MemoryInfo info = invocation.getArgument(0);
      info.totalMem = megabytes * 1024 * 1024;
      return null;
    }).when(manager).getMemoryInfo(any());
    return context;
  }

  @Test
  public void gridBufferIsSmallerOnSmallDevices() {
    assertEquals(16 * 1024 * 1024, MultiviewBudget.gridPlayerBytes(device(2048, false)));
    ReflectionHelpers.setStaticField(BufferBudget.class, "small", null);
    assertEquals(16 * 1024 * 1024, MultiviewBudget.gridPlayerBytes(device(4096, true)));
  }

  @Test
  public void gridBufferGivesLargerDevicesThirtyTwoMegabytes() {
    assertEquals(32 * 1024 * 1024, MultiviewBudget.gridPlayerBytes(device(4096, false)));
  }
}
