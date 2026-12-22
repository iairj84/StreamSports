# Live TV pause, rewind and skip over one connection

Date: 22 December 2026
Status: design checked against the fork and upstream VesperTV; ready to build.
Source: `DECIMPROVEMENTS.MD` item 1.

## MPEG-TS limits checked first

These are the limits of the current Android player and of progressive MPEG-TS
live streams. They decide the shape of the feature, not just its UI.

### What Media3 can and cannot do with a live MPEG-TS stream

- The fork plays live channels as a progressive HTTP stream through
  `HttpVideoAsset` -> `DefaultDataSource` -> `DefaultMediaSourceFactory` with
  `LiveTsExtractors`. `LiveTsExtractors` keeps the stock `TsExtractor` in
  single-PMT mode, adds CEA-608 caption discovery, and guards damaged AC-3 /
  E-AC-3 packets.
- A live progressive stream has no duration and no seek map. Media3 reports it
  as live and not seekable; `DefaultMediaSourceFactory` creates one unbounded
  progressive load from the start. There is no native DVR window:
  `PlaybackTimelineBridge.canSeek` is false because
  `isCurrentMediaItemSeekable()` is false.
- There is no back buffer for a live stream. ExoPlayer's back buffer covers
  decoded/read data still held by the player, not minutes of past video.
  Pausing the player for long stops reading the socket; the provider's server
  can close the connection or the socket buffer can fill. Resuming can jump to
  the provider's current live edge or reconnect at "now".
- A progressive live stream cannot be seeked in the normal sense. Any seek
  restarts the media load. Pause/rewind therefore needs a local rolling copy
  and a new load at a chosen byte offset, not a timeline seek on the network
  stream.
- `video_player_hdr`'s `play()` calls `seekTo(Duration.zero)` when position
  equals duration. For a live stream both are zero, so resuming a paused live
  channel sends a seek to 0. With a local copy, that seek must be ignored
  while timeshift owns playback or it throws away the paused position.

### What the rolling-copy approach needs and its limits

The upstream VesperTV implementation (`dev-notes/live-pause.md`,
`Timeshift.java`, `TimeshiftDataSource.java`, `TsResend.java`, `TsSplice.java`)
was checked against this tree. Its limits apply here:

- **Stream type.** Only progressive MPEG-TS live HTTP streams: the response has
  no length, the request has no range/position, and the first byte is sync
  byte `0x47` with 188-byte packets. It does not work for HLS (`.m3u8`), DASH,
  RTSP, local files, or streams with a Content-Length. HLS has its own
  segment-based live window and is not handled by this copy. Catch-up
  playbacks are finite recordings and must not be armed.
- **One player.** Only the main Android platform-view player. Multiview and
  texture players keep their existing paths. A live channel has one provider
  connection: the writer thread takes over the player's already-open
  connection instead of opening a probe or second stream.
- **Timing index.** MPEG-TS gives no container seek index. The copy indexes
  stream time from the first PID that carries a PCR (following a new PCR PID
  if the old one is quiet for 3 s). If no PCR arrives within 3 s, wall-clock
  time is used. Entries are made every 200 ms of stream time and at keyframes
  (random-access flag at a PES start on the PCR PID). Audio packets flagged
  random-access are ignored.
- **Jump accuracy.** A jump lands at the last keyframe at or before the
  target, within 8 s. "Back to live" starts at a keyframe about 1 s before the
  newest byte; a target within 3 s of the newest byte snaps to live. Landing
  is therefore keyframe-accurate, not frame-accurate.
- **Pause past the window.** The rolling copy is capped by the setting in
  minutes and by storage. If the viewer pauses longer than the retained
  window, resume starts at the oldest kept keyframe; the missing minutes are
  not recoverable.
- **Provider reconnect and resend.** The provider can close a live connection
  or a read can fail. The writer reopens from "now"; a server often resends
  8-30 s of the stream on reconnect. `TsResend` drops already-received packets
  per PID using DTS/PTS (or PCR) so the copy does not play the same seconds
  twice. Reopening still happens after a real drop, so this is one connection
  at a time, not a guarantee against provider-side reconnects. The local HTTP
  data source keeps Media3's default 8 s read timeout; providers that pause
  longer than that between bursts will cause writer reopens (deduplicated by
  `TsResend`). Upstream raised this to 30 s for live streams; this change does
  not alter the shared VOD timeout.
