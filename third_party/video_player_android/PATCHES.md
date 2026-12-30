# Local patches on top of upstream video_player_android 2.12.2

This directory is a patched copy of the pub.dev package
[`video_player_android` 2.12.2](https://pub.dev/packages/video_player_android/versions/2.12.2),
pinned via `dependency_overrides` in the root `pubspec.yaml`.
Keep the native versions and downstream notices in sync when updating it.

## Baseline

Commit `e839d1c` ("Release 0.1.5") imported the pristine upstream tree
(55 files, additions only). Every divergence below is a later commit that
touched this directory; nothing else differs from upstream 2.12.2.

## Patch list (oldest first)

### 1. Buffer policy — trade start-up time for a deeper playback buffer
Commit `e0bf5fa` ("Let the viewer trade start-up time for a deeper playback
buffer.", 2026-11-07). Adds a `buffer_policy.dart` surface and plumbs a
policy option through the pigeon messages into the ExoPlayer setup:

- `lib/src/buffer_policy.dart` (new)
- `lib/src/android_video_player.dart`, `lib/video_player_android.dart`
- `pigeons/messages.dart`, `lib/src/messages.g.dart`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerOptions.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerPlugin.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/platformview/PlatformViewVideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/Messages.kt`

### 2. Live buffer reserve and Gradual mode for live channels
Commit `8c8921a` ("Add a live buffer reserve and Gradual mode for live
channels"). Adds a live-only `LoadControl` plus its Java bridge and wires it
into the player and platform view:

- `android/src/main/java/io/flutter/plugins/videoplayer/LiveBufferLoadControl.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/LiveBufferBridge.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerPlugin.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/platformview/PlatformViewVideoPlayer.java`

### 3. MediaPeriodId import fix for the live load control
Commit `422fe8b` ("Import the live load control's MediaPeriodId from its
enclosing class"). One-line import fix in `LiveBufferLoadControl.java`.

### 4. A stall floor for the main player's live reserve (BUF-001)
LiveBufferLoadControl keeps the raw Live buffer value (negative is Gradual, 0
is Off) instead of collapsing both to zero, records whether a Buffering preset
is set, and holds a stall for 3 s when the viewer has chosen nothing:

- `android/src/main/java/io/flutter/plugins/videoplayer/LiveBufferLoadControl.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/platformview/PlatformViewVideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayer.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/LiveBufferLoadControlTest.java` (new)

### 5. Native Multiview tiles for Android TV
Ported from VesperTV's native Multiview tile path. On TV, each Multiview
player draws into its own `SurfaceView` behind Flutter instead of a texture:

- `android/src/main/java/io/flutter/plugins/videoplayer/MultiviewTiles.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerOptions.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/texture/TextureVideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerPlugin.java` (ActivityAware)

The Dart side (`lib/widgets/native_tile_hole.dart`, `MultiviewSession`,
`MultiviewScreen`, `lib/main.dart`) and the transparent TV window in
`android/app/src/main/kotlin/com/nox/nox_iptv/MainActivity.kt` belong to the
same change.

### 6. Live TV pause, rewind and skip over one connection (Android MPEG-TS)
Ported from VesperTV's rolling-copy design. For progressive live MPEG-TS on
the main platform-view player only, the player's open provider connection
becomes a writer that fills a rolling disk/memory copy; the player reads that
copy, so pausing stops playback rather than downloading and skip/rewind moves a
pointer in the copy. HLS, DASH, RTSP, local/finite streams and Multiview tiles
keep the existing path.

- `android/src/main/java/io/flutter/plugins/videoplayer/Timeshift.java` (new, GPL-3.0)
- `android/src/main/java/io/flutter/plugins/videoplayer/TimeshiftDataSource.java` (new, GPL-3.0)
- `android/src/main/java/io/flutter/plugins/videoplayer/TsResend.java` (new, GPL-3.0)
- `android/src/main/java/io/flutter/plugins/videoplayer/LiveThreads.java` (new, GPL-3.0)
- `android/src/main/java/io/flutter/plugins/videoplayer/HttpVideoAsset.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoAsset.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/ExoPlayerEventListener.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/PlaybackTimelineBridge.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayerPlugin.java` (passes the cache dir for `timeshiftBudget`)
- `android/src/main/java/io/flutter/plugins/videoplayer/platformview/PlatformViewVideoPlayer.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/TimeshiftTest.java` (new)
- `android/src/test/java/io/flutter/plugins/videoplayer/PlaybackTimelineBridgeTest.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/VideoPlayerTest.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/VideoAssetTest.java`

Not ported: VesperTV's `TsSplice` (PID/timestamp remapping for Tuliprox source
switches). A changed codec/PID after an encoder restart is handled by the
existing live recovery reload, not continued inside the copy. `HttpVideoAsset`
keeps the repository's `LiveTsExtractors` (captions/corrupt-audio guard).

### 7. Multiview frame saver, lighter copies and display refresh matching
Ported from VesperTV's Multiview overload handling. Grid texture players
(marked with `mixWithOthers`) swap the stock `MediaCodecVideoRenderer` for
`ThinningVideoRenderer`, which skips only non-reference H.264/HEVC frames
(1 in 2, or 1 in 3 when strong) and never keyframes, referenced frames,
interlaced or unreadable-SPS streams, low-frame-rate or other codecs.
`setFrameThinning` on the existing `iptv-app/playback-timeline` channel
controls it; turning thinning off resets the probe. `health` adds decoder drop
and thinning counters plus `sourceFps` from the 16-frame PTS `FrameRateProbe`.
`MultiviewTiles` adds `matchRefresh`/`resetRefresh` at the current resolution
through the shared `DisplayModePolicy` (50/60 Hz families only):

- `android/src/main/java/io/flutter/plugins/videoplayer/FrameThinning.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/FrameRateProbe.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/DisplayModePolicy.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/ThinningVideoRenderer.java` (new)
- `android/src/main/java/io/flutter/plugins/videoplayer/MultiviewTiles.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/PlaybackTimelineBridge.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/VideoPlayer.java`
- `android/src/main/java/io/flutter/plugins/videoplayer/texture/TextureVideoPlayer.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/ThinningVideoRendererTest.java` (new)
- `android/src/test/java/io/flutter/plugins/videoplayer/FrameRateProbeTest.java` (new)
- `android/src/test/java/io/flutter/plugins/videoplayer/DisplayModePolicyTest.java` (new)
- `android/src/test/java/io/flutter/plugins/videoplayer/MultiviewTilesTest.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/PlaybackTimelineBridgeTest.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/TextureVideoPlayerTest.java`

The Dart side (`lib/utils/multiview_frame_saver.dart`,
`lib/services/multiview_overload.dart`, `lib/utils/refresh_rate.dart`,
`lib/services/playlist_manager.dart`, `lib/services/storage_service.dart`,
`lib/widgets/native_tile_hole.dart`, `lib/screens/multiview_screen.dart`,
`lib/screens/settings/general_settings_screen.dart` and the l10n dictionaries)
belongs to the same change.

### 8. Frozen-picture recovery on the main live player

A provider reconnect while the rolling copy is active can stop the hardware
decoder drawing frames while audio keeps the player clock moving. The main
player now starts the existing frozen-video watchdog when live recovery is
enabled (`enableLiveRecovery`): unchanged rendered-frame count across two 2 s
samples while the position advanced at least 3 s stops and re-prepares the
player in place. The watchdog only arms after rendered frames advance, and
waits for new frames after a recovery, so still or non-rendering tracks do not
restart forever. VOD is unchanged; tiles already ran the watchdog:

- `android/src/main/java/io/flutter/plugins/videoplayer/ExoPlayerEventListener.java`
- `android/src/test/java/io/flutter/plugins/videoplayer/LivePlaybackRecoveryTest.java`

## Upgrading the fork

1. Download the pristine upstream tag for the new version and diff it
   against `e839d1c:third_party/video_player_android` to confirm the
   baseline moved cleanly.
2. Re-apply the eight patches above in order (or cherry-pick the commits
   onto the new tree and resolve conflicts).
3. Regenerate the pigeon outputs if `pigeons/messages.dart` changed
   (`lib/src/messages.g.dart`, `Messages.kt`), update the version in this
   directory's `pubspec.yaml`, and extend this file with the new baseline.
4. Re-run the app's playback and live-buffer tests; the analysis exclusion
   for `third_party/**` in the root `analysis_options.yaml` means analyzer
   drift here stays silent, so tests are the safety net.
