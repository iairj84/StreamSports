# Live TV pause, rewind and skip — implementation plan

Companion to `docs/superpowers/specs/2026-12-22-live-timeshift-design.md`.
Build in this order; keep the existing live path intact when timeshift is off
or unavailable.

## Task 1 — Native timeshift copy

Files under `third_party/video_player_android/android/src/main/java/io/flutter/plugins/videoplayer/`:

- Add `Timeshift.java` (GPL-3.0 upstream header kept): rolling disk/memory
  copy, PCR/keyframe index, jump/state, reopen with `TsResend`, trim, cleanup,
  absolute-position jump and synthetic timing fields in `state()`.
- Add `TimeshiftDataSource.java`, `TsResend.java`, `LiveThreads.java`.
- Add `Timeshift.Jump` helpers for `jump(deltaMs, bufferedMs)`,
  `jumpToBehind(behindMs, bufferedMs)` / `jumpToLive(bufferedMs)`.

## Task 2 — Wire the copy into the player

- `VideoAsset`: expose optional `Timeshift` (`timeshift()`).
- `HttpVideoAsset`: lazily create one `Timeshift` for progressive `UNKNOWN`
  streams with `context.getCacheDir()`, wrap the configured HTTP factory in
  `TimeshiftDataSource`, keep `LiveTsExtractors`. HLS/DASH untouched.
- `PlatformViewVideoPlayer.create`: attach the asset's `Timeshift` to the
  player after construction.
- `VideoPlayer`: add `attachTimeshift`, `setTimeshift`, `timeshiftState`,
  `timeshiftJump`, `timeshiftSeek`, `timeshiftGoLive`, `timeshiftHoldsSeek`;
  guard `seekTo` while active; release on dispose. Notify the event listener
  after jumps so live recovery resets its progress clock.
- `ExoPlayerEventListener`: add a small `timeshiftJumped()` hook to reset
  `LivePlaybackRecovery` progress.

## Task 3 — Timeline bridge and native tests

- `PlaybackTimelineBridge`:
  - add `setTimeshift` and `timeshiftState` calls;
  - `snapshot` returns a synthetic seekable live map when timeshift is on;
  - `seek` maps through the copy using the sliding-window anchor;
  - `goLive` uses the copy's live edge when timeshift is on.
- Add package-private helpers for synthetic snapshot/seek mapping so tests do
  not need real ExoPlayers.
- Add `TimeshiftTest.java` (adapted from upstream, GPL-3.0 header) covering
  index, takeover, pause/resume, jump/live, reopen/resend, memory cap, trim,
  non-TS and switch-off.
- Extend `PlaybackTimelineBridgeTest` for synthetic snapshot/seek and go-live
  mapping.
- Update `third_party/video_player_android/PATCHES.md` with the new patch.

## Task 4 — Dart services and settings

- Add `lib/services/live_timeshift.dart`: rewinds minute choices
  (0/10/30/60, default 30), `configure`, `state`, `shouldArm` helper, bridge
  calls.
- `lib/utils/skip_step.dart`: skip choices 5/10/15/30/60, default 10,
  `ValueNotifier<int> skipSeconds`.
- `StorageService` + `AppConstants`: `getLiveRewindMinutes` /
  `setLiveRewindMinutes`, `getSkipSeconds` / `setSkipSeconds` with validation
  and defaults.
- `PlaybackService`: initialise `skipSeconds` from storage; arm timeshift in
  `_readyToPlay` only for fresh live non-catch-up playback; never for VOD or
  catch-up.
- `PlaybackTimeline`: add `timeshift`; `hasDvr` uses `duration >= 1000` when
  timeshift, otherwise the existing 30 s threshold.
- `PlaybackTimelineBridge`: keep existing methods; add `setTimeshift` and
  `timeshiftState` wrappers if needed by `LiveTimeshift`; add `timeshiftBudget`
  from `Timeshift.storageBudget(cacheDir)` for the settings advice.
- Settings screen: add `Live TV pause & rewind` and `Skip buttons` dialogs,
  persist and update the notifier. Show free space, effective cap and
  recommended window from `timeshiftBudget`. Add English strings and update
  l10n dictionaries/fixture so parity tests pass.

## Task 5 — Player controls

- `PlayerTransport`:
  - listen to `skipSeconds` so skip offsets, hold offset and tooltips/icons
    follow the setting;
  - live skip/rewind/forward use the existing `_seek` path (bridge maps to
    timeshift jumps once the synthetic timeline is active);
  - pause/play and Go live continue through existing controls.
- `PlayerAction`: allow an icon widget so 15/60 s skip steps can show the
  number in a round arrow; keep 5/10/30 Material icons.
- Labels/tooltips: dynamic `Back {seconds} seconds · hold for 1 minute` /
  `Forward {seconds} seconds · hold for 1 minute`; hold is
  `max(60, seconds)`.
- Ensure live timeshift shows the transport (at least 1 s of copy) and pause
  works before the copy has grown to 30 s.

## Task 6 — Dart tests and docs

- Add `test/live_timeshift_test.dart`: defaults/validation, arming rules,
  bridge configure payloads, synthetic timeline parsing, under-30 s control
  availability, skip setting behavior.
- Extend `test/player_polish_test.dart` with a live timeshift widget test if
  needed to verify skip buttons and pause/play on the synthetic timeline.
- Update `docs/NOTES.md`, `CHANGELOG.md` (Unreleased entry), and run:
  - `flutter analyze`
  - focused Flutter tests: live timeshift, player polish, l10n parity,
    settings/phone/live buffer tests
  - native Gradle unit tests if `android/gradlew` can run the plugin module.
- Report what was not tested on a real device/emulator.