- **Source changes.** Upstream also ports `TsSplice` for provider/source
  switches that change timestamps, PIDs or codec on the same connection
  (Tuliprox/Dispatcharr). That is Vesper-specific here. This first pass keeps
  timestamp continuity for normal reconnects through `TsResend`, and relies on
  the existing live recovery to re-prepare if an encoder restart changes the
  clock/program. A changed codec/PID source may still reload rather than
  continue in the copy.
- **Storage.** Copy blocks are 16 MB files under the app cache directory
  `timeshift/ring-*`. The maximum copy adapts to the device:
  `min(6 GB, free space - reserve, 75% of free space)`, where `reserve` is 10%
  of total storage clamped to 1–2 GB; every 64 MB written recomputes the same
  budget and shrinks the cap if free space fell (below the reserve, it trims
  enough to restore the room). If the resulting cap is under 256 MB, a cache
  write fails or the system
  clears the cache, the copy becomes memory-only: 2 MB blocks capped at
  `min(32 MB, heap / 8)`. Writing a live HD channel is
  roughly 1 MB/s, so storage wear is real; the setting can switch the feature
  off. Old rings left by a killed process are removed at the first arm of a
  process, and the ring is deleted on channel change, VOD/catch-up, switch-off
  and dispose.
- **Connection lifecycle.** Releasing a ring while a player load is reading it
  must not let that old load reconnect the old channel while the new channel
  opens. The data source waits for the load cancel (up to 3 s) before falling
  back to the network. Closing the writer connection and deleting files happens
  off the main thread.
- **Player recovery interaction.** The fork's `LivePlaybackRecovery` retries
  stalled live streams in place. While the viewer has paused with timeshift
  active it must stay paused; writer activity, not player reads, keeps the
  provider connection alive. Jumps reset the recovery progress clock.
- **Platforms.** Android only in this pass. Windows/iOS keep current behavior.

### What can be reused in this fork

- `PlaybackTimeline` + `PlaybackTimelineBridge` already expose a live seek bar,
  rewind/forward skip buttons, dragging with a sliding-window anchor and a
  Go live control when native reports a seekable live timeline. `hasDvr`
  currently requires `live && seekable && duration >= 30000`.
- Native callbacks go through one player instance; `PlaybackService` owns the
  controller lifecycle and knows whether playback is live, catch-up or VOD.
- Existing `LiveBufferLoadControl` and `LivePlaybackRecovery` remain in
  place. Timeshift wraps the data source, not the load control.

## Design

### Native copy

Port the GPL-3.0 upstream core into the vendored Android player, with the
upstream copyright/licence notices kept:

- `Timeshift.java` — rolling copy, index, jump/state, cleanup. Keep PCR timing,
  keyframes, disk/memory caps and `TsResend` integration. Expose synthetic
  timeline fields (`oldestMs`, `newestMs`, `behindMs`, `availableMs`) and an
  absolute-position jump for the bridge.
- `TimeshiftDataSource.java` — pass-through network source until Dart arms
  Timeshift for the current live channel; then take over the open connection
  on the next read; new loads (jumps) read the copy; switch-off returns to the
  network.
- `TsResend.java` — drop packets resent by the provider after a writer reopen.
- `LiveThreads.java` — run the writer/read source threads at video priority.

`HttpVideoAsset` lazily creates one `Timeshift` for progressive (`UNKNOWN`
streaming format) HTTP assets with the app cache directory, and wraps the
configured HTTP factory with `TimeshiftDataSource`. HLS/DASH assets keep the
existing factory. `VideoAsset` exposes the attached `Timeshift`; only
`PlatformViewVideoPlayer` attaches it to its `VideoPlayer` (not texture /
Multiview players).

`VideoPlayer` gets:

- `setTimeshift(on, minutes)` — only for a live stream with an attached copy;
  off/0 switches off, otherwise arms.
- `timeshiftState()` / `timeshiftJump(deltaMs)` / `timeshiftSeek(position,
  originalStart, liveOnly)` / `timeshiftGoLive()`.
- A guard in `seekTo()` while an active timeshift copy holds the live load, so
  the Dart controller's resume `seekTo(0)` keeps the paused frame.
- Release on dispose, VOD/catch-up if ever re-prepared, and source changes.

### Bridge and synthetic timeline

Extend the existing `iptv-app/playback-timeline` channel (no new channel, no
second player):

- `setTimeshift {playerId, on, minutes}` -> `{on, reason?}`.
- `timeshiftState {playerId}` -> native state map (includes `capBytes`).
- `timeshiftBudget {}` -> `{memoryOnly, capBytes, usableBytes, totalBytes,
  reserveBytes, recommendedMinutes}` from `Timeshift.storageBudget(cacheDir)`;
  needs no active player so Settings can ask before tuning in.
  `recommendedMinutes` is the longest preset that fits `capBytes` for typical
  HD at about 13 Mbit/s (0 = Off).
- `snapshot`: when timeshift is on, report a synthetic seekable live timeline:
  `live: true`, `seekable: true`, `timeshift: true`, `duration = availableMs`,
  `position = availableMs - behindMs` (where 0 is the oldest kept byte and
  duration is the live edge), `buffered = duration`,
  `defaultPosition = duration`, `windowStart = oldestMs`. Otherwise return the
  existing Media3 timeline unchanged.
- `seek`: when timeshift is on, adjust the released drag position using the
  current `oldestMs` (same sliding-window anchor rule), clamp it, and jump to
  the corresponding keyframe in the copy. A target at/past the live edge snaps
  to live.
- `goLive`: when timeshift is on, jump to the live edge; otherwise keep the
  existing `seekToDefaultPosition()` behavior.

Dart `PlaybackTimeline` gains `timeshift` and treats a timeshift timeline as
usable once it has at least one second of copy (`duration >= 1000`) rather than
the 30 s DVR threshold. Existing native timelines still need 30 s.

### Dart wiring

- `LiveTimeshift` service/helper (`lib/services/live_timeshift.dart`) owns the
  minutes choices (0/10/30/60, default 30) and bridge calls. `PlaybackService`
  arms it in `_readyToPlay` only for a fresh live channel that is not catch-up
  and not VOD. Arming happens after initialize on the shared player, so
  fullscreen and preview share one copy. Failure (HLS, unsupported stream) is
  ignored and playback continues on the existing path.
- Settings > Playback & preferences gets `Live TV pause & rewind` (Off,
  10/30/60 minutes, applies from the next channel) and `Skip buttons`
  (5/10/15/30/60 seconds, default 10). The pause & rewind row and dialog read
  `timeshiftBudget` to show free storage, the effective cap and reserve, and a
  recommended window for typical HD (with a memory-only warning on low storage
  or a full device); the dialog refresh also updates the row. If native storage
  info is unavailable, the row keeps the original description.
- `SkipStep` notifier carries the chosen skip seconds to `PlayerTransport`
  (updated when Settings changes). Skip tap uses the chosen step; hold keeps
  the 1-minute jump (or the chosen step if larger). Skip icons and tooltips
  reflect the step. Skip actions call the same timeline seek path, so they
  work on the timeshift copy on live TV and on VOD as before.
- Pause/Play and Go live continue through the existing controls. Resume after
  pause uses native play without a reset; Go live jumps to the copy's live edge
  and plays.

### State and cleanup

- Every live channel change/VOD/catch-up creates a new controller, so the old
  copy is released and deleted with the old player. Manual reload and
  `stop()` dispose the controller too.
- Multiple live channels / Multiview never arm a copy: only the shared main
  player's `VideoPlayer` has the Timeshift attachment. Texture players never
  expose timeshift methods, so the bridge answers `not a single stream`.
- No new provider connection is opened to arm or probe. The writer adopts the
  player's open connection; reconnects happen only after the provider closes
  or errors.

## Test plan

- Native Robolectric `TimeshiftTest`: PCR/wall-clock index and keyframes,
  takeover without a gap, pause keeps writer reading and resumes at the same
  byte, jump to keyframe / back to live, reopen after server close, resent
  packets are dropped, memory-only cap, old-file trim, non-MPEG-TS stays on
  the network, switch-off returns to the network, release while writer read
  does not throw.
- Native `PlaybackTimelineBridgeTest`: synthetic timeshift snapshot fields and
  seek/goLive mapping can be tested through package-private helpers.
- Dart `test/live_timeshift_test.dart`: settings choices/defaults, arming
  rules (live, not catch-up), bridge configure/seek/goLive payloads, synthetic
  timeline parsing and `hasDvr` behavior under 30 s.
- Update `test/player_polish_test.dart` or add a focused widget test: skip
  step setting changes the tap/hold offsets and tooltip; live timeshift
  timeline exposes rewind/forward and pause controls.
- Run analyzer, focused Flutter tests, l10n parity test, and native Gradle unit
  tests if the Android toolchain is available. Report what was not tested on a
  device/emulator.

## Out of scope for this pass

- HLS live channels, iOS/Windows, Multiview/tile timeshift.
- `TsSplice` timestamp/PID remapping for provider source switches.
- Catch-up library integration; the rolling copy is local and ephemeral.
- Changing the shared HTTP read timeout for VOD or live.
- Background recording, saving clips, or multiple simultaneous live copies.
