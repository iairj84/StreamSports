# Design notes

## Multiview frame saver, lighter copies and display refresh matching (2026-12-22)

Ported from VesperTV's Multiview overload handling. Settings > Playback adds
Multiview frame saver (Auto, Always, Off; default Auto, stored as
`multiview_frame_saver`). The audible/selected tile is never thinned. Silent
Grid tiles (`mixWithOthers` marks a grid controller) get a
`ThinningVideoRenderer` instead of the stock `MediaCodecVideoRenderer`, driven
by the `FrameThinning` switch on `VideoPlayer.setFrameThinning` through the
existing `iptv-app/playback-timeline` channel. It only skips non-reference
H.264/HEVC frames: keyframes, referenced frames, interlaced streams (H.264
`frame_mbs_only_flag` or HEVC progressive/interlaced SPS flags; an unreadable
or missing SPS also keeps every frame), 40 fps or lower and other codecs keep
every frame. Thinning keeps 1 frame in 2, or 1 frame in 3 when three or four
screens play (`strong`).

Multiview samples `health` every 10 s (`droppedFrames`, `skippedFrames`,
`queuedFrames`, `videoHeight`, `bufferedMs`, `thinned`, `sourceFps` from the
16-frame PTS `FrameRateProbe`). Turning thinning off resets the probe, so a
silent tile measured through thinned output re-measures its full source rate
once it becomes audible. A tile is starved when a
10 s sample has at least 100 dropped frames while holding at least 3 s of
buffer. With three or more tiles playing, two bad samples (or one when a tile
is the audible one) engage Auto once; Auto and Always ask for one lighter
copy at a time (one try per channel per session, debounced, paused while a
copy is opening), and Auto disengages below three tiles. A target is a silent
live tile above 720p, starved tiles first, then the tile whose thinning count
grew least. No untried target shows one hint, never repeated.

Lighter copies come from `PlaylistManager.lighterCopyCandidatesFor` (the
viewer's channel link, station members and the provider's same-playlist backup
pair) and `MultiviewLighterCopy`: a measured 240-720p stream from
`MultiviewCopyHeights` (memory map keyed by URL, capped at 512) first, else
an unmeasured copy only when its whole-word label is strictly lower HD/720p
or SD. Unlabelled copies are never guessed, occupied channels/URLs are
excluded, and no stream is probed, so no extra provider connection opens.
The sample's channel identity is checked before switching. A copy that fails
to open restores the original channel and says so instead of reporting
success. Off disables both the frame saver and lighter copies. Auto disengages
as soon as fewer than three tiles remain, not only at the next health sample.

On Android TV `NativeMultiviewTiles.matchRefresh`/`resetRefresh` carry
`sourceFps` to `MultiviewTiles`, which snaps to a display mode at the current
resolution through `DisplayModePolicy` (25/50 to 50 Hz, 29.97/59.94 to
59.94 Hz, 30/60 to 60 Hz; 24p untouched). The screen polls the audible tile
after it becomes ready and when audio/fullscreen changes, requests only when
the target family changes, and resets the TV's own mode on exit or dispose.

Tests: native `ThinningVideoRendererTest`, `FrameRateProbeTest`,
`DisplayModePolicyTest`, `MultiviewTilesTest`, `PlaybackTimelineBridgeTest`
and `TextureVideoPlayerTest`; Dart `test/multiview_overload_test.dart`,
`test/multiview_saver_wiring_test.dart` and the settings tests. Not checked on
a TV yet: real decoder thinning, automatic copy switches and refresh-mode
switching depend on the box's decoder and display modes, so a device check is
still needed.

## Kickoff reminders for followed teams (2026-12-30)

Design: `docs/superpowers/specs/2026-12-30-kickoff-reminders-design.md`; plan:
`docs/superpowers/plans/2026-12-30-kickoff-reminders.md`.

- In-app only, followed teams only. `KickoffReminders` polls the followed
  teams' known leagues through `SportsService.gamesForDay` every 30 s (paused
  while backgrounded, Sports hub hidden, or the setting off), keeps pre-game
  fixtures in `(now, now + 10 min]`, dedupes conference/poll views, ignores
  postponed/cancelled statuses and cancels the timer on teardown/retry. No
  notification permission, background job or new package. App resume calls
  `refreshNow()`.
- `KickoffBanner` sits in `MaterialApp.builder`'s root Stack beside
  `LiveResumeHint`, always returning a `Positioned`. One game at a time,
  earliest start first, whole-minute countdown refreshed every 5 s; each game
  auto-hides after 15 s and is dismissed for the session, then the next game
  shows. Settings > Sports > Reminders
  (`vesper_sports_kickoff_reminders`, per viewer, default on) turns it off;
  hiding the Sports hub suppresses it. `MultiviewScreen.active` suspends the
  banner while Multiview is open without consuming the reminder.
- Channel matching is lazy and runs before publishing (15 s timeout), cached
  per fixture/start key only on success using the same flow as the hub:
  `SportsChannelMatcher.shared` + `matchChannels` + `matchDay([game])` +
  `automaticSportsMatches` + `preferredPlaybackChannel`. Null, timeout or
  failed lookups leave the key uncached for the next poll and still show the
  reminder without Watch. Publication filters current dismissals after every
  await, and the banner pauses its timer while backgrounded instead of
  consuming a reminder unseen. The service is the single owner of the
  reminders setting: `main.dart` passes only `prefs.hideSports` as `hidden`, so
  toggling the setting back on cannot be masked by a stale MaterialApp build.
  On phones/tablets Watch opens `PlayerScreen.open` from the root navigator,
  or switches the current fullscreen player with `PlaybackService.play`;
  Watch is hidden when no channel is known or on TV. TV is passive: no
  buttons, no focus request and no auto-tune, because taking remote arrows is
  worse than an unusual OK (same precedent as the remote-focus note above).
  TV OK-to-watch/auto-tune stays a later decision.
- Limits: no reminder while the app is closed or backgrounded; a game that
  comes due while Multiview is open waits for Multiview to close (if still
  upcoming); score cache entries near kickoff can be up to ~50 s old, so
  provider schedule changes follow that timing; channel lookup failures leave
  the reminder without Watch and retry on the next poll.
- Tests: `test/kickoff_reminders_test.dart` (selection window, followed-only,
  next-day rollover, league fetch, channel cache, null retry, dismissal during
  an in-flight lookup, failure retry, hidden/off/no-follows),
  `test/kickoff_banner_test.dart` (countdown, touch Watch/close, TV passivity,
  auto-hide, hidden/Multiview suspend, background pause/resume, next game),
  `test/sports_settings_test.dart` (default and key). Not checked on a phone
  or TV device: banner placement, safe areas and remote focus behavior.

## Live TV pause, rewind and skip over one connection (Android MPEG-TS, 2026-12-22)

Limits and design: `docs/superpowers/specs/2026-12-22-live-timeshift-design.md`;
plan: `docs/superpowers/plans/2026-12-22-live-timeshift-plan.md`. Scope is the
main Android platform-view player on progressive live MPEG-TS only. HLS, DASH,
RTSP, local/finite streams, catch-up and VOD keep the existing path; Multiview
and texture tiles never attach the copy.

While a live channel plays and the setting is on, `TimeshiftDataSource` lets
the player's one HTTP connection continue as the writer after Dart arms the
copy. The writer appends to a rolling cache directory (`Timeshift`, 16 MB
files, up to the device's adaptive cap or the setting's window; memory-only
32 MB fallback when storage is short), and the player reads the copy. The cap
is `min(6 GB, 75% of free space, free space - reserve)` where the reserve is
10% of total storage clamped to 1–2 GB, so small or nearly full devices keep
more headroom and large ones stay at 6 GB. Old rings from a killed run
are deleted off the main thread. Pausing therefore stops the player, not the
download; resume reads from the paused byte. Skip and slider
seeks set a byte offset in the copy at a PCR keyframe and reload the player at
that offset; Go live jumps near the newest keyframe. No second provider
connection is opened.

Settings > Playback adds Live TV pause & rewind (Off/10/30/60 min, default 30)
and Skip buttons (5/10/15/30/60 s, default 10). The rewind setting arms on the
next channel; skip step updates open controls at once. The settings row and
dialog show free storage, the effective cap, the reserve, and a recommended
window (the longest of 0/10/30/60 min that fits the cap for typical HD at
about 13 Mbit/s; longer choices are shortened to the cap). The dialog fetches
a fresh budget and updates the row too, including a full device (0 MB free,
memory only). The existing
`iptv-app/playback-timeline` channel carries `setTimeshift`, `timeshiftState`,
`timeshiftJump`, `timeshiftBudget` (shared `Timeshift.storageBudget` policy
with `arm`, requires no active player), and makes
`snapshot`/`seek`/`goLive` timeshift-aware with a synthetic live timeline
(`timeshift: true`, duration = kept window) so controls appear after 1 s of
copy instead of the 30 s provider-DVR threshold.

Known limits: progressive MPEG-TS with an unset length only; a provider that
bursts more than the existing 8 s HTTP read timeout still fails like any live
stream (the copy's writer reconnects and deduplicates resent TS packets with
`TsResend`). Not ported: VesperTV's `TsSplice` for Tuliprox/PID changes; an
encoder restart with changed PIDs/codec reloads through existing live recovery
rather than splicing inside the copy. `VideoPlayer.seekTo` is ignored while
the copy holds the stream so `video_player_hdr`'s resume-to-zero workaround
cannot throw away a paused position. A failed arm or missing native support
degrades to normal live playback.

Tests: native `TimeshiftTest`, `PlaybackTimelineBridgeTest`,
`VideoPlayerTest` and `VideoAssetTest` (Gradle
`:video_player_android:testDebugUnitTest`); Dart `test/live_timeshift_test.dart`
and the settings tests. The rolling copy was checked on an onn 4K Pro over ADB
with a local MPEG-TS stream (single provider connection, pause freeze, forward
and back skips, Go live, and ring cleanup). The adaptive storage advice is
covered by native and Dart tests; the onn run used plenty of free storage and
stayed at the 6 GB ceiling.

The main live player can freeze its picture while audio carries on after the
writer reopens a dropped provider connection: the provider's resend is
spliced into the copy, and the box's hardware decoder stopped drawing frames
at the splice while ExoPlayer's position kept advancing with the audio (onn 4K
Pro over ADB, 2026-12-30: `VesperTimeshift` reopened at 09:41:57, frame output
stopped at 09:42:18, and the media session stayed PLAYING until the viewer
pressed Live). The frozen-video watchdog that Multiview tiles already use is
now started for the main player when `enableLiveRecovery` is on: no new
rendered decoder frame across two 2 s samples while the position moved at
least 3 s stops and re-prepares the player in place, which resumes at the
copy's read head near live. It only arms after rendered frames have advanced,
and waits for new frames after a recovery before it can fire again, so a
still or non-rendering video track (a radio slate) does not restart in a loop.
VOD and players without live recovery keep the existing behavior.

## Guide clean-up and refresh safety (2026-12-22)

Our guide database already uses WAL and batched inserts, and the full-schedule
cache already drops its oldest channel instead of clearing the map when it is
full (LRU eviction in `GuideProgrammeCache`), and our fork has no channel-name
event pass. Three changes from upstream's guide clean-up still applied.

`EpgDatabase.deleteEndedBefore` ran one `DELETE` after every successful guide
refresh. On a large guide, the retained rows (`epgPastRetention`) across every
channel are many thousands of rows, and one commit writes the whole change to
the write-ahead log at once. Upstream measured this as an Android "isn't
responding" freeze of 4-7.6 s on a SHIELD. The trim now asks the stop index
which channels have expired rows (`GROUP BY +channel_id` keeps the planner on
`idx_programme_stop` instead of walking the primary-key order) and deletes
them group by group, about 500 rows per commit, with a short rest between slow
steps. `deleteStaleFromSource` uses the same steps for rows a guide source
stopped sending, since a provider that drops many channels can make that
single delete just as large. The trim's delete SQL bounds `start` so each
group's delete reads only the past end of the `(channel_id, start)` key range;
stale-source batches use `+source_url` so the planner searches by that key
instead of rescanning the source index for every batch. If the work stops
halfway, the remaining rows are still expired and go with the next refresh.

Upstream also stopped rebuilding guide rows on screen and stopped a group
freeze from reading channel-name events on the UI thread; those parts did not
apply here. What remained was programme blocks built in the half-hour
overscan on each side of the visible timeline. `_ProgramBlockState` now draws
only when the block overlaps the screen width (measured with `MediaQuery` and
the horizontal scroll offset); an off-screen block keeps its `Focus` node so
the remote can still reach it, with no `HoldToActivate`, `InkWell` or text.

Finally, the 20-minute content probe could still start a channel-list download
while a stream played. `PlaylistManager.playbackBusy` is wired in the
`PlaybackService` constructor (`isPlayingSomething`), and both
the content probe and `refreshLiveChannelsIfDue` check it at entry and between
playlists. A held probe records no check, so the next tick tries again.

Tests: `test/epg_guide_trim_test.dart` (trim matches the old sweep, repeat is
clean, query plans use the stop index and channel key, stale-source delete
keeps other rows), `test/playlist_change_probe_test.dart` (probe waits while
playback is busy, including mid-pass, and `PlaybackService` wires the guard)
and `test/playlist_live_refresh_tick_test.dart` (live-list tick waits while
playing). `test/guide_offscreen_block_test.dart` covers the off-screen block
cull on the TV guide: blocks beyond the screen edge draw no label, scrolling
in either direction swaps the drawn set, and remote focus reaches a block
that was a placeholder until the guide scrolled to it.

## Native SurfaceView tiles for TV Multiview

The 0.2.205 track and buffer changes did not stop two 720p tiles stuttering
together. Upstream VesperTV had the same symptom and measured why: through
Flutter textures every decoded frame of every tile goes through Flutter's
raster thread. Upstream logged one tile at 60 fps, two at 44/25 fps and three
at ~7 fps each on a box that still decoded one 4K60 stream full screen. Both
tiles stalling together is that shared raster path, not two bad streams.

On Android TV the app now starts with a transparent Flutter window
(`MainActivity.getBackgroundMode`, using Android's TV UI mode / Leanback
test, the same check as `DeviceTypeService`). A Multiview player is still
created as a texture-view player, but `NativeMultiviewTiles.enabled` (set in
main.dart on TV) makes `MultiviewSession` ask the
`com.nox.nox_iptv/multiview_tiles` channel for a tile just before
`initialize`. `VideoPlayerPlugin.createForTextureView` then claims a plain
`SurfaceView` at index 0 of `android.R.id.content` (behind Flutter) and
passes its holder through `VideoPlayerOptions.nativeSurfaceHolder`.
`VideoPlayer` binds the holder before `prepare()`, and `TextureVideoPlayer`
skips the texture surface. `NativeTileHole` clears its own rect with
`BlendMode.clear` and, after every frame, sends the transformed physical rect
of each visible hole; `MultiviewTiles` moves the matching SurfaceView there
and moves unlisted ones off screen. The reported rect is clipped to its
enclosing clip, so Fill screens (`BoxFit.cover`) keeps a tile inside its cell.
Hidden fullscreen siblings get
`TickerMode(enabled: false)` so their holes stop reporting and their surfaces
move off screen instead of overlapping the fullscreen tile. A failed
`setTiles` send keeps its geometry and schedules a retry frame (up to three
in a row), so an idle screen retries instead of leaving a surface off screen.

Phones and tablets keep the opaque window and texture path (`enabled` is
false). `nextIsTile` returns true only when native has an Activity and content
view to make the tile; a missing plugin, a refused request or an older plugin
answer keeps the player on the texture path. Not
ported: the main player's native surface. Known trade-offs, same as upstream: a transparent
Flutter view costs extra GPU on weak boxes, opaque overlays cover a hole, and
translucent overlays cannot dim the SurfaceView. Needs a TV check; the
emulator does not exercise the TV hardware path.
Tests: `MultiviewTilesTest`, `TextureVideoPlayerTest`
(`nativeTileBindsItsHolderBeforePrepareAndSkipsTheTexture`), and
`test/native_tile_hole_test.dart`.

## Two-screen Multiview keeps 1080p at the feed's frame rate

`MultiviewBudget` owns the grid limits: track selection for 2 or 4 tiles and
the per-tile buffer byte cap. `PlaybackTimelineBridge` stays package-private
and calls it for the layout's `multiviewBudget` method.

Two screens get 1920x1080 with no frame-rate cap (`Integer.MAX_VALUE`); four
tiles keep 960x540 at 30 fps. The old 1280x720/30 limit made a 50 fps adaptive
feed switch to its 25/30 fps rendition (judder on a 50 or 60 Hz screen).
Constraints only pick an existing adaptive variant: they never transcode or
open a connection, and a fixed-quality Xtream TS stream has one video track
and ignores them. `TextureVideoPlayer.create` starts a `mixWithOthers` grid
tile at the four-tile limit because the visible screen count reaches the
player only after `initialize()`/`prepare()`; the layout call raises two
screens to 1080p right after. Starting at 1080p had made four-tile sessions
negotiate 1080p before dropping to 540p. `mixWithOthers` marks a grid tile
because `VideoPlayerOptions` has no grid field; add one before using
mixed-audio texture players outside the grid.

A grid tile's buffer cap was hardcoded to 16 MB on every device. At
25-40 Mbit/s that is only about 3-5 s, close to the 4 s resume threshold.
`MultiviewBudget.gridPlayerBytes` gives 32 MB on devices that are not
small-RAM and 16 MB on small-RAM devices (Android low-RAM flag or under
2.5 GB total RAM). Time targets stay 15-30 s, with
`setPrioritizeTimeOverSizeThresholds(false)` so the byte cap still wins.

Not changed, and why:
- **Platform views for grid tiles.** `video_player_android`'s own README warns
  that `VideoViewType.platformView` is not recommended on Android
  (flutter/flutter#164899), and the single main player's platform view needs
  careful reparenting to avoid freezes. Switching the grid needs a real-TV
  check (no adb was run here). If two texture tiles still stutter after these
  limits, this is the next experiment, not a blind edit.
- **The forced SurfaceTexture backend.** `createForTextureView` forces GL
  textures for every texture player because ImageReader drops the crop
  rectangle on a Fire Stick MTK decoder (720p in a 1920x1080 buffer). Making
  it conditional needs to know which decoders crop, and that is not visible
  before the surface is created.
- **Muted tiles decoding audio.** Volume 0 keeps sound switching instant and
  never reconnects the tile.

The remaining likely cause of two-feed stutter (good audio, choppy video) is
the texture composition path or a second stream falling back to a software
video decoder; both need the TV's `IPTVPlayback` / MediaCodec log to confirm.
Tests: `MultiviewBudgetTest` (`gridBudgetKeepsFallbackAndRestoresTwoScreenQuality`,
`gridBufferIsSmallerOnSmallDevices`,
`gridBufferGivesLargerDevicesThirtyTwoMegabytes`) and
`mixWithOthersStartsAtFourTileLimitWithGridBuffer`.

## Guide refresh rechecks only affected Sports cards

A guide refresh used to clear the completed state of every Sports card and
batch the whole board again. `EpgService` now records the normalized channels
whose guide evidence changed for each guide version. A guide refresh compares
inserted rows with the stored rows and includes channels whose later
programmes or removed listings changed, not only now/next; the periodic
now/next reload records channels whose current or next title or timing
changed; the batched full-row load records channels whose current or next
evidence changed. A refresh that changes only later rows clears the full-row
cache and bumps its epoch, so mounted timeline rows reload them. Initial load,
clear cache and any untracked
`notifyListeners()` record a null set, which still invalidates every card;
an unknown or trimmed starting version also returns null. The screen keeps the
guide version last passed to the match session and asks for the channels that
changed since then; multiple guide versions since the last sync accumulate
into one changed set.

`SportsMatchSession.updateInputs` marks a completed card stale only when a
changed channel can affect it: guide-derived cards and empty checks are always
due; a pick-only card is untouched; any other card is due when one of its
non-pick rows or bound guide programmes uses a changed channel. Unaffected
cards keep their published rows and completed state, with their evidence
version advanced, so the next pass batches only the stale cards. Hidden
retained cards are validated the same way, so an unaffected hidden answer
survives a targeted delta. A full invalidation (null delta) marks every
completed card stale, and a later targeted delta cannot promote a card that
was not rechecked against the intermediate version. A targeted recheck runs
silently while all cards keep a completed answer; no board-wide updating
state appears, and the status line counts completed answers (including stale
ones) so a rebuild during the pass still reads checked. Trade-off: every card on an unchanged channel stays checked
even if a different changed channel would now give a better guide match; its
normal horizon or a later refresh rechecks it. Tests: `a guide delta rechecks
only cards its changed channels affect`, `a guide change without channel
detail still invalidates every card`, `a targeted guide delta keeps unaffected
hidden retained cards`, `a targeted guide delta drops an affected hidden
retained card`, `guide deltas name changed channels and fall back for
unknown changes`, `a later programme change notifies and names its channel`,
`multiple guide deltas accumulate between syncs`, `refresh row tracking
reports inserted, changed and deleted channels`, and `a guide delta rechecks
only cards on changed guide channels`.

## Guide-only events on the TV

Events filters discovered guide-only cards to the leagues in `_eventLeagues`,
so events from guide leagues that a viewer hid or did not select (or outside a
favourites filter) stay saved in guide coverage but off the board. That is the
league filter working as intended, and explains why 45 saved guide events
could leave the 21-event TV board unchanged when those competitions were not
shown. Checked on the `vinoteca-test` emulator with a two-channel playlist,
`sports_leagues = ['nhl', 'guide.badminton']` and every other automatic guide
league hidden. The seeded guide had `Live Badminton World Tour` on Badminton
Court. Opening Sports logged `scores=done events=8`, then `saved events=9
guide=1 checked=9`, and the Events screenshot showed the Badminton guide card
with `Watch · Badminton Court` and `Channels: checked`. No code change was
needed for the filter; `a name-answered board still adds a guide-only event in
the background` covers the same path in tests.

Checked again on the living-room TV (`onn_4K_Pro_Streaming_Device`, Android
14, app 0.2.203). Its league picker read `261 leagues · 7 shown`: American
football `2 of 12 shown` (NFL and College Football), Basketball `3 of 19
shown`, Baseball listed MLB as shown, and Golf `1 of 6 shown` (PGA Tour).
Hockey showed `0 of 11 shown`, Football/Soccer `0 of 98`, Tennis `0 of 2` and
MMA & Muay Thai `0 of 5`. Every guide league inspected in the picker read
`Hidden · TV guide`, including the EuroLeague, EuroCup, FIBA 3x3, CFL, NPB,
KBO, CPBL, Asian baseball, WWE, AEW and TNA rows. A `coverage` search returned
39 guide rows; every one scrolled past was hidden. The Events board showed
score cards from the shown leagues (College Football, NBA) with `Events:
loaded` and `Channels: checked`. The TV is not debuggable and adb cannot run
as root, so its stored league ids and release-build `events=21 guide=45` log
could not be read directly; the picker UI is the evidence.

## Sports Hub answers channel-name matchups before the guide

Most event channels name the matchup in their channel name. The Sports Hub
now runs a channel-name-only pass as soon as the channel list is ready,
before it reads the guide snapshot, waits for guide discovery or sends title
queries. A confident `MatchReason.name`, `MatchReason.teamFeed` or saved pick
is a complete answer, so the card shows its channel at once. Broadcaster,
listing, category and other hints stay provisional and keep the old guide
check.

When every fixture on the board has an answer, the pass finishes without
starting guide setup or waiting for discovery. Otherwise the guide pass runs
only for the cards that still need it; name-answered cards are not batched
again, while the guide still adds guide-only events for today in the
background and improves the remaining cards. Guide refreshes recheck only
cards whose guide channels changed (see the guide-delta note above), while an
unknown change still invalidates every card, so a later pass can validate or
replace name answers.

Measured cold on the onn 4K Pro on 18 December 2026, using a temporary
diagnostic profile build that cleared both the board file and the shared
board map before startup. From the tap at 11:03:05.693, the name pass started
at 11:03:10.319 and published 21/21 answers by 11:03:10.615
(`early_published ... ms=279`, `name_pass_done ... ms=295`). The first
completed board saved at 11:03:10.688, 5.0 seconds after the tap, writing
68,583 bytes with `guide=0 discovery=false`. Cards already showed channels
while the footer still read updating / `Channels: waiting`, before guide setup
finished (`guide_catalogue ms=463`, `guide_prepared ms=996`). One background
discovery scan (`worker=guideEvents ms=9276`) finished at 11:03:21.700 and
saved at 11:03:21.760 with `events=21 guide=45 checked=21 version=(1,1)
discovery=true`, writing 115,040 bytes; no second scan ran in the next
minute. The 0.2.202 cold baseline was about 30 seconds tap-to-saved.

Shared live feeds stay safe across the split passes: the presentation
session applies the same conflict rule as the matcher after every publish,
so a guide match that arrives later for another live fixture downgrades an
already completed name match on that feed instead of leaving both cards
confident. Trade-off: a name answer is accepted without guide validation
until the next guide or fixture refresh, matching the existing high-
confidence ranking where a channel name outranks a guide programme. Tests:
`a channel-name matchup answers before the guide request is made`,
`a name-answered board still adds a guide-only event in the background`,
`a later guide match downgrades a completed name match on its feed`, plus
the existing guide-wait and discovery tests.

## Per-day Sports Hub mappings follow the household

The Sports Hub can match a board on the phone and show the same channels on the
TV. A completed pass writes a compact per-day mapping to the synced preference
`vesper_sports_board_map`. The value is JSON keyed by local day and event key;
each event stores its fixture identity, expiry and up to eight channel rows
with the channel id, raw id, EPG id and exact name. Scores, descriptions,
stream URLs and provider details stay out of the sync value.

Household sync treats the value as `jsonEntries`, the same per-entry merge as
sports picks, so two devices can contribute different days or events for the
same day without replacing each other. It rides the existing live sports sync
section: the receiving TV writes the preference and notifies open Sports views
through `SportsService.preferencesRevision`.

When the TV opens or reloads a day, shared rows are applied only when the event
identity matches the TV's own fixture and the row has not expired. They are
published as stale completed answers, so the card shows channels at once while
the normal background pass validates them. Local picks and rejections still
filter the rows. Channel lookup tries the exact channel id first, then a unique
raw channel id, EPG id or exact channel name, because the same provider added
separately on two devices has different playlist prefixes. Ambiguous or missing
channels are skipped for the background pass to fix. Writes keep current other
days and events, prune old days, and never write an empty map.

The per-viewer key keeps mappings for the active viewer, like sports picks. The
mapping is advice, not a saved pick: a different fixture identity or a changed
guide slot skips it and lets local matching decide.

## The Sports Hub board opens from disk, then rechecks in the background

A cold Sports Hub open used to wait for scores, the guide scan and channel matching
before showing a full board: about 30 seconds tap-to-saved in the 0.2.202
measurements. A completed board and its guide coverage are now written to
`sports-board-v1.json` under app support and restored before the guide preload
and scores finish.

Only completed, non-empty snapshots are written. The file stores channel IDs, not
stream URLs or provider details; restore resolves each ID against the live
playlist and clears the file when a channel is missing. Writes and clears are
atomic (temp file plus rename), capped at 8 MB, and `clearDisk` waits for an
in-flight write before deleting so an old snapshot cannot reappear.

The disk key is the local day, preferred playlist, viewer ID, online-extras
setting, the persisted guide timestamp and a catalogue fingerprint: the enabled
playlist configuration plus channel count. A full channel-list hash was rejected
because a background playlist probe replaces one channel shortly after startup on
every cold launch, so that hash would make every next restore miss. Restored
matches are marked stale and rechecked in the background; ended guide games,
expired discovery and stale matches are pruned on restore. The file is cleared
on a guide timestamp change, a playlist change, a day change, a corrupt file or a
missing channel.

Guide discovery completion is saved only with a complete scan and a
`guideDiscoveryUntil` boundary. On startup `EpgService.init` publishes its first
guide revision after preload; a scan that began before that revision is accepted
only when the stored guide timestamp has not changed, so a real guide refresh
still clears the file. A shared warm guide scan that finishes before a listener
attaches now publishes its cached completion to the late listener, so the saved
snapshot keeps `guideDiscovery=true` instead of forcing a rescan on the next
cold open.

Measured on the onn 4K Pro with the profile build on 18 December 2026 (adb
timed from screen open): `disk_hit events=21 guide=17 discovery=true` and
`disk_restored ... read_ms=238 open_ms=239`, against about 30 seconds tap-to-
saved before this change. The restored board showed cards and Fox Sports
channels immediately. The silent background pass skipped the 8-second guide
scan and finished its 21 checks in 20.8 seconds (`batch=done events=20
checked=21/21 ms=20769`); the status then read Ready to browse, Events: loaded,
Channels: checked. In that run the discovery window ended at the 08:46:00
programme boundary during the pass, so the next save dropped the expired
discovery marker and the following open pays for a fresh scan, as intended.
Other observed cold restores read 213-301 ms; with `discovery=false` the pass
still ran the guide scan (8.0-8.9 seconds) before finishing the recheck. The
final cleanup build measured a valid restore at 09:11:47 (`read_ms=270
open_ms=271`, `discovery=true`), skipped the guide scan, and finished the
background recheck in 20.0 seconds; the 09:12 programme boundary then expired
the discovery marker on the next save.

## A guide that failed is retried on its own, not with its neighbours

An hourly refresh used to be all-or-nothing per source: a guide that returned
503 waited for the next interval, which can be twelve hours, while every other
guide on the device was current. The service now remembers which URLs failed,
and 45 minutes later re-fetches only those — a working guide is never
downloaded twice to rescue a broken one, and the retry only covers guides still
configured on this device (the entry is dropped when a playlist leaves, or the
timer would wake forever for a guide that is gone). Supplementary and portal
guides keep their own schedules; the retry does not reach into them.

The guide also had no way to say "I am updating": a refresh keeps the old rows
on screen and swaps them in when it finishes, so a slow download and a stopped
guide looked identical. A small pill in the ruler corner now names the refresh
and shows the "Filling guide gaps · 2/3" phase when that is the current one;
it draws nothing when idle, so the phone layout does not gain an empty box.
Rows with no data at all say "Loading guide…" while that first download runs —
"Loading EPG…" named the format, not what the viewer is waiting for.

## What this fork does that upstream does not

Written after reading upstream VesperTV's 1.0.74 -> 1.0.75 release notes
(25 Nov-3 Dec 2026) against this tree. Not a scoreboard: this fork left that
history hundreds of builds ago, so the point is to know which ground it is
standing on before borrowing anything back.

Features that are this fork's own, not inherited:

- **Team-channel mapping.** Proposals per league, the "Two feeds - Choose"
  state, the in-play feed swap, and stopping a mapping from the picker with
  Undo. Upstream matches scores to channels; its notes never describe a team
  telling the app which channel is its own, nor swapping one fixture's two
  feeds.
- **Stations.** Copies of one channel across playlists merge into a single
  starrable row that carries its feed count and fails over between copies;
  deliberate "ESPN -> ESPN *" links sit on top of that. Upstream describes a
  connection check and per-screen sources, not merged rows.
- **Per-playlist Sports scope** (match and browse / sports only / off) and
  merged category folders that fold provider names into the folder that owns
  them.
- **Household sync with no account**, LAN device transfer, and the phone setup
  page, with no hosted pairing endpoint as a default.
- **No AI connector, no community-chat dependency, no default third-party
  service.** The app has no channels and no account of its own, and says so.

Discipline rather than features, which is cheaper to copy than a feature:

- A 0.2.x cut reads the version back out of the built APK before it tags,
  audits the APK, publishes the GPL source package, and checks the pushed
  commit's four CI shards. `tools/preflight.py` is the gate; `docs/NOTES.md`
  is where the dead ends live (fuzzy proposals, the "Niners Rewind" near-miss,
  a second undo mechanism) so the next session does not re-derive them.
- 282 test files against 304 library files, with the timing-sensitive ones
  explicitly not asserting host timings.

Not claimed: playback robustness, codec coverage, guide throughput or
multiview smoothness. Their builds are ahead on those questions until both are
measured on the same box, which is what the device pass in `docs/ROADMAP.md`
is for.

## A wrong mapping is fixed where it is noticed, not in the mapping screen

The hold-OK menu on a row that came from a team mapping now offers "Stop using
this team channel": it clears that team's saved channel, rejects the channel
for this fixture, and hides the row exactly as "Not this event" does, leaving
Undo in the picker's own undo strip. Rejecting alone was not enough — the
mapping is a standing answer for every game with that team, so a menu that only
said "Not this event" would fix tonight and break next week. Clearing alone was
not enough either: ordinary scoring would propose the same feed immediately,
which reads as the action having failed. Both, then.

The Undo is not politeness. A mapping is one mis-tap away from costing the
viewer their channel for every future game with that team, so the action reuses
the undo strip the rejections already use rather than inventing a second
mechanism: the callback that clears the mapping returns the key it cleared, and
undo writes that key back with the same channel id and restores the rejection.
The team object is never needed, which matters because once the mapping is gone
there is nothing to look the team up by. Undo therefore restores what the next
game reads, not just what this dialog shows — the test asserts the mapping
survives a reload.

The undo slot is one slot. Recording a rejection replaces a cleared-mapping
undo and vice versa, so the button always reverses the last thing the viewer
did in this menu; two independent slots would let it reach past the newest
change and quietly restore something the viewer had already moved on from.

It is offered only where the row really is a team feed and the host can both
clear and restore one (`onForgetTeamFeed` with `onRestoreTeamFeed`), so a
picker built without a pick map cannot show a button that does nothing. The
other half of the roadmap item, "use the other feed", needed no new work: the
other mapped side has been a row in that menu since 0.2.156, and choosing it is
session-only like the swap.

## Team mapping is a pick map with a proposal engine in front of it

**Why there is no new store.** A mapping *is* a team pick: `teamKey(game, team)`
and the mapping screen both write `leagueId:teamId` into
`SportsChannelPicks.teams`, and `channelIdFor` already prefers a team entry over
whatever matching found. Reusing it means the per-game **Always for the 49ers**
action and the exercise write the same thing, sync's `teams` merge needed no
change, and `clearFor` keeps working on mapped games. A separate store would need
its own merge, its own clear path and its own precedence in the matcher, and the
two could disagree about the same team — the bug this feature exists to remove.

The cost is that one map now holds three key shapes: `leagueId:teamId`,
`leagueId:*` for event sports, and `redzone`. That is why clearing lists every
entry in `teams` rather than just team-shaped ones: a stale mapping the viewer
cannot see is one that keeps winning silently. `allFeeds()` and the public
`redZoneKey` exist so the screen does not re-implement those shapes, and game
picks (`events`) and this TV's rejections stay out of the list because they are
not mappings and have their own ways back.

**Why a whole league applies in one write.** Thirty-two rows one at a time is
thirty-two saves and thirty-two `decisionsRevision` bumps, and each save runs
`_reloadBeforeEdit` first. One `setTeamFeeds` call keeps the batch atomic for
sync and makes the screen's Apply the only place a mapping is written, so
skipping a row is honest: nothing was stored for it.

**Why proposals are strict, with a closed decoration set.** A wrong mapping is
worse than no mapping, because a mapping always wins: it would take over every
game with that team until the viewer found the screen and cleared it. So the
rule is token-set equality against the team phrases `SportsChannelMatcher`
already uses, never substring or fuzzy, and the words allowed to trail the team
name are only ones that mean *another copy of this channel*: `VIP`, `BACKUP`,
`BKP`, `ALT`, `ALTERNATE` and a pure number (`… 2`, `… 24/7`). `Live`, `Plus` and
`Feed` were in the first draft and came out: they mark a different feed, often
one showing something other than the game, and `San Francisco 49ers Live` read as
the team's channel in a real provider list. `49ers Talk`, `Niners Rewind` and
`49ers vs Seahawks` keep a word that is not decoration, so they never match.

At most two trailing decorations are dropped, and the name as written is tried
first, so a channel genuinely called "… VIP" still matches itself. A one-token
phrase ("49ers", "Panthers", "Rangers") needs the category, the playlist or the
team named beside it, because two leagues have a Panthers — fail closed rather
than guess. The set is deliberately not `_qualityTokens`: channel linking shares
that one, and widening it there would merge channels across the app.

**Why a mapping is shown before the guide answers.** A saved pick names its
channel, so nothing about the card depends on the guide: the hub now builds that
match straight from the pick and keeps the card in the filtered board instead of
leaving it on "Waiting for guide" until the channel pass reached it. That wait
was the whole cost the mapping was supposed to remove — a cold reload sat on it
even though the answer was in preferences. The pass still runs and still wins for
unmapped games; a pick whose channel has left the playlists falls back to the
old waiting behaviour rather than showing a channel that cannot play.

The saved list also keeps the roster's team names and logos beside the picks.
`SportsFollows` only remembers identities for teams the viewer follows, so a
league applied from the mapping screen used to list raw ids ("17") in the saved
section; the screen now records the roster when it opens a league, and fills in
names once for mappings applied before that.

**Why the screen reports no result.** Apply pops, clearing does not, so a bool
result could not carry a clear back to the hub. Sports reloads the picks and
rematches whenever the mapping screen closes; the batch plan skips games it has
already answered, so a visit that changed nothing costs one cheap pass instead of
a stale card that opens the old channel.

**Cost measured, not assumed.** The first engine tokenised every channel name for
every team — 20-30 teams against up to 20k channels, on each league open. Each
channel's forms (as written, minus one decoration, minus two) are now computed
once when the candidate list is built, so the work is one pass over the
playlists per league rather than one per team.

## The cut no longer reruns the tests

A cut's gate used to rerun nine suites and 94 cases locally before the build
started. On the release machine that step was the whole gate: 177-182s wall,
with the test step at 177-182s, the analyzer at 100-114s (the tests held all
eight cores), the source audit at 9-10s and the tools' own tests at 15-16s. It
also re-tested code the cut was not shipping. A cut's own commit changes
`pubspec.yaml` and `CHANGELOG.md`; the app it packs is the previous `beta`
commit, and CI runs the full suite in four shards on that push (ci.yaml triggers
on `beta`). So the local rerun covered nothing the release carried.

The cut now runs `python3 tools/preflight.py` with no test files: analyzer,
source audit, tools tests. Five runs after the change measured 18s, 18s, 17s,
19s and 93s wall (source audit 7-9s and tools tests 10-11s throughout), against
177-182s before. The analyzer is all of it now, and it moves with its cache:
17-18s warm, 93s on a run that re-analyzed after a source change, and about
181s cold in the 0.2.83 run - level with the old gate at worst, and the warm case
is the saving.

`python3 tools/preflight.py` with no test paths used to run `flutter test` over
the whole suite, contradicting its own docstring ("analyze and the audits
only") and AGENTS.md's rule against the full suite in one checkout. An empty
list now means no test step, so the documented release command cannot quietly
start a 22-minute run, and `test_preflight.py` pins it. The first attempt at this
measurement was that accidental run: it starved the analyzer to 247s and had to
be killed.

What the trade costs: CI reports after the cut has published, not before it.
The green that protects a release is the feature commit's run on `beta`; a red
run on the release commit itself arrives post-hoc and means fixing forward.

## A version bump invalidates the whole AOT compile, and reordering cannot help

Two builds on one warm tree, with a 54.7 MB release APK already in `build/`:

- Nothing changed: `flutter build apk --release --target-platform
  android-arm,android-arm64` took 127s. `kernel_snapshot_program` was skipped
  and no `gen_snapshot` ran.
- Only `version: 0.2.84+2577` became `0.2.85+2578`: 186s. Flutter opened a new
  `.dart_tool/flutter_build/bf41f56a12d4e703947559929c8126b0`, ran
  `kernel_snapshot_program` for 39.1s and executed both AOT snapshots.

The version is part of the build system's environment (FLUTTER_BUILD_NAME and
FLUTTER_BUILD_NUMBER), so a bumped version is a different build directory, and
Flutter's release compile is all-or-nothing: it skips the target or recompiles
the kernel. `--build-name`/`--build-number` feed those same two defines, so they
change nothing about this. The 127s case also needs unchanged Dart source, which
a release carrying code never has: the same bump before a cut with real changes
costs nothing extra, because the kernel and AOT snapshots were going to run
anyway. So the version bump adds about 59s only to a release with no Dart change,
and "build first, stamp the version afterwards" would trade that for an APK
stamped with the previous version.

## The 15 W laptop is faster at everything except the bumped release compile

Measured 24-25 November 2026, when development moved from the 8-core Windows
desktop those numbers above come from to an i7-1255U laptop: 2 P-cores plus 8
E-cores (12 threads), 1.7 GHz base, 32 GB DDR4-3200, NVMe, Windows 11, real-time
Defender on and no full scan during the runs. Same Flutter 3.47.7, same commands
(`flutter build apk --release --target-platform android-arm,android-arm64`),
nothing else running during a timed build.

- Warm gate (`tools/preflight.py`, no test files): 17s and 14s, against 17-19s.
  Inside it the analyzer took 13-17s against 17-18s, the source audit 3s
  against 7-9s and the tools' tests 6-7s against 10-11s.
- `flutter analyze` alone, warm cache: 36s. The old machine's 88s was measured
  with the test step holding its cores, so only the gate numbers compare
  cleanly.
- Release build with nothing changed: 43s, against 127s.
- Release build with only the version bumped: 198s and 199s on repeat, against
  186s. The first attempts that day measured 218s and 221s, and two verbose
  runs 225s and 238s.
- Git's own work is noise either way: `git add` 127ms, `write-tree` 133ms,
  `commit-tree` 215ms, `git status` 135ms on this checkout.

Everything that parallelizes is 2-3x faster here: the source audit, the tools'
tests, the warm Gradle rebuild. The loss is in the one step that does not
parallelize, the Dart frontend compile, and the extra time in the first readings
was in that step rather than spread across the machine.

Run on its own, the exact `frontend_server_aot.dart.snapshot` command from the
build log took 43.8s on all cores, 45.2s pinned to the 8 E-cores, 26.7s pinned
to the 2 P-cores and 45.2s beside eight busy CPU-bound processes. The old
machine ran the same step in 39.1s inside its build, so single-core speed is
within about 15% and is not where 30s went. Writing the dill into the worktree
instead of the temp directory changed nothing (42.6s against 44.1s), and so did
the eight burners: this compile does not lose much to CPU contention.

Inside `flutter build` the step measured 87.5s, 84.1s and 46.0s across the
three verbose builds, with the whole build at 238s, 225s and 198s in the same
order. Those two slow readings are not explained, and the cause is unknown.
Every mechanism that was cheap to test was tried against them:

- Cold page cache: 12 GB of touched memory evicted the file cache, and the
  next compile of the same command took 43.6s, then 43.5s. Reading the SDK
  cold is not it.
- Thermal state: two minutes of load on all twelve threads put the next
  compile at 63.7s, but five minutes of the same load put it at 42.7s, and 51.7s
  a minute and a half later. Heat does not track the slowdown, so it is not the
  explanation either.
- Priority, power throttling and affinity: normal priority class, no
  power-throttling state and the full 12-core mask, read from the running
  process with GetProcessInformation during the 46.0s build.
- Power and background work: on AC throughout, Balanced plan, one power-source
  event at 12:53 and none since; the machine had booted the previous afternoon,
  so no post-boot maintenance window; no Defender scan, Windows Update or
  indexing events between 19:45 and 20:20, when the slow builds ran, and no
  System events at all in that window.
- CPU competition: eight CPU-bound processes alongside the standalone compile
  changed nothing (45.2s). A four-worker limit on Gradle also changed nothing,
  though that run's GRADLE_OPTS probably never reached the already-running
  daemon, so that one is untested rather than ruled out.

The step is noisier than one reading suggests. Leaving aside the two
core-pinning runs (26.7s on the P-cores, 45.2s on the E-cores), eleven runs of
the same command span 42.6s to 63.7s, and only the 63.7s one followed any load;
the other ten sit between 42.6s and 51.7s. A 20% spread is ordinary here, and
the in-build 84-87.5s sits outside it with nothing tried reproducing it.

So the honest statement is that the cause of those two readings is unknown,
and the machine settles at 198-199s per bumped build, which is the number to
plan with. If it comes back, capture the frontend process's CPU time against
its wall time and a WPR or xperf trace of the step before concluding anything,
rather than re-measuring once and naming the first difference found.

That makes the bumped build about 7% slower here, not 18%: 199s against 186s,
while the warm rebuild it replaced 127s of is 3x faster at 43s. A cut's own
timing is therefore roughly unchanged, and the everyday loop is much quicker.
For the next comparison, run the bumped build twice and trust the second run,
record the verbose log's `kernel_snapshot_program: Complete` offset (that is
the step to watch) alongside the plain wall time, and keep the analyzer's own
timing out of a busy gate run, where it reads 126s instead of 36s standalone.

## The release gate runs its four checks at once

Non-build time in a cut was mostly waiting. Measured in the 0.2.83 release run
(8 cores, Windows): `flutter analyze` 181s, three focused test files 280s with
`--concurrency=1`, `tools/audit_repository.py` 11s and the tools' unit tests
13s — 485s of work that never had to happen in sequence. The four read
independent inputs (sources, fixtures, the worktree, the APK) and none writes
what another reads, so `tools/preflight.py` starts them together, reports each
one as it finishes and fails with that check's own output.

The same gate through the runner measured 317s wall: analyze 88s, tests 317s,
source audit 9s, tools tests 13s. The saving is the checks that used to add up
behind the slowest one, which is why the wall time is now the test step rather
than its sum. Analyze varies with cache warmth (88s here against 181s in the
cold release run), so read the runner's per-check numbers rather than trusting
a fixed budget.

Parallel `flutter test` is not what buys most of the time. Those three files
take 266s at the default concurrency and 280s serial. Beside the analyzer the
test step measured 317s, so the contention costs about 50s and the overlap
still returns 2.8 minutes.

The 253s file was not one long test. Its 84 cases measured 285s with the JSON
reporter: the first case paid a 45s cold start (compile, sqflite, first widget
tree), the largest single case was 30s (`Live column drills ...
fullVideo=false`) and the rest were mostly 1-4s. Six suites now carry those
same 84 cases — `live_layout_navigation_test.dart` (26),
`sports_tabs_navigation_test.dart` (10), `sports_panels_navigation_test.dart`
(5), `sports_card_navigation_test.dart` (14),
`sports_matching_navigation_test.dart` (15) and `live_layout_fit_test.dart` (14,
split in two below) over one `live_layout_test_support.dart` holding the fake services. Alone
they measure 69s, 30s, 49s, 53s, 49s and 97s; together 174s. The gate around
those six plus `live_sports_channels_test.dart` and `l10n_parity_test.dart`
went from 317s wall to 211s, and its test step from 317s to 210s.

Each suite pays about 12s of compile and harness startup of its own, so the
split adds work as well as removing a serial block: the parts sum to roughly
350s against 285s for the original file, and all of the gain comes from
overlap. That is why the largest suite was the floor then rather than a 253s
block. It was not the floor for long: at 97s it was still the biggest single
file, so it was measured case by case in the next pass.

## The fit suite is two files, because its cost is spread

The 97s fit suite's 14 cases carry 98.7s of test time in the JSON reporter's
own durations, so almost none of it is startup: `guide and navigation fit`
24.8s, 25.4s and 17.5s at 960x540, 390x844 and 1280x720; `guide sports
survive scores and refresh` 20.6s (that file's cold start) then 2.3s and
2.1s; `tennis tournament cards fit` 0.8-2.1s across four sizes; `sports
header keeps its controls readable` 0.3s across four. No case dominates, and
the expensive ones are not waits that a restructure could delete: the three
fit cases are 68s of real work, mostly inside `settleSports`, which drives
200 rounds of a 5ms real delay so background matching can settle.

So the four loops became two files: `live_layout_fit_test.dart` (3 cases, the
fit loop, 74s alone) and `live_layout_cards_fit_test.dart` (11 cases, survive,
tennis and header, 17s alone). Same names, same assertions, same 14 cases; a
statement-by-statement comparison against the previous commit reports none
missing, added or duplicated. The 68s fit loop is left in one file on
measurement rather than taste: those three cases share its cold start, and
each further file would buy nothing with its ~12s of compile and harness
startup.

Gate after the split, on the same machine: 211s wall to 182s and then 177s on a
second run, test step 210s to 182s and 177s, with analyze 114s/100s, source
audit 10s and tools tests 16s/15s (322s and 302s if the four checks ran one
after another). The nine suites on their own run 163s and
report 94 passing tests, the same 94 as before. One earlier run of the same
command failed its test step at 200s, before these two clean runs; the
failure's output was lost to a truncated log, so it is recorded as an
unexplained flake rather than a saving.

`dart analyze` measured 127s against `flutter analyze`'s 181s on the same clean
tree, and the gate keeps `flutter analyze`: CI runs exactly that command, and a
gate that is faster because it checks something else is not a saving.

The full suite stays out of the runner. It runs in CI's sharded matrix, and a
single serial local run is the only local form that does not flake; wrapping
four checks together does not change that.

## The picker search reads the listing, and the query outranks the guess

The sports card said the game was on CBSSN and offered "No Channel - Choose".
Typing CBSSN into the picker answered with zero channels plus a stray shopping
channel whose current programme was a basketball sitcom, while the same query in
the live guide found the service immediately. Two independent causes:

The live guide search has always matched channel name plus current programme
title *and description* (`lib/utils/live_guide_search.dart`). The picker's search
matched channel name, network alias and programme *title* only - so a listing
that names the network in its synopsis ("Duke at North Carolina (CBSSN)") was
invisible to it. Providers name the network in the synopsis far more often than
in the title, which is why the guide found it and the picker did not. The
picker's now/next slots now carry title plus the first 400 characters of the
synopsis, lowercased but not punctuation-normalized: the searched words already
are, and regex-cleaning a paragraph for every channel on every keystroke is not
worth it on a TV box (measured about +50-90ms on a 20,000-channel catalogue full
of long synopses, in a debug VM; searches are debounced and cancellable).

The stray row was a second bug. The matcher seeds the event's own matched
channels into every search result so a viewer looking at a card always sees its
channels. That seeding sorted above every row the query found, because the
comparator ranked by evidence tier before score - a weak sport match (a sitcom
that mentions basketball) therefore beat the network's own channel. Results now
carry a lens instead of a tier: explicit pick, then a confident match, then "it
answers the typed words", then "the card's weak guess". The bottom lens is the
new one, and it is what stops a stray programme from leading a search it does
not answer.

Widening "the query found it" to the whole lens was wrong in the other
direction: a test pins that a channel the viewer explicitly picked still leads a
search for a rival's name, and the confident case is the same one seeding was
added for (a typed team name is usually absent from the name of the channel that
carries its game). Only the weak guess moved.

The day-window fallback stays title-only: it reuses the guide store's
title-indexed scan, so widening it to synopses would mean a full description
scan of two days of programmes per keystroke. The now/next slot covers the case
that matters for a network query, because the channel airing now is the one the
viewer wants.

## The scoreboard pipeline is a table, not six switches

Adding a league used to mean finding `switch (league.source)` in six places:
`supportsSportsScoreboard`/`supportsSportsSchedule` (two predicates), the URL
builder in `_download`, the cache key in `_scoreboardKey`, the expiry rule in
`_freshEntry`, the parser dispatch in `_parseScoreboardResult`, the bounded-read
host allowlist in `_getScoreboard`, and the schedule-window branch that chose
monthly/ESPN vs daily/regional vs motorsport. Two of those were separate switches
over the same four cases (cache key and expiry are the same axis), and the
bounded-read set was a host list that had to match the URL builder exactly - a
copy-paste bug there silently removes the size cap.

`lib/services/scoreboard_feeds.dart` now holds one `ScoreboardFeed` per
provider: the URI builder, the optional POST body, whether to read with the size
cap, whether to decode UTF-8 rather than trust the charset, the cache window
(day/month/season/current season, which yields both the key and the expiry
anchor), the schedule strategy, and the parser. Everything else reads that
table. ESPN stays the default because most leagues name no provider of their
own, and an unknown source keeps falling back to ESPN's *parser* while still
reporting as unsupported - a saved league from a newer build must not request a
path this build cannot score.

The ESPN parser itself moved to `lib/services/espn_scoreboard.dart` (about 760
lines: team, golf, racing, fight and tennis event shapes plus their helpers) so
the catalogue can reference it without a circular import, and `sports_service`
re-exports it so every existing import path still works. It also leaves the
service about fetching and caching rather than parsing.

What deliberately did not move: the per-league parsers. EASL's pools, K League's
split ranks and RugbyPass's published table are different formats, and a
generic field-mapping engine over them would be longer than the six parsers and
lose their specific validation (position uniqueness, UUID shape, split-phase
codes). The catalogue removes the wiring duplication, not the format knowledge.

`test/scoreboard_feed_catalogue_test.dart` keeps the table honest: every entry
is filed under the source it serves, no two requested feeds share an address,
every catalogue-scored league reports score support, and each provider's URL,
body and decoding flags are asserted once.

## Standings: same shape where it is a dispatch, explicit where it composes

`sports_standings_service._load` held a chain of `if` blocks, one per
own-source competition (B.League, NPB, KBO, ABL, EASL, K League). Each did
read → compute → assign, and because a league has exactly one source, exactly
one block ran: it was a dispatch wearing an if-chain, with the season rule and
the ABL's previous-season retry buried in the middle of it.

`lib/services/standings_feeds.dart` makes that dispatch a table keyed by league
id, carrying the request, method, headers, the season rule (`yearOf`) and the
retry flag. The league id is only half the match: an entry also names its
source and the lookup checks both, because the old code did — a saved league or
a hand-built instance with a catalogued id and a different source must fall
through to the ESPN path rather than being answered by a provider it does not
belong to. The one generic loader is `_loadOwnSource`.

Deliberately not tabled:

- **ESPN itself.** Its table, one-season retry and team-directory fallback are
  one pipeline with three stages, and several leagues then enrich the directory
  with a second source (field hockey, World Rugby rankings, the annual rugby
  competitions and RugbyPass, NPC, the NCAA soccer polls). That composes rather
  than dispatches; a table would have to grow a mini-language for "and then".
  The enrichment order is the correctness property, so it stays visible.
- **MotoGP.** A class table needs a season lookup before the category table, so
  it is not one request and one parser; it keeps its own source object behind
  the same transport.

The standing value types (`StandingTeam`, `StandingTable`, `LeagueStandings`)
moved to `lib/models/standings.dart`, re-exported from the service so every
existing import still works. That was not cosmetic: the per-league parsers
imported the service that calls them, so the table would either have created a
real import cycle or forced the service to own data that is not its business.
Every parser now imports the model instead.

## No OS backup, and three ways a bad payload is refused

Three audit findings shared one property: the configuration plane could leave
the device or replace itself without validation. AUD-002, AUD-003 and AUD-004.

**Android backup is off.** Xtream and Stalker logins are ordinary shared
preferences, with no backup policy in the manifest, so auto-backup could copy
provider passwords to Google's transport and into device-to-device migration
without the viewer opting in. `allowBackup="false"` is the switch that matters;
`backup_rules.xml` (API 23-30) and `data_extraction_rules.xml` (31+) keep the
exclusion explicit for vendor ROMs that ignore it, and exclude the whole data
set rather than just preferences because the app's own backup files are
unencrypted by design. The long-term alternative - moving secrets into
Keystore-backed storage - was rejected for now: it adds a native dependency and
a migration for every existing install, and it solves nothing that backup-off
does not, because the app already offers its own encrypted transfer as the way
to move a configuration between devices. `test/backup_policy_test.dart` reads
the shipped manifest and both rule files, so re-enabling backup fails a test
instead of shipping.

**Fetch errors are rebuilt from the origin.** `http.ClientException`,
`SocketException` and `TimeoutException` put the request URI in their text, and
an Xtream guide URL carries `username=` and `password=` in the query. The guide
and playlist paths assigned `e.toString()` straight to the user-visible `error`
field, so a failure published the viewer's login in Settings and in any
screenshot of it. `safeFetchError` reduces every address to `scheme://host:port`,
redacts credential pairs that arrive outside a URL, and keeps classified
failures ("connection refused") as one sentence plus `host:port` - the port
matters, because one panel host usually serves several subscriptions. It is
deliberately not `safePlaybackError`: playback hides the address entirely, while
a guide failure is only actionable with the host. Provider messages with no
address in them (`Invalid Xtream username/password`) pass through untouched, so
account rejection still reads as itself.

**An unreadable configuration can no longer brick startup.** `getPlaylists`
decoded the preference with hard casts and no guard, so one corrupt entry made
every launch fail, and Retry re-ran the same parse. It now skips unreadable
entries (the rest of the configuration still loads) and logs the failure; a
silent fallback to `[]` was rejected because losing one playlist beats losing the
app, and a partially readable list is the common case after a transfer.
`SettingsBundle.fromJson` therefore had to tighten too, or a corrupt payload
would simply be written and tolerated later: it drops keys the transfer contract
calls device-only (so a hand-built bundle cannot write `nox_active_viewer_id`),
and refuses outright a playlist section that does not decode into
`PlaylistProfile`s - the payload was never valid, and refusing it before the
write is clearer than accepting three of four playlists. `applyTo` re-filters
independently, because `SettingsBundle` can be constructed without `fromJson`.

## Retry rebuilds the service graph

The startup error screen's Retry re-ran `_bootstrap`, but every service field was
`late final`; the second assignment threw `LateInitializationError`, so a failed
launch could never recover without killing the app. The fields are now nullable
with ordinary getters, `_disposeServices` tears down the previous EPG, playback,
playlist and preference objects, and a `_bootstrapping` guard ignores double
taps. Re-keying the whole root widget was considered, but that leaves the first
attempt's timers and database work alive and makes every test recreate the tree;
teardown at the one retry boundary is smaller and testable. `startup_test.dart`
fails the first bootstrap with a wrong-typed preference, repairs the store, taps
Retry and expects the welcome screen instead of `LateInitializationError`.

## Promotions stamp the tag, not the checkout

`promote_stable.py` used `publish_mirror`, which read `pubspec.yaml` from the
current checkout. The documented order promotes before fast-forwarding `main`,
so promoting 0.2.74 from a 0.2.64 `main` wrote `Build: 0.2.64 (2557)` into
`stable-latest` while serving the 0.2.74 APK; the updater trusts that line and
stable clients were never offered the build. Promotion now parses the version
and build from `--tag` and passes them through, and a unit test promotes from a
deliberately stale checkout to pin the behavior. Requiring an up-to-date
checkout was rejected: the tool should be safe regardless of operator order.

The CI gate now also runs on pushes to `beta`, because releases are cut there
and a PR-only or `main`-only trigger never sees the branch being shipped. That
gate immediately caught a settings test still assuming the Multiview row was
built above a 390x844 fold; it now uses a viewport tall enough for every lazily
built section instead of scrolling the list back and forth.

## The phone page wears the app's clothes

`pair.html` used to be a web form that happened to talk to a TV: its own grey
palette, its own square buttons, and the pre-rename project name in every
heading. That page is where a viewer is asked for provider logins, so looking
like an unrelated website undermines the one moment the app has to look
trustworthy on a second screen. It now reads as another screen of StreamSports.

Nothing here is a second design system. The page carries the same tokens the
app does, expressed as CSS variables:

The palette blocks are not approximations: they are the values
`buildPaletteColorScheme` actually produces for each `CyberpunkPalette`,
printed from a throwaway test and pasted in. Re-deriving Material's HCT seeding
in CSS would mean shipping colour-science code to a phone for a page whose job
is one form.

Two traps only showed up once the page was rendered. A custom property that
aliases another (`--select: var(--accent)`) is resolved where it is *declared*,
so a per-palette `--accent` override still left every palette selecting in
Classic's blue — selection is now its own value in every palette. And the app's
true-black branch builds on `ColorScheme.dark()`, whose neutrals resolve to
pure white: faithful alphas there would draw a white outline around every
panel and field, so Lime black's hairlines are white at 8–13% and its secondary
text is white at 62% instead of 100%, which is what keeps the reading
hierarchy the rest of the app has.

The surface tokens copy `SurfaceTokens`' three-way split rather than one general
"rounded" flag: Classic keeps flat fills and 8px corners, Modern adds its glow,
and Stadium Night brings its 16px panels, 18px chips and 12px buttons with
tracked uppercase labels, tracked uppercase buttons and ring-only selection
(`box-shadow: inset 0 0 0 2px` instead of an accent fill) — the same
`focusRingOnly` distinction the widgets make. A selected tab therefore fills
with the accent in Classic and keeps its surface in Stadium Night, which is
exactly how a focused row behaves on the TV.

The look reaches the phone through the query string (`?p=<palette>&s=<surface>`,
next to the existing `b=restore`), not through the payload: it changes nothing
about what the TV accepts, the fragment still carries the relay key, and both
the relay and the LAN server route on the path alone. On the setup form the
selects start on that same look, so sending never resets a theme the viewer
already chose, and changing either one repaints the page — the choice previews
itself while the thumb is still on the screen.

## First run sets up on the phone, not the remote

A new install used to ask "add a playlist?" and then hand over a form built
for a remote: provider login, then a second trip through Settings for the
look, the clock and the update channel. Each of those already had a phone
path — but as five separate QR codes, each knowingly limited to one thing.

So `PairingKind.setup` is one payload with two halves:

```json
{"mode":"setup",
 "playlist":{"mode":"xtream","name":"…","server":"…","username":"…","password":"…"},
 "settings":{"palette":"oled","surface":"stadium","clock24":"true",
             "scores":"false","update":"stable"}}
```

The phone page reuses the Add Playlist form rather than growing a second
one, so Xtream, M3U and Stalker share the same fields, validation and
"Send to TV" button as the existing flow; `.setup` only unhides the Stalker
tab, the content-type choices and an appearance section. That keeps a fix to
the playlist form from having to land twice.

On the TV side the settings are applied *before* the playlist is added. The
add starts its own guide refresh and catalogue load, and those paint the
first guide rows; applying the theme afterwards would show the old colours
for a second and then switch. Playlist failures roll back the empty profile
and leave the screen up — the phone page has already stopped its session, so
`PhonePairPanel` shows "Code expired" with a New code button and the viewer
rescans after fixing the details.

`PairingResult.fromJson` only accepts the keys in `setupSettingKeys`, and
`PairingKind.playlist` refuses a setup payload even though it carries a
valid playlist mode. Between them, a stale page, a hand-edited one, or an
old QR code still on screen cannot write a preference the phone page was
never meant to touch. Unknown palette or surface ids are ignored at apply
time instead of being rejected, so a newer phone page that offers a theme
this build does not know cannot break the whole setup.

### Setup is not a one-time screen

The same screen opened from Settings > Your TV > Set up from phone, because a
second playlist or a later look change is the same job as the first one. It is
the identical route and payload handling, not a copy: the tile pushes
`SetupFromPhoneScreen`, and the success path pops to the first route, which
from Settings means back to the app rather than to an empty welcome page.

The apply path is covered by `test/phone_setup_test.dart`, which follows the
fake-manager pattern the Add Playlist tests use and drives the panel's own
`onResult` callback rather than a test-only door into the screen. It asserts
all five settings land in storage and in the live preference objects, that the
playlist is saved with the phone's credentials and its guide starts, that an
unsupported key writes nothing, that a failed first load removes the profile
and leaves the QR panel showing a New code button, and that the two session
kinds refuse each other's payloads. `PhonePairingSession.acceptsResult` exists
for that last assertion: opening a real socket to prove a refusal rule would
test the server, not the rule.

The panel keeps a waiting spinner while it is on screen, so its tests pump
frames instead of settling; `pumpAndSettle` only returns once the success path
has popped the screen, which is exactly why the failure case needs the former.

What stayed out of the setup form: league and team picks, the language, and
the playback buffer choices. The point of that screen is the five-minute path
from install to a picture; every one of them is on the settings page below.
Hidden-channel and rename flows keep their own QR codes, because they act on
a catalogue that does not exist yet at first run.

### Settings without a playlist

The QR code under Settings > Your TV is a *setup* code: it carries a playlist
because that is the job there. Every other preference — clock, language,
startup buffering, live buffer, playback at startup, the resume pill, the
Movies / Series / Multiview rows, hidden scores, the update channel — could
only be changed by scanning that code and writing a provider login into it
first, which made the phone's settings page unusable as a settings page.

`PairingKind.settings` and a `.settings` view in `pair.html` split them:
`{"mode":"settings","settings":{…}}` carries no playlist at all, and
`SettingsFromPhoneScreen` applies it with no `PlaylistManager` in scope. The
page shows the app-wide preferences a remote makes tedious, grouped the way
the settings screens group them. The setup page falls back to the same
payload: with every playlist field left blank it sends the look and update
choices alone instead of demanding a login, and `SetupFromPhoneScreen`
applies them and pops with the settings-saved confirmation. Any single typed
playlist field still means a playlist, so the full validation runs and a
half-filled login cannot silently drop the provider. Either QR code can now
change a setting; only a typed playlist adds one.

Two rules keep a short visit from doing more than was asked:

- The device's current values travel in the URL query
  (`phoneSettingsSnapshot`), under the same keys the payload uses; the look
  keeps its existing `p`/`s`. Both forms open on them, so sending after
  changing one row leaves the rest alone — and the setup form's clock, scores
  and update choice no longer start from hardcoded defaults either.
- `phoneSettingKeys` is the one allow-list for both payload modes and
  `applyPhoneSettings` the one writer. `PairingKind.playlist` refuses a
  `settings` payload and `PairingKind.settings` refuses a setup payload, so an
  old code still on screen can neither add a playlist nor write a preference
  its page never offered; `PairingKind.setup` accepts both, because its page
  can now send either. An unknown value inside a known key (a palette or a
  buffering preset from a newer build) is ignored rather than fatal.

`test/phone_settings_test.dart` covers it: all fifteen keys land in storage and
in the live preference objects, a payload of values this build does not know
changes nothing, the payload parses with no playlist fields, the snapshot
round-trips through the allow-list, the session kinds refuse each other, and
the screen renders with no `PlaylistManager` provider at all.

Two pieces of the phone path stopped waiting on work that is not the viewer's
business. The page is read once per process and only when a phone first asks
for it, so opening a code no longer loads 55 KB that may never be fetched; and
a channel change goes through `setChannelLocally` rather than the updater's
`setChannel`, whose release-feed check used to sit between tapping Send and the
confirmation screen — with a slow network the phone could sit on "Sending…"
until the session expired.

## Gold Rush: black first, gold for focus, scarlet for everything else

The 49ers palette (`gold_rush`) is a true-black palette like Lime black and
OLED, but its two accents are not interchangeable. Gold carries the focus
ring, the focused text and the selection, because that is the one accent a
viewer has to read from ten feet and the team's scarlet does not survive it:
`#AA0000` on pure black is under 2.5:1, so a focus border in it disappears.
Scarlet is therefore lifted to `#E03A45` (4.9:1 on black) and kept to badges,
the swatch's second bar and secondary gradient stops, where it reads as the
team colour without competing with focus. The scheme is explicit rather than
seeded — `trueBlack` already bypasses HCT — so the phone page's CSS carries
the same values, and scarlet doubles as that page's error tone rather than a
third red being invented for it.

## Five team palettes: lift the accent, don't repaint the team

`red_october` (Phillies), `philly_special` (Eagles), `orange_friday`
(Giants), `happy_valley` (Penn State) and `death_valley` (Clemson) are
true-black palettes like Lime black and Gold Rush: pure black surface, flat
containers, and one accent that has to work as a focus ring, a focused label
and a section tick at ten feet. Each team's own colour was measured against
black and moved only as far as that job needs:

- Phillies `#E81828` is 4.57:1 on black — passing, but with no headroom for a
  1.5px border, so it lifts to `#EE2E3C` (5.1:1).
- Eagles Kelly green `#00843D` is 4.36:1 and fails outright; `#009A44`
  (5.7:1) keeps the hue instead of drifting toward Lime black's lime.
- Giants orange `#FD5A1E` already reads (6.7:1) and is untouched, with the
  team's own cream as the second accent rather than a second orange.
- Penn State's `#041E42` blue is 1.3:1 on black — a navy that disappears
  into it — so it lifts to `#4489D6` (5.8:1), the brightest accent in the
  set, which is what it takes to carry a focus ring. White sits beside it.
- Clemson's purple carries focus, not its orange: the official `#522D80`
  is 2.05:1 on black, so it lifts to `#9A67D8` (5.3:1), and orange
  `#F56600` (6.8:1) drops to the second accent. This was a correction: with
  orange first, Death Valley and Orange Friday were two orange focus rings
  in the same list, and the purple is the half of the pairing that no other
  palette owns.
- White is the second accent on both Philadelphia palettes because that is
  the teams' own second colour, not a substitute for a missing third hue.

The ink on a focused primary fill is now chosen from the accent's luminance
(`tv_theme.dart`) rather than one warm near-black borrowed from gold: the
light accents (Gold Rush, Lime black) keep it, and the team reds, greens,
blues and oranges get a neutral near-black instead, landing between 4.5:1
and 7:1 on their own fill. `assets/pair/pair.html` carries the matching CSS
blocks and select entries, so the phone page offers and previews all five
team palettes too.

Neighbours were the one real trade-off in shipping all five: Orange Friday is
deliberately more saturated than Ember's amber/coral, Happy Valley's royal
blue is brighter and bluer than the three blues that already shipped (Dark
grey, OLED black, Light), and Death Valley's purple sits closer to
Midnight's indigo secondary — but Midnight's focus accent is cyan, so the
rows still differ. Each reads as its own row in a list of thirteen.

## Stadium Night is a look, not a palette

Direction B first shipped as a colour palette and read as "different colours,
not a new look" — correct, because colour is the one dimension every install
already changes. The look now lives in `SurfaceTokens` as a third
`SurfaceStyle`, which is where geometry already lived:

- **Shape**: 18/12/14 radii turn rows, chips and settings tiles into pills.
- **Focus**: `focusRingOnly` keeps the resting surface and shows focus with a
  2px ring plus a 22px halo, instead of Classic's accent-fill slab. This is the
  single change that most reads as a modern streaming UI on a TV.
- **Type**: `uppercaseLabels` + tracking for section headings, `titleWeight`
  w800 for team and fixture names, `scoreSize` 19 for scores, and tracked caps
  for status words (LIVE, FINAL); sentence-case legacy stays untouched.
- **Colour** is still the separate `Lime black` palette (`stadium_night` id).

Widgets read tokens instead of hardcoded values so nothing else in the layout,
focus order or data path moved: `settings_section`, `tv_menu_tile`,
`live_navigation_body`, `sports_widgets` (chips) and `sports_fixture_row`.
The look is opt-in; Classic and Modern are byte-identical to before.

The palette label had to change from "Stadium Night" to "Lime black" once the
look took that name — two entries with identical labels made the row
ambiguous on screen and in tests.

### The look reaches every screen through the theme, not per-widget edits

The first pass only converted the Sports hub and settings, so dialogs, the
player sheet, chips, inputs and menus kept their own baked-in radii and
rendered as a hybrid. The fix is at the top: `buildAppTheme` now takes the
`SurfaceStyle` and builds dialog, card, chip, popup-menu, tooltip, snackbar,
input and button shapes from the tokens, and `withTvThemeIfNeeded`, the root
`MaterialApp`, the TV home shell and the library shell pass the saved style
through. A screen that never mentions tokens still follows the look.

Everything below the theme that owned a surface was then converted with
`lookTokens(context)`: settings tiles and section cards, the bottom bar, mode
buttons, player dialogs/rows/actions, search headings and empty state,
transfer error cards, poster cards and sports detail cards. Each conversion
uses `rounded ? token : legacyNumber`, so Classic and Modern keep the exact
pixels they had — asserted in `test/surface_style_test.dart`, which checks
Classic dialog 12 / card 10 / chip 8 and no dialog title style, alongside
Stadium's 22 / 16 / 18 and its w800 title.

Scores and records are wrapped in `Flexible` + `FittedBox(scaleDown)`: the
19px score, or a long record, shrinks to the card instead of clipping. The
same test renders the card at 320px — the tightest of the four layout sizes —
with three-digit scores and asserts no overflow plus the w800 title and 19px
score, so the look cannot regress into a palette swap.

## RadioGroup traps a TV remote

The update channel picker shipped as `RadioGroup` + `RadioListTile` and had
to be reverted to plain `TvMenuTile` rows: the group's shortcuts map
Up/Down (and Left/Right) to intra-group selection with wraparound, so on a
remote — where Up/Down *is* focus traversal — pressing Down on the last
option wrapped back to the first instead of leaving for Download/Install
below. The codebase's standing rule for exclusive choices on TV is one
ordinary focusable per option with document-order traversal (`ModeButton`'s
doc comment); the leading radio icon now carries the selected state so the
rows keep their radio affordance without the group's key handling.
`test/app_update_channel_test.dart` walks Down out of the section with
arrow keys so a regression traps the test instead of the viewer.

## A beta install was never offered the next beta

The channel defaults to Stable, and nothing recorded that an install came
from `beta-latest`: both channels download the same bytes, and promotion
republishes those bytes unchanged, so the APK cannot carry the answer. A
tester who installed `StreamSports-early.apk` therefore followed the stable
feed, whose newest build is the last promotion — behind the build that
tester runs. The startup prompt only offers something
*newer* than the installed build, so it never fired, and the only way to
get the next beta was opening App updates and switching to Early builds by
hand.

The fix adopts Early on the first check whose stable mirror is behind the
running build. That reaches exactly that population: stable is never older
than a stable install, so nobody who never opted in can be offered a beta,
which is what the channel default exists to guarantee. The adoption is
written to storage as a real choice, so it survives the promotion that
lifts the stable build to the tester's number (a detection remembered only
for the moment would flip back to Stable exactly then), and it never runs
once a channel was chosen, so a tester who picked Stable keeps it. Two
alternatives were rejected: a build-time flag (the promoted bytes are the
same file, so every stable viewer would inherit it) and always checking
both feeds and offering whichever is newer (that prompts non-testers for
betas).

## Update offers name their channel

The roadmap required that a user can tell from the prompt whether a build is
early or promoted. `AppRelease` carries `isEarly` from whichever rolling
release it was read (`beta-latest` vs `stable-latest`), and both the startup
prompt and the App updates status show a Stable/Early build line under the
version. One alternative was stuffing the channel into the versioned release
notes, but the notes are written at cut time on beta when the channel isn't
decided yet — the rolling release is the only thing that knows. The seven
channel strings ship with real fr/es/it translations instead of joining the
untranslated fixture, since an opt-in screen that shows English to half its
audience defeats its own purpose.

Decisions that shaped the code, and the alternatives that were rejected.

## Leagues and teams in one screen

The league picker was a flat list of the whole catalogue (213 competitions), so
choosing a sport meant scrolling past every other sport, and followed teams lived
behind Standings with an add flow that required picking a league, waiting for its
table, then finding the team in it.

Three shapes were considered:

1. **A sport tree with a Teams tab** (built). Sports are rows that open in place;
   only sports that already show a league start open. Search flattens the tree so
   a rare league is still one query away. Teams are the second tab: the followed
   list, plus an add flow that walks sport → league → every team the league lists.
2. **One three-level tree** (sport → league → team). Neatest, but the deepest
   level loads over the network, and a lazily-loaded third level is the hardest
   thing to drive with a D-pad and to keep focus-stable.
3. **Two screens behind one entry.** Least work, but keeps the split the design
   was meant to remove.

The tab shape won because each tab stays a flat, fixed-height list — what
`CompactChoiceList` and its remote navigation already handle well — and the team
list loads one league on demand instead of scanning everything.

Ordering is `sportDisplayPriority` (US football, basketball, baseball, hockey,
soccer, then the rest alphabetically); within a sport it stays
`leagueDisplayPriority`. `sportsStandingsLeagues` moved into
`lib/utils/sports_presentation.dart` so Standings and the team picker can never
offer different leagues.

Bulk "Show/Hide listed" acts on the open sports only, which is why a closed sport
can never be changed by accident. Hiding everything remains a draft: an empty
selection is never persisted, and Restore selection brings back the last saved
set.

## A conference pick reads its conference

College conferences are stored as separate leagues bound to a scoreboard group
(`espnGroup`) and keep `hasStandings: false`, because they reuse the parent
competition rather than owning a feed. The team picker inherited that literally:
it asked for the sport's team directory, so "SEC Football" listed every college
football team ESPN knows (763 of them, across every division).

ESPN's standings endpoint honours `group` (`/standings?group=8` returns the SEC
alone, 16 rows), and the parameter survives the season retry. So a league with
an `espnGroup` now reads grouped standings, and it is never allowed to fall back
to the whole-sport directory — an honest empty list beats 763 wrong teams. The
same rule fixes Standings when a conference pick is selected there.

Poll views (Top 25) stayed out of this: they filter games by rank, not by a
roster, so Add team does not offer them as team lists.

## A My Teams row, not a pinned strip

Followed teams already sorted first inside each sport row, but the viewer still
hunted row by row. A separate strip pinned above the list was considered and
rejected: it needs its own focus zone (up into it, down out of it), which is the
exact plumbing that caused the Teams-tab focus bug, and it holds screen space on
days none of your teams play.

So My Teams is a synthetic first `_Section` in the grouped Events list, built
from the same games the sport rows show. It rides the existing row focus, scroll
and lazy-build machinery unchanged — up from the first sport row lands on it, up
again reaches the toolbar — and it vanishes on team-less days so the rows below
never shift for an empty strip.

Duplicating cards across rows forced one piece of new plumbing: two rows shared
a card's focus node and widget key, and a focus node can only belong to one
row. Only the My Teams row gets section-scoped card keys (`my-teams:<game>`);
every other row keeps the plain game key, so existing navigation and tests are
untouched. The heading is the same exception: it carries a star and drops focus
into its first card instead of selecting a sport.

The in-player Scores panel needed nothing structural either: its Up/Down scope
cycle (Live, All, each sport) already skips empty scopes, so My Teams is one
more scope with a followed-team predicate, hidden when nothing is followed.

## A Live Sports row is named for the game, not the channel

The pinned category listed the channel each followed game is on, so a golf
afternoon read "GOLF CHANNEL HD" down the list and nothing said which
tournament was being played. The row's name is now the game's own title - the
tournament from the provider's event name ("RSM Classic"), or "Away at Home"
for a team game.

The second line was the channel's EPG programme, which describes the feed and
not the game: a golf tournament read as whatever the cable channel had
scheduled. It is now the game's own state - the score, then the clock with who
has the ball ("BUF 17-14 · Q3 4:12 · 2nd & 7 at NE 32"), or for a field
event the leader ("Round 3 · Leader · S. Scheffler · -12"). Hiding scores
keeps the clock and drops the possession line, the same spoiler gate the sports
cards use, so following a team never leaks its score from the guide.

`LiveSportsChannels.titleFor` owns the substitution and returns null for the
Sunday lead channel and for anything that is not a live game, so RedZone (a
channel, not a fixture) and every other category keep their channel names. The
Timeline Guide's label column and the fast-browse banner read the same method,
so the category is named one way in all three places.

The guide's timeline carried the channel's EPG title and nothing else, so a row
named "Northwestern at Virginia Tech" while the game sat at 48-68 told the
viewer only who was playing, and a game with no EPG entry (tennis on a channel
the guide has no schedule for) was a "No program data available" block. The
block covering now reads the score first and the game second, and stands in for
the missing programme where there is none.

Only the block airing now carries it: a score is a fact about the minute it was
read, so stamping "48-68" on the row's evening programmes would claim they are
being played at that score. The block order is deliberate too - a two-line block
has room for two lines, and a game name long enough to wrap would push a score
placed second out of the block entirely.

The score in the label column is its own line above the name. It started as a
tag in the playlist slot, which is a pill drawn over the name and 12dp of top
padding, so a two-line column clipped both; set beside the name it also ate a
third of the 152dp column, leaving the name too little to say which game it
was. A landscape row is 36dp and holds the score plus one line of name, so the
name loses its second line there.


## A stopped cut puts its own bump back

The release script edits `pubspec.yaml` and `CHANGELOG.md` before it builds, so
a run that stopped at the APK audit left both files bumped with no release
commit behind them. The next cut refuses to start on a dirty tree, which meant
discarding the leftovers by hand every time - and forgetting that step left the
retry building a version nobody had released. The script now captures both files
before the bump and writes them back if anything fails before its release
commit, staged copies included, so a retry starts exactly where the failed
attempt did. Once the release commit exists the bump stays: that is what makes
the tag, the CHANGELOG entry and the version inside the APK agree.


## The guide's block names both sides, and the label column stops repeating it

"MAN 32-51" fit the block but asked the viewer to decode a box score, and the
same fact appeared twice: the cell's score line and an orange score line above
the game's name in the label column. The cell now reads "Manhattan 31 / Miami
52" - both sides spelled out, away first to match the row's own "Away at
Home" - with the winning side's score in bold, then the clock and who has the
ball on the second line.

Giving the cell the game's title as well is what cut it off at the block edge:
"MAN 32-51 * 15:00 * 1st" plus "Manhattan at Miami" is three lines of text in a
two-line block, and the overflow landed on the score. The title left the cell
because the label column already names the game, so the two now divide the
work: one says which game, the other says what the game is doing.

Bold is a span, not a second string: `guideLines` returns each line as
(text, strong) segments and the block renders them in one `Text.rich`, so the
winning score is set apart without the cell parsing scores. The names come from
the same `shortName` the row title uses, which keeps "Thunder 31 / Lakers 52"
consistent with "Thunder at Lakers" beside it.

The score line is first for the same reason it always was: a long game name
wraps, and a wrapped second line ellipsizes the tail of the block, not the
score. A block with no score at all - tennis, golf, a game before it starts -
puts its status and leader on that first line instead, and hiding scores leaves
the status alone.

Live Sports no longer passes a label status. `selectionStatus` was doing two
jobs - the Multiview picker's "In use" tag, and "these rows are games" - so
dropping the score needed a separate `liveSports` flag rather than a callback
that always returned null.

## A stall waits 3 s before the main player resumes, but never a channel change

The main player started, and resumed after a stall, at media3's 500 ms. That
keeps channel changes fast, but live TS arrives at real-time speed: after a
stall the buffer is empty and refills at 1x, so 500 ms of media runs out again
at the provider's next gap and every hiccup becomes a stutter loop instead of
one clean pause. Multiview already waited 4 s for the same reason.

The floor lives in `LiveBufferLoadControl`, not in the DefaultLoadControl
thresholds. Raising `bufferForPlaybackAfterRebufferMs` there would also apply
to a viewer who chose "Small (1.5 s)", because the delegate keeps its own
larger threshold after the reserve is met - a settings screen would be
advertising a number the player ignores.

So the wrapper now tells apart three things it used to collapse: Off, Gradual
and a chosen reserve. It keeps the raw setting (negative is Gradual) instead
of storing both as zero, and the constructor records whether a Buffering
preset is set, since a preset already brings its own resume threshold and the
floor must not add to it. The floor applies only when all three hold: Live
buffer Off, no preset, and media3's rebuffering flag, which is false on the
first start and after a seek, so channel changes and scrubbing stay at 500 ms.
The byte-budget escape hatch is untouched, so a RAM-capped device still starts
when the delegate's budget says it must instead of waiting for media it can
never hold.

The trade is deliberate: a real stall shows Buffering for up to about 3 s on a
link that delivers at 1x, rather than flickering through repeated short
rebuffers.

## A followed team belongs to its competition, not to the league view

Favorites are stored as `leagueId|teamId`, and matching a game was exact: the
game's league id had to equal the stored one. College football breaks that,
because one competition is browsable through several ids - the full College
Football list, and each conference pick ("ACC Football", "Big Ten Football")
that narrows it by ESPN group - and the same game is labelled with whichever of
them the viewer shows. A team saved from the ACC table then vanished from the
College Football list, and one saved from the College Football list vanished
from the ACC list. Two favorites could show as one, alternating with the
leagues that were shown.

`SportsLeague.parentLeagueId` already records that a pick narrows a full list
(the league manager uses it so a pick and its parent are never shown together).
Favorites use the same relation through `sameSportsCompetition`: an exact id
still wins, otherwise a conference or poll pick and its full list count as one
competition and the team id decides. Nothing widens past that relation, so the
same numeric team id in another sport stays unfollowed - ESPN reuses ids across
sports.

The team picker's tick marks stay exact on purpose. They report whether this
league's own entry exists, and its toggle writes that entry; widening the tick
would let a tick unfollow a different id and appear stuck.


## The device transfer said "did not answer" for three different failures

Four faults sat behind that one red box on the sending screen.

The search was a fixed ten seconds: probe, wait 8 s, probe again, wait 2 s. A
receiver normally answers in one or two, so its row appeared at once and then
stayed disabled behind a spinner (`enabled: !_busy`) for the rest of the window.
`discover()` now returns on the first offer; the socket keeps listening
afterwards, so a device that answers later still reaches the live list without
another search. The repeat probe stays, one at 3 s while nothing has answered,
because a dropped broadcast is the reason a receiver goes unseen at all.

Starting Receive twice, or switching roles, left the previous receiver holding
the discovery port. The new receiver lost the bind inside `_openDiscovery`'s
catch and kept only its HTTP server, while the old one went on advertising a
session the screen no longer drove - so a tap was refused, or the approval woke
a session nobody was watching. `_stopListening()` now tears down whichever role
was running before either starts, and one sender owns the list after Search
again.

The sender's timeout sat ten seconds past the receiver's approval window, too
little slack for a cheap box to write its answer, so a decline could arrive
after the sender had given up and been reported as silence. It is thirty seconds
now, which lets the receiver's own answer win.

Every handshake failure shared one sentence. `handshakeFailure()` separates a
refused connection ("that device is no longer waiting"), a silent receiver ("did
not answer in time") and a rejected request, with its status code. A refusal is
the tell for a receiver whose screen is gone, silence the tell for a suspended
one; neither is timing, which is why the first reports could not be reproduced.

## A transfer list where both devices were "This device"

The receiver advertised the hardcoded name `'This device'`, so the sender's list
showed a row that read like the phone in your hand. Both roles now ask a
`deviceName` method on the existing device channel: Android's own device name
(what Android TV's Device name setting writes), else manufacturer and model,
with an "unknown" maker or model treated as empty. `DeviceTypeService` exposes
it as `transferName()`, which never returns null - `unnamedDevice` is "Android
device" - because a fallback that reads like the local device is the confusion
being fixed. The constructor defaults use the same name, so no path can produce
the old row.

## A transfer approval outlived by its request

Accepting the code on the receiving device could still end with "that device is
no longer waiting" on the sender. The sender held one POST open for the whole
two-minute approval window, so everything between acceptance and success was
that single TCP connection surviving the walk to the other device: a phone that
locked, a Wi-Fi power save, or a box that dropped the idle socket took the
answer with it, and the sender reported the loss as a device that had stopped
listening. The receiver had answered - its answer went nowhere.

The approval now lives on the receiver. A hello that asks for it (`poll: true`)
is answered at once with `pending` and the code, the sender asks `/status` every
second on a fresh connection, and the receiver keeps the approval until it is
used, declined, or the window closes. `_startApprovalClock` ends it by itself,
because nothing waits on it any more. A dropped poll costs a second, never the
transfer.

Both old directions still work: a hello without `poll` takes the original
blocking path, and a reply without `pending` is read as a final answer, so an
older build on either side transfers as before. The code, the X25519/AES-GCM
keys and the single-use approval are unchanged.

## A reset that arrived before the approval did

The 0.2.93 report was a sender that failed seconds after the code was accepted,
not minutes, so the approval was never the thing that timed out: the connection
died while the request was in flight. Two gaps came out of that.

The sender treated a dead hello as a device that had stopped listening, when it
could equally be a reset after the request had been read. The approval now
lives on the receiver, so after a socket failure the sender asks `/status` once
before giving up: if the other device is holding the approval, the transfer
continues and nothing is lost. Only a device that does not answer at all is
reported as gone.

The refusal also hid its cause. `handshakeFailure()` now appends the OS reason
in one short line - "Connection reset by peer", "Connection refused",
"Connection closed before full header was received" - because those point at
different faults: a reset means the request landed and the answer died, a
refusal means nothing was listening on that port. One sentence for both left
the field reports unreadable.

## The league category beat the channel that was actually airing the game

A Saturday board of college football games all named one channel: the provider's
"NCAAF 01", while the scoreboard said each game was on a real network. The
channel the scoreboard listed was found, too - it just lost. The ordering put a
channel's own category above a guide programme. A group named "NCAAF" matched
every college football game at once and scored 340, while the FS1 slot that read
"Rutgers at Penn State" scored 500 but sat one rank lower. The category is a
guess about a whole league; the guide listing is proof about one game, so guide
now ranks above category, which still ranks above the generic league/sport
fallback.

The picker also offered the league label before the broadcaster in its search
chips, so "NCAAF" was the term staring back at a viewer who needed "FS1". The
broadcasters are now first, because they are the only suggested term that names
one feed rather than every feed in a league.

Rejected on the way: making the per-channel merge prefer the kind of evidence
over its score. It fixed nothing here - a listed broadcaster and a guide airing
both already outrank a category - and it changed which label a channel that
matched twice reported ("Found in the guide" became "Found by its name" for a
tennis feed named for its players). Three older tests caught it on CI, and the
smaller change was the right one.

Measured on a synthetic playlist (FS1 plus two "NCAAF" group feeds, Rutgers at
Penn State): before, the order was NCAAF 01, NCAAF 02, FS1 (guide, 500); after,
FS1 leads and the two category feeds follow, with the listing case unchanged.

## The failover screen nobody could open

The player has offered a one-press failover for a long time: `PlayerControls`
resolves a stored channel link and shows "Switch to ..." beside the controls.
The link itself was written into storage, carried by backups and device
transfers, and read on playback. What was missing was any way to create one.
`ChannelLinkingScreen` was written to do exactly that, its own doc comment said
"embedded in EPG settings", and it was removed from that page - so for several
releases nothing in the app constructed it. A restored backup could carry links;
nobody could make a new one.

It was also written for the wrong case. A link had to point at another *enabled
playlist* (`enabledCount >= 2`, and the picker filtered the source playlist out),
which is backwards for the common provider: the backup is a second copy of the
same channel in the same list, "ESPN *" beside "ESPN". That is a different
relationship from "the same service supplied by two subscriptions", and it is the
one a viewer actually wants to reach for when a stream starts stuttering.

So the screen now opens from Settings > Your TV > Channel links, requires only a
channel to exist, and its picker lists the source's own playlist first with the
rest following. Reciprocal links behave as before: linking ESPN to ESPN * also
fills ESPN *'s link back when it had none, which is what makes the player offer
the switch from either side.

Auto-Pair first paired only across playlists: within one playlist a name match
cannot tell a backup copy from a regional or quality variant, because
`canonicalChannelKey` drops punctuation and quality tokens, so "ESPN", "ESPN *"
and "ESPN HD" all reduce to the same key. That left the common provider layout
entirely manual. The rule now also pairs inside one playlist, but only when the
raw names differ by decoration alone and exactly one counterpart exists. The
comparison is on the name's letters, digits and `+`, upper-cased, with a
trailing run of anything else acting as the marker: `SPT | ESPN`,
`SPT|ESPN*` and `SPT | ESPN *` all reduce to the same core, so spacing or a
different star glyph cannot hide the pair. `+` stays in the core because
`ESPN+` is a different service, and `ESPN HD` has a different core from
`ESPN`, so a quality variant is still never taken for a backup. A second
ambiguous backup is left for the picker.

A cross-playlist exact match still wins, since that is a real second
subscription rather than a duplicate feed, but an *ambiguous* one no longer
vetoes the provider's own copy: the playlist-local backup is the target the
viewer actually asked for, and it is unambiguous as soon as exactly one
counterpart exists.

## The player that kept spinning

A live stream can look healthy to the native watchdog and still stall: every
few minutes the decoder runs out of buffered data, refills and plays on. The
one-press failover covers that only while somebody is looking at the controls.

Playback now counts real stalls: one episode of `StreamPhase.buffering` that
lasts at least three seconds, with at most two of them inside ten minutes. The
one that trips it is the second - a single refill is normal on a live edge. On
that second stall the channel's stored link is resolved and played.

The switch is deliberately narrow: the fullscreen player only (a home preview
that quietly changed channel would be a surprise, and there is nowhere to
offer Undo), only a link that still resolves, and off unless it is turned on in
Settings > Your TV > Channel links. Multiview keeps its own controllers, so
this path never touches it.

Two rules keep it from acting at the wrong moment. A null controller is the
teardown window - the old stream is being released and the next one is not
attached yet - so no switch can run on the last health update of a closing
stream, and the stall count is dropped as soon as the controller goes away.
Once a switch has happened, both of its channels are barred from another
automatic switch until playback stops. A 30-minute cooldown was tried first
and rejected: with reciprocal links, two equally bad feeds would simply take
turns every half hour. The snackbar's Undo plays the original back, and that
return is barred too, so it cannot immediately fail over again.

The player registers a callback on the service for as long as it is up, so
there is no stored notice, sequence number or build-time side effect to get
out of step with a rebuild.

The counting is a pure `BufferingFailoverWatcher` fed the health sampler's
phase and seconds, which is what the tests exercise. The numbers are not tuned
on real hardware yet: ten minutes and three seconds are the starting point,
and a field report should decide whether they stay.

## Sports search is a per-playlist choice

A playlist is all-or-nothing today: enabling it feeds Live TV, the guide,
manual search and Sports. When one provider dump is large and its sports
listings are noise, the only lever was turning the whole playlist off, which
also removed its channels from browsing.

The switch lives on `PlaylistProfile.includeSports` and defaults to true. It
deliberately does not filter the matcher's index: the hub's picker searches
by hand across every playlist, so the index, the guide id scope and the title
search keep it. `automaticSportsMatches` narrows suggestions where they are
consumed instead - the hub's progressive hints, applied batches, discovery
matches and My Teams lookups, then multiview and the player's own game
lookup. A saved pick from a switched-off playlist survives, because it is the
viewer's choice rather than a suggestion.

The cost is honest: narrowing at the consumer leaves the scoring work for a
switched-off playlist inside a hub pass, and only removes the cards it would
have produced. Filtering inside the matcher would skip that work, but it would
also hide the playlist from the picker's hand search, which is the behaviour
the switch must not change.

An unknown playlist id counts as searched on purpose: during restore the
catalogue is incomplete, and defaulting the other way would silently drop
coverage for every playlist the manager had not loaded yet.

The switch does not make the hub stop rechecking what it does search. Event
checks age out after five minutes and a guide revision starts a new pass;
that is the cost of keeping a channel card honest, not the flag this note
describes.

## Returning to the hub keeps the board across a guide refresh

The browse cache used to fold both guide revisions into its read key, so any
guide update - a provider EPG refresh, a resync, one edited channel - threw
away every completed match and the hub started over with an empty screen.
One changed row cost the whole day's work, which is what "go back and wait
again" was.

The key now holds catalogue (playlist), day and preferred playlist only, and
the snapshot records the guide it was matched against. On restore the session
always comes back; `guideGames`, the completed-discovery marker and its
expiry are restored only when the guide still matches. That keeps the two
kinds of evidence apart: a match is the viewer's channel card and survives a
guide revision (updateInputs ages it and the next pass rechecks in the
background), while a discovered fixture exists only because of the guide rows
that named it.

The snapshot cap moved from two to four. Today the hub is the only writer,
and the key varies by day and preferred playlist, so two slots meant a
day-change or a preference edit could drop the board someone was about to
return to. Four leaves room for those variants without unbounded memory: a
snapshot is bounded by the 2000-identity guard and memory pressure clears
the whole cache.

Staleness is unchanged: five-minute ageing, guide-revision invalidation and
the completed-signature check all still decide what gets rechecked. This
change only decides what stays visible while that happens.

## A supplementary guide source starting is not new evidence

`EpgService` bumps `changeRevision` in `notifyListeners()` and only in the
evidence paths. The supplementary-source loop in `_runRefresh` wanted a status
line ("Filling guide gaps · 2/3") and reached for the plain notify, so every
extra source published a new revision before it had fetched anything. Sports
reads that revision as "the guide moved" and unchecks every match, which is why
the board looked like it was re-searching itself on each refresh. The loop now
calls `_notifyStatus()`, the same status-only path the rest of the pipeline
uses; evidence still reaches the revision through `_reloadCaches` reporting a
real change. `currentGuideRevision` was already gated on `evidenceChanged`, so
nothing else had to move.

## An aged result is refreshed, not reset

Sports remembered each fixture's match past its own transitions, but "due
again" and "never checked" were the same fact to the screen: any result that
aged out of `SportsMatchSession.checked` made the card pending again, so every
live fixture flashed back to a spinner and re-entered the Possible filter each
time its five-minute memory ran out. Nothing was wrong with the matches - the
published flag simply meant two things.

A completed check now stays completed for display purposes
(`wasCompleted`/`completedCount`) even when it is stale, and `checked` keeps
its meaning as the work left to do. The session exposes `hasDueRechecks`, and a
pass forced only by aged results - same signature, no event without a completed
check - runs silent: no `_matching` state, no progress in the status line. The
board is byte-identical before and after, so the safety net for channel
rotation stays in place without being visible.

Blanking the whole pass instead would lose that safety net; raising the live
horizon would only make the churn rarer, not gone. The remaining feedback for a
finished event with no coverage is the Possible filter dropping it once, which
is its documented promise ("events still being checked").

## A re-parse that changed nothing is not a refresh

`liveRevision` fingerprints each session's list instance, so a reload that
parsed the same channels into new objects looked like a brand-new catalogue:
Sports re-indexed every channel and re-matched the day for a sync the provider
had not changed at all. `PlaylistSession` now compares the incoming list with
the one already published and refuses the replacement when the content matches,
keeping the old objects and the group index in place. A different list still
replaces and still bumps the revision.

The compared fields are listed explicitly rather than derived, because the risk
runs both ways: a field readers use that the check ignores would be a real
change nothing notices - the failure `Channel.mutationEpoch` exists to prevent
for in-place edits - while comparing too much only costs a replacement. The
list lives next to that comment so the next field added to `Channel` is an
decision, not an oversight.

## A structural fingerprint for the live catalogue

`PlaylistManager.notifyListeners()` used to bump `liveRevision` unconditionally,
but most notifications are not about the channel list at all: a favourite, a
score batch, a library rescan, a loading phase. The Sports hub keys its restore
cache and its catalogue check on that revision, so each of those looked like a
new catalogue and the cached board was never a hit.

The revision now moves only when a fingerprint changes: per session, the
contributing list's identity and length (a reload replaces the list, an append
only grows it), the enabled flag, and the hidden group/channel sets.
Identity-and-length is deliberate - hashing 80k channel names on every
notification would cost more than the matching it guards.

That leaves the one mutation a structural fingerprint cannot see: renames.
`Channel.name` is the only mutable catalogue field (`url` and `group` are
`final`), so it is now a setter that bumps a static `Channel.mutationEpoch` when
the value actually changes; the constructor writes the backing field directly so
loading a catalogue does not count as a mutation. The fingerprint includes the
epoch, so a direct `channel.name = ...` anywhere - including code that never
touches `ChannelRenames.apply` - still invalidates matching. Rename is also the
only path that needed this: a different URL is a different `Channel` object.

`changeRevision` still moves on every notify; only the revision that means
"the catalogue changed" is narrowed. `_visibleLiveSnapshot` is still cleared
every time, so screens that read channels directly keep seeing fresh data.

## Time passing is not evidence

A completed Sports match was considered stale after five minutes and queued for
a background recheck. That rule cannot tell a 7pm fixture checked at 2pm from a
live game whose channels just rotated: it rechecked the 2pm fixture at 2:05,
2:10, 2:15 while measuring nothing new.

The check now expires on the fixture's own memory horizon,
`sportsMatchMemoryUntil`: five minutes while it is live or about to start,
thirty minutes for one later today, six hours once it is over, and never past
a known transition (kick-off, fixture end, F1 build-up, listing
start/stop/expiry). Kick-off doubles as the go-live transition, so an explicit
"did it just go live" branch was removed once the boundary covered it - it
could only be true when the boundary had already passed.

A first attempt dropped time-based expiry altogether and rechecked only on
`checkedAt`-relative boundaries. `sports_match_session_test` caught it: a live
match whose programme runs for hours has no nearby boundary, so its card
would never be rechecked while its channels rotate. The horizon keeps the
part that matters - a live or imminent fixture is still cheap to recheck -
and drops the part that did not: a fixture hours away is no longer rechecked
all afternoon. Programme end is still not a recheck trigger; it withdraws the
evidence through `_programmeIsFresh`.

High-confidence matches stick like a saved pick. A completed row whose top
match is the picker's "High confidence" evidence (guide, name, category) or
a saved pick uses a six-hour horizon instead of five/thirty minutes, still
capped by the same boundaries, so a live game is not rechecked every five
minutes while its programme runs. Programme stop, kick-off or a listing
change still ends it early, empty rows are never sticky, and a guide
revision still rechecks - the saving is the timer, not new evidence. Possible
coverage keeps the short horizon, and the live-cohort recheck still runs when
a new competitor arrives, because shared feeds need the conflict check.

A changed fixture used to blank the card even though age never does: any
fixture-identity change (a rebound guide slot, a retitle) dropped the rows
before the usability check, so the card flashed to pending while the recheck
ran. Manual picks only looked immune because the matcher reproduces them in
the first progressive batch; guide rows need the slow guide queries. Now a
visible event whose core is unchanged (same teams, timing) keeps its rows
while the change it owes rechecks - validated by the same usability filter,
so an actually-ended programme still withdraws. A changed core (teams,
timing, phase) or a restored archive against a new fixture still invalidates
outright, and the core comparison only runs after the full fixture already
mismatched, so quiet polls compute nothing extra.

Retention follows the same vocabulary: `sportsMatchMemoryUntil` replaces the
`checkedAt + 5 minutes` expiry, so a retained card lives until the fixture's own
next transition instead of evaporating early. Age still never blanks a card:
the viewer keeps the channels they are about to press until a completed pass
replaces them, and once a programme stops it is dropped rather than queued,
because a card offering a channel that now shows something else is worse than
no card.


## A layout choice is a catalogue event even when nothing changes

The live-catalogue fingerprint infers everything else from what it can see:
list identity and length, hidden sets, channel names, the merged view. Layout
is the exception, and instrumentation showed why. `setCategoryLayout` writes
the folder flag to storage and then rewrites the profile, but when the profile
already said `organised` and the flag was flipped back to what the app started
with, the net state was identical - so no fingerprint moved and no revision was
published, while the viewer had just asked for a different grouping.

`setCategoryLayout` therefore bumps the profile revision itself, before the
profile write. It is a user action that regroups the catalogue, not a derived
observable, and a fingerprint that tries to detect it by diffing values will
keep missing the cases where the values come back to where they started.


## A score poll is not a load

The hub polls scores every 30 seconds while it is visible, and the poll went
through the same path as a cold open: `_load(silent: true)` still set
`_loading`, cleared `_error` and `_channelError`, and published feed progress
into `_scoreActivity`. The status line reads all four, so a background tick
relabelled a finished board as `Loading sports` / `Events: loading 0%` /
`Channels: waiting` every half minute, and a documented failure the viewer was
reading disappeared on the next tick.

`_load` now derives `background = silent && !forceRefresh`. A background poll
leaves the loading state, the score-level error and the progress notifier
alone; it still fetches, still applies rows, still rechecks matches. A
refresh (`silent` plus `forceRefresh`, which is what the refresh button and
pull-to-refresh use) keeps the whole load path, so the spinner and the
`Refreshing sports` reason still appear when the viewer asked for them.

`_channelError` is the exception and is still cleared by every load: a fresh
channel check supersedes the previous one's failure, and the test that pins
`Channels: guide scan` on resume depends on that. Clearing it in the matching
pass instead broke `Channels: check failed` when a queued pass started right
after a failure, so the clearing stayed where the load already did it.

Board replacement stayed on `!silent` rather than `!background`: a refresh is
`silent`, and swapping in `cachedGamesForDay` emptied the board it was
refreshing (`unexpected scores failure retains events and permits retry` caught
it).


## The channel index outlives the guide it was built beside

Returning to the hub restores a snapshot of the last completed board, and used
to throw the whole restore away when the guide had changed: the early return
sat above the playlist fields as well as the guide fields. The playlist side is
not guide evidence - `_indexedPlaylistRevision` says which channel catalogue
the matcher's index was prepared from, and a guide refresh says nothing about
that catalogue. Re-indexing every channel to recheck a guide was the most
expensive part of the return after a background guide refresh.

Restore now records `_indexedPlaylistRevision` from the playlist before the
guide comparison and returns only for the guide-derived fields (`_guideGames`,
`_guidePlaylistRevision`, `_lastMatchSignature`, the discovery marker and its
horizon). The pass still rescans the guide for event coverage - that evidence
did change - and skips `prepare` because the catalogue did not.

The test pins it on the catalogue-load counter: a first visit indexes once, a
same-guide return indexes nothing, and a return after `epg.notifyListeners()`
still indexes nothing while the board fills and the day's events are fetched
again.

## A connection count is a snapshot, not a gauge

The playlist details panel could tell you how many connections the account
allows but not how many were in use - the number that actually explains a
provider refusing a stream on a one-connection login. Xtream's login response
carries it as `user_info.active_cons` through the same `player_api.php` call the
app already makes, so showing it costs no extra request.

It lives on the profile beside `maxConnections` and is read from there, so it
is as old as the last successful authentication: Refresh playlist reconnects
through the same load, and the row carries its own check action that issues
just the login request, so nothing polls it on a timer. A live gauge would mean
repeated API calls while the screen is open, per playlist, for a number panels
compute lazily anyway; a snapshot plus an on-demand check answers what the row
is for - was something else holding my slot? - without turning a settings page
into a monitor.

The check reuses `_connectWithFallback` for the login alone and disposes the
client it made: it never calls `loadFromCatalog`, so it cannot replace the live
catalogue, restart a playing stream, or fail the playlist into an error state
when the panel is momentarily unreachable. A failed check keeps the last known
number rather than blanking the row.

Zero is meaningful here, unlike `max_connections`, where 0 conventionally means
unlimited: `active_cons: 0` says nothing was streaming anywhere. A panel that
omits the field clears the stored value instead of leaving a stale number
behind, the same rule the expiry date already follows. Stalker portals report no
such field, so their playlists never show the row.

## A fingerprint does not need the list it fingerprints

`PlaylistManager.notifyListeners` compares a structural stamp so a change that
cannot touch the live catalogue leaves `liveRevision` alone. Favourites, scores,
loading phases and library metadata all notify; none of them are new channels.

The stamp hashed the sessions, then called the merged `channels` getter and kept
only its length, first id and last id. `channels` is not a field: it expands
every enabled session's live list into a fresh list, so that line allocated a
list of every channel - tens of thousands on a big provider - on every
notification, to read three values and throw the list away.

The merge is a pure function of the sessions, same order and same
`hasCatalog ? liveChannels : channels` choice, so the stamp now walks
`_enabledSessionsSortedFor('tv')`, adds up lengths and remembers the first and
last id it saw. Same answer, no allocation. Count plus the ends still catches an
emptied or replaced merge.

The test counts reads of the getter itself: a manager with a loaded playlist
notifies three times and must not read `channels` once. With the old line the
count climbs on every notification, which is exactly the regression this pins.

A manager with no sessions at all has nothing to walk. In the app its merge is
empty, so reading it there is free - and it keeps a harness that supplies its
own list, as the layout fixtures do, able to clear it and still bump the
revision. That is now the only case that reads the getter, and the notification
path for a real catalogue never does.

## A poll is not a verdict

The thirty-second score poll is a background refresh, not a load: it must leave
loading markers, errors and the board alone when nothing moved. Two leftovers
from that split survived in `_load`.

`SportsChannelPicks.load` ran on every load, and `SportsMatchSession.updateInputs`
treats a new picks object as new decisions (`identical`, not equality), so it
re-encoded every event's matching identity - a `jsonEncode` per event - once a
poll. The screen now keeps the object until the stored picks JSON differs, which
is also how a pick saved by another Sports route arrives.

The `setState` at the start of every load also rebuilt the screen for an empty
update: on a poll it could only ever clear a failure that was showing or carry a
different feed error, so it now runs only when one of those is true.

The final `setState` always replaced `_games` with a freshly merged list and
rebuilt the screen. When the service hands back the same game objects, no field
on the board can have changed, so the poll compares object identity against the
raw rows it last merged and skips both the merge and the rebuild. Identity is
the only comparison a poll can make cheaply without knowing every field a card
draws, and it cannot be wrong: identical objects have identical fields.

The third leftover - `_channelError` cleared at the start of every load, so a
failure blinks off and back on while the cause persists - stays as it is. The
change was tried and reverted: keeping the failure across a poll makes the hub
show its banner after a resume, where `sports_card_navigation_test` pins the
status to `Channels: guide scan`, which only reads that way once no error is set.
Moving the clear into the matching pass was tried even earlier and broke
`Channels: check failed` when a queued pass started right after a failure (see
the silent-poll note above). The blink is the visible cost of a resume that
tells the truth about the new scan, and the audit ranked it below the two fixes
that cost nothing.

Test: a tick answered with the same game object proves the card widget is still
the same instance and the identity counter did not move; reverting either guard
fails it.

## The first pass waits for the guide it will read

`EpgService.init` ends with one `notifyListeners`, which bumps `changeRevision`
and with it the `_guideVersion` the Sports matching signature contains. That is
deliberate - it publishes the cache the app just loaded - but a hub opened
before it finished matched against the empty cache and was queued again when
the revision landed: two passes for a guide nobody had changed.

`_rematch` now waits for `playlist.whenRestored` and `epg.initialCacheReady`
before it builds its signature. `initialCacheReady` joins an init `main` already
started and never starts one, so a screen cannot open a database on its own
behalf, and a harness with no init in flight waits on a completed future.
Scores are untouched: `_load` still fetches and paints rows immediately, and
only matching waits.

The test holds `initialCacheReady` open, opens the hub, and asserts no pass ran
while the board already showed its event. Without the gate the same run starts
two passes.

## A signature is not a place for object identity

The Sports matching signature contained `_matchSession.identities`, a `Map`. It
compared equal only because `updateInputs` keeps the same map instance when the
encoded identities are equal (`mapEquals` before replacing). That is a real
guarantee today, but it lives in another class: a refactor that rebuilt an equal
map, or a copy that recreated it, would make the signature look different and
run a full pass for evidence that had not changed.

`SportsMatchSession.identitiesRevision` is now the signal. It increments in the
same branch that replaces the map and nowhere else, and `copy()` carries it, so
a restored board's saved signature still matches the session it came from. The
screen puts that int in the signature instead of the map, which also keeps the
signature cheap to compare on a big day.

The test pins both directions: equal evidence on a new model leaves the revision
and the map instance alone, new evidence moves both, and a copy keeps the
revision it was saved with. Dropping the increment fails it.

## A published APK names itself

0.2.119 and 0.2.120 published the same bytes, and both said 0.2.118 (2611) in
their manifest. `flutter build apk` had been run before the version bump, so the
APK carried the previous release, and `cut_release.py --skip-build` attached it
under the new tag. Installing "0.2.120" therefore installed 0.2.118 again: the
app reported the old build, the updater saw a newer version, and every device
offered the same update forever. Two releases and three installs per device went
into that loop, and `audit_apk.py` could not see it - it scans entries and
filenames, not manifest metadata.

The build now pins its identity: `--build-name` and `--build-number` are passed
from the version being released, so the manifest follows the release rather than
whatever `pubspec.yaml` said when the build happened to start. The cut then reads
the label back with `aapt2 dump badging` and refuses to publish a mismatch, which
turns a silent delivery failure into an error at the moment of cutting. `aapt2`
comes from `ANDROID_HOME/build-tools`; a machine without it only warns, since a
machine without the Android SDK cannot build the APK either. `--skip-build` stays
for emergencies but no longer bypasses the check.

The rule this leaves: the only proof of what a release carries is the version
inside the artifact. A checkout's `pubspec.yaml` states an intention.

## A preview reads the cache, not the provider

The organisation picker explained both layouts in one sentence and regrouped
the whole rail the moment one was chosen, so the only way to judge "Organise
with StreamSports" was to pick it and look. The picker now offers a preview
built from the categories already cached for that playlist: no provider
request, no catalogue rebuild, nothing written.

It calls the same `buildLiveCategoryTree(..., 'organised')` the rail calls
instead of re-deriving folders for display. A second renderer would drift from
the first, and a preview that disagrees with the result is worse than no
preview. That includes the tree's compaction: a folder holding a single child
is collapsed, so the preview shows `Formula 1` rather than a `Sports` wrapper
the rail would never show.

The groups are read when the dialog opens, not when the picker builds, because
a playlist that finishes loading while the screen is open must preview what it
now has. The dialog stops after 400 rows and says so: a large provider can yield
thousands, and the point is the shape of the tree, not an exhaustive listing.

It previews Live TV only, and now says so in the button and the dialog. The
picker also drives Movies and Series, but those are classified by
`LibraryCategoryTree`, not this tree, so previewing them here would either show
something the user will not get or need a second vocabulary on the same dialog.

## "Football" is two games, so the region decides

The raw-category mapper reads titles, and one title is genuinely ambiguous:
"Football" is the American game in US and Canadian lineups and soccer
everywhere else. The sport rules had no idea where a category came from, so a
`US| FOOTBALL` dump - NFL channels, to its provider - landed under `Football`
next to `Soccer`, while `American football` sat nearly empty.

`providerSportCollection` now takes the region `parseProviderCategory` already
extracted. A bare `football` (or `football channels`, after the suffix strip) is
American football in `us`/`ca` and soccer elsewhere. Every explicit spelling
wins over that guess: `soccer` and `association football` are soccer anywhere,
`football league` stays soccer because it names the English competition, and
`american football`, `college football`, `ncaa football`, `ncaaf` and `cfb` are
American football regardless of region. The same explicit college forms fold
into `basketball` (`ncaab`, `college basketball`, `ncaa basketball`), and generic
basketball/american-football collections now share the subfolder their branded
siblings (NBA League Pass, NFL Sunday Ticket) already used.

Two labels changed so the ambiguity is visible: the folder is `Football
(soccer)` and the generic collection is `Football (soccer) channels`. The
collection label matters because the tree collapses a one-child folder, so in a
small catalogue the collection name is the only thing the viewer sees. The
dedicated-network map is keyed by that collection label, so it moved with it.

The curated vocabulary reads the region too - `_collection` and
`liveCategoryPath` both call `parseProviderCategory` - which also stopped
`CA| FOOTBALL` from disappearing into the Canada region bucket. Region buckets
still win for every other category.

Tests in `test/football_mapping_test.dart` pin US/CA/UK/Arabic/no-region, the
college forms, both games in one tree, the collapsed one-child case and the
curated path.

## Two rows called "Sports channels"

The generic dump (`SPORTS`, `TSN`, `SPORTS NETWORKS`) is one collection and its
own label is `Sports channels`. The branded networks (Sky Sports, TNT, DAZN,
ESPN+, Flo) used `Sports › Sports channels` as their *path*, so the tree had to
build a folder with exactly that name next to the collection. Two siblings, same
words, different icons - and no way for the viewer to tell which is which.

The folder is the one that was misnamed: it holds named networks, not generic
sports channels. It is now `Sports networks`, the collection keeps
`Sports channels`, and both the raw rules and the curated `_collection` emit the
new path. `_categoryOrder` is keyed by the folder label, so its child-order
entry moved with it, and the guide's saved-folder migration now rewrites an
expanded `/Sports/Sports channels` to `/Sports/Sports networks`. The old
forward mapping (`Sports networks` → `Sports channels`) was removed rather than
reversed in place: a key/value cycle in that map would migrate whichever entry
it met first, and anyone holding the pre-rename key already has the right name.

`test/live_category_folders_test.dart` pins the pair apart: with a generic dump
and three networks in one playlist, `Sports` has exactly two children, the
`Sports channels` one is a collection, and the `Sports networks` one is a folder
holding the networks.

## Folding the two sports rows back together

Renaming the folder fixed the duplicate *name* but not the duplicate *row*: a
provider with both a generic dump and named networks still showed `Sports
channels` and `Sports networks` beside each other as two places to look for the
same thing. Two entries for one concept is the actual complaint, so the generic
dump now takes the `Sports › Sports networks` path too and becomes a collection
inside that folder:

```
Sports
  Sports networks          (folder)
    Sports channels          (collection: SPORTS, SPORTS NETWORKS, TSN)
    Sky Sports, TNT Sports, DAZN, ESPN+, Flo Sports
```

One row at the `Sports` level, and the generic bundle keeps its own label where
it is unambiguous. The curated path (`_services`, `_sportsNetworks`,
`world sports`) follows the same path, so a curated catalogue and a raw one
agree. `_categoryOrder` lost the now-unreachable `Sports channels` entry from
`Sports` and gained it as the first child of `Sports networks`.

Worth remembering when reading a tree: `_compactNode` collapses a folder that
ends up with a single child, and hoists a sole subfolder's children into its
parent. So on a catalogue whose entire sports content is the generic dump plus
a couple of networks, `Sports` is left with one subfolder and shows the
networks' children directly (`Sports channels`, `Sky Sports`, ...) with no
`Sports networks` level at all. The fold holds either way - there is never a
`Sports channels` and a `Sports networks` row side by side.

## Pulling the sports out of a 4K bucket

Some providers keep one quality bucket - `4K`, `4K UHD`, `4K & 8K Channels` -
with everything high-definition inside it: sports, movies, news, documentaries.
There is no category to map, because the category is the quality, and the sports
channels inside it were previously unreachable from `Sports` (a `US| 4K SPORTS`
title fares no better: `_generalSports` matches whole names, so the topic word is
lost and the region guide claims it).

So `Sports` now carries a view row - `4K sports`, or `4K & 8K sports` when both
bucket sizes exist - that selects channels from those buckets by name. The cue is
a positive list of broadcasters and competitions (`espn`, `sky sports`, `dazn`,
`nba`, `premier league`, ...), not a `sport` substring: a bucket mixes movies and
news, and only a known name is evidence. `isQualityBucketCategory` decides what
counts as a bucket: a 4K/8K/UHD marker plus no topic words left after removing
`4K`, `UHD`, `HDR`, `channels`, `and`. `4K SPORTS` and `CINE PRO 4K` are topics,
not buckets.

The bucket keeps its own row and every channel it always had; this is a second
way in, not a move. Consequences worth knowing:

- Presence is decided from category metadata only. Building the tree must never
  walk channel lists (`test/quality_sports_test.dart` pins that with a list that
  throws on read), so a bucket whose channels are all movies still shows the row
  and resolves to nothing when opened.
- `LiveCategoryCollection` gained an optional `channelCue`. When set, membership
  is "channel belongs to one of these source categories AND its name matches".
  `refreshLiveCategoryCollection` re-points a view at the current buckets instead
  of re-deriving sources from classification labels, which no label would match.
- The view is appended after `_compactNode` runs, otherwise a Sports folder left
  with only the view would be hoisted away and the row would land at root.
- A view's `sources` are the real bucket categories, so the existing contract
  holds (sources are categories, a collection always has some), long-press lists
  the buckets, and row icons read the bucket. The catalogue invariant "every
  category appears once" becomes "every category appears once as a title" -
  `sources(tree)` now yields a bucket twice by design.

## A bounded wait for the guide preload

`EpgService.init` opens the store and then reads now/next for every channel from
every provider. 0.2.118 made Sports wait for all of it: a pass started earlier
matched an empty guide, and the revision `init` publishes when it finishes then
queued a second pass, so one cold open cost two passes. That fixed the double
pass by paying the whole preload first - on a 12,000-channel box the hub sat on
"Waiting for channel check" (a card whose work stage is still null) for about a
minute.

The wait is now bounded to three seconds. The second pass came from that one
unconditional revision, not from the preload, so the gate can be cheap until the
stage numbers say whether the bump itself should go. A preload that finishes
later then costs one more pass, which is the pass that was already being run.

A bounded wait exposes the slice read. `sportsGuideSlice` is queued on the same
database connection as the preload, so behind it it can hit its own 10-second
timeout and return nothing. A pass over that empty slice marks events complete
with no channel - a verdict it never earned. So the matcher now reports
`guideSliceDeferred` when a pass matched without reading the store, and the
screen declines to publish or complete a pass that found nothing while deferred:
events stay unchecked, cards stay on "Waiting for channel check", and the next
trigger retries. A deferred pass also stops caching its empty snapshot
(`_snapshotKey`/`_snapshotUntil`) and stops persisting it, so retries rebuild
from the store instead of serving the emptiness for five minutes. Existing
matches are retained the same way: a deferred silent recheck cannot blank a card.

The slice cooldown after a timeout is keyed on the revisions it was measured
under. It used to suppress every read for 30 seconds, including the read the
preload's finishing revision was about to make, which made the first pass after a
slow preload empty by construction. New guide evidence now reads immediately;
only the same evidence backs off.

## The hub's live pass does not wait for the guide snapshot

A name-only pass (`includeGuide: false`, the hub's early "Broadcaster
suggestion · checking guide" roll) used to call the same `_syncGuide` as a
full pass, with only disk persistence switched off. So before it could name a
single game in progress it read the catalogue's guide slice, built a now/next
snapshot for every guide id, and shipped it to the worker isolate - evidence
the pass is not allowed to score with.

The worker now builds that snapshot only for a pass that reads guide rows. The
full pass that follows builds it once and every later pass reuses it, so the
total work is unchanged and one build moves behind the rows the viewer is
waiting for. What a hint pass loses is the contradiction checks that need
current guide evidence: a stale channel name can be offered for a few seconds
before the full pass removes it. That is the same trade the pass already made
by not scoring guide rows, just visible for longer on a cold open.

With no name-only caller left, `_syncGuide`'s promotion path - a cached
snapshot gaining disk persistence without being copied again - was
unreachable, and is gone along with the `allowGuideDiskCache` message. Only a
pass that builds the snapshot can persist it.

The hub's early pass is also queued `interactive`, so it runs ahead of the
startup warm-up's queued `primeGuide` instead of behind it. It still cannot
cross a queued `prepare` barrier: that index is what it matches against.
`test/sports_snapshot_reuse_test.dart` pins both halves - no store read for a
name-only pass, and the live pass reporting `matching` before the warm-up
reports `guideSnapshot`.

## A guide with no rows yet must not hold Back

A cold start on a slow box could leave the app sitting on the Timeline Guide
with no key doing anything: D-pad presses and Back both ignored, until the
channel and guide loads finished and it recovered by itself. Two no-op paths in
that window explain the input half of it, and both were real regardless of what
the device was busy with.

`moveVertical` returned early when no block had taken focus yet. That is the
state the guide is in after it is entered while its rows are still arriving (or
while the cursor sits on the column scope): Up/Down were swallowed even once the
rows were there, until something else put the cursor on a block. It now enters
the grid through `focusEntry`, which is the same entry point Left/Right and the
category picker already use.

Back trusted its focus request. `_moveColumnFocus(-1, 2)` asks the groups column
for focus and returns; Flutter applies focus after the frame, so a column that
could not take it (rows still loading, mid-rebuild after a fold) silently
dropped the request and `_focusDepth` stayed on the guide. The next Back did the
same thing, so the viewer had no way out but force-quitting. `_handleBack` now
checks the result on the following frame and, if the cursor is still in the
guide, moves it to the tabs column — which always has rows, including on a
brand-new install — so Back always makes progress and the press after it offers
the exit prompt.

The other half of that report is not settled. Nothing in the input routing
swallows a Back press outright on the TV layout (`canPop: false` only routes it
to `_handleBack`, and the native hold-to-fullscreen gesture still navigates when
Dart declines), which leaves the main isolate being busy as the remaining
suspect: this repo has already measured cold-start decodes eating 43% of the
main thread's time, past Android's five-second input timeout. The two fixes
above turn "stuck until the data lands" into "one extra Back", not into a
guarantee against a blocked frame, so a repeat report should be measured on the
device (input-to-handler latency while the guide loads) rather than guessed at
from the code again.

## The hub starts before you open it

First open of Sports used to be the trigger for everything: the channel index,
the guide snapshot, the guide's own event discovery and the day's score feeds.
On a cold start the one piece `main.dart` already warmed sat behind
`EpgService.init()`, which on a 12,000-channel box reads now/next for every
channel first — so in practice the warm-up started about when a viewer who was
quick to the hub would have opened it anyway, and the event feeds never started
at all until the screen mounted.

The warm-up now runs in three ordered pieces instead of one:

- **The channel index** starts as soon as the live catalogue is restored. It
  hashes 12,000 channels and sends record batches to the matching worker; it
  never touches the guide store, so it no longer waits for the preload.
- **Discovery and the guide snapshot** start when the preload finishes. Both
  read the store on its single connection, and starting them earlier would put
  their queries in front of the preload's own reads — the reverse of the delay
  0.2.128 fixed. Discovery is switched on by an explicit `discover` argument —
  it used to be implied by passing a progress callback, which left the warm-up
  (no screen, no progress to report) faking one — and the matcher caches the
  result for the hub's first pass.
- **The day's events** are fetched into `SportsService`'s own cache the moment
  the playlist is restored. The service caches per league and day and skips a
  request whose cache is still fresh, so the hub's first load reuses the
  entries instead of downloading them; a failed prefetch just leaves the hub to
  fetch on open, as before.

What this does not do is remove the hub's first pass. It still validates its own
inputs and publishes results when it opens, because that pass owns what the
cards show; what it no longer does is start from an empty index, an unread guide
and an uncached day. All of it is best-effort and unawaited: the splash, the
guide preload and playback are not delayed by any of it.

## Live Sports is loaded behind the guide, not behind a remote press

The pinned Live Sports category is the only guide entry whose rows have to be
computed: `MultiviewSports.liveGames` reads the guide and runs the matcher, and
until that returns the category has nothing to draw. Opening it therefore used
to mean watching "Looking for live games..." for as long as that took, on the
device that can least afford it.

It now warms once the guide preload and the sports index have finished, which is
the only ordering that helps. Starting it earlier would put its reads in front
of the preload (the mistake 0.2.128 fixed) and its matching in front of the
index that makes the matching cheap, so the wait would move rather than shrink.

Two costs, both accepted. A viewer with followed leagues pays that matching at
startup whether or not they open the category — skipped when no leagues are
saved, so a viewer with no interest in sport pays nothing. And rows still age
out after two minutes (`LiveSportsChannels.refreshAfter`), so opening the
category later refreshes it again; the warm-up does not remove that refresh, it
means the refresh has rows on screen while it runs instead of a spinner.

## A soccer feed's place is evidence

ESPN publishes an MLS club by its full name ("New England Revolution", as both
name and short name), while a provider labels the event feed by the place
alone: "(Apple) (MLS) 002 | New England vs. Philadelphia (2026-12-02
18:55:00)". `_teamPhrases` deliberately kept only multiword club identities, so
that label matched nothing by name and the event fell back to tournament
coverage — "Possible · Tournament coverage" on a feed that names the fixture
exactly. With no guide entry for those channels the name is the only evidence
there is, so the card looked like the matcher had given up.

`placePhrase` derives the place a provider would use: a leading brand word is
dropped and what remains is the place ("Sporting Kansas City" → "kansas
city", "FC Dallas" → "dallas"), otherwise the club's last word is its
nickname ("New England Revolution" → "new england", "Philadelphia Union" →
"philadelphia", "St. Louis City SC" → "st louis"). The name pass accepts that
as evidence only when **both** sides are named by place and neither side's full
club name appears, so the rule that made the original conservative still holds:
"Adelaide vs Lion City Sailors" pairs a place with a different club's full
name and is still refused for Adelaide United; a same-place derby has no single
place phrase to pair (`placePhrase` returns none when both sides are equal);
`conflicts` still refuses text naming another fixture's team; and a feed
labelled for another day is refused by the date check before any of this runs.
The first attempt added the place to the ordinary phrase set and that guard
caught it (`sports_research_regressions_test.dart`), which is why the evidence
is gated per label instead of widened for every guide row. Tests:
`sports_matching_test.dart` ("a soccer event feed named by the club place…",
"a brand prefix leaves the place the feed is named by" and "a bare place never
pairs two clubs from the same city").

## A playlist can match Sports without living in Live TV

The big provider's guide is poor and the small provider's sports coverage is
not, and the per-playlist Sports switch could only ever take a playlist *out*
of the hub while leaving it in browsing. The two settings that looked like a
split both failed for the same reason: hiding the big playlist's groups, or
switching its Live TV content off on an Xtream/Stalker playlist, empties or
filters the live catalogue itself, so the channels left browsing and matching
together.

`PlaylistProfile.sportsOnly` makes the split explicit instead. Browsing keeps
reading `visibleChannels`, which now skips such a playlist for `'tv'` — the
merged Live TV list, its groups, `hasLiveChannels`, hand search — and its guide
is skipped in `epgSources()`/`portalGuideSources()` because nothing browses the
channels it would describe. Sports reads the new
`PlaylistManager.sportsMatchChannels`/`sportsMatchChannelsFor`, which include
those sessions, so `SportsChannelMatcher.matchChannels` and its preferred
playlist ordering are unchanged from the hub's point of view. Movies and
series never consult any of it.

The playlist stays *enabled*, which is what keeps playback working
(`isPlaylistEnabled` is still true) and its VOD catalogue in the library. The
three states are one chooser rather than a second switch: a switch cannot say
"off for browsing, on for Sports", and two switches invite "sports-only and off
at once".

`setPlaylistSportsScope` takes the three states rather than two booleans, so
"sports-only and switched off" cannot be stored and one change is one storage
write and one catalogue revision. Sports-only needs the live catalogue, so on a
catalogue playlist whose Live TV content is off the same write turns that
content back on: the channels stay out of browsing either way, so nothing
visible changes. Skipping the EPG is the point — its download, storage and rows
are for channels nobody can browse.

## Stations

A station is one real channel that several playlists each carry a copy of
(`lib/models/station.dart`, seeded by `lib/utils/station_seeding.dart`).
Membership is three token rules over the channel name — the same canonical key,
the same provider backup-word stripping, the same ambiguity veto — not fuzzy
matching. Fuzzy matching would join `NCAAF: Miami vs Louisville` to a different
programme every week, and when it is wrong the viewer has no way to say so; a
rule that can be read off the name is reviewable in Settings, which is why the
Stations screen exists at all.

A blocked pair (the viewer split the two) refuses a whole group rather than
just its own edge. If A and B are split and C matches both, C's copy says
nothing about which side it belongs to; joining it to either one would silently
undo the split. Refusing costs a merge, never a channel, because the split
member's own manual station has already taken it out of the group.

A split or dismissal has to be undoable, or the screen is a one-way trap: the
feed disappears from the list and its blocks make reseeding refuse exactly that
pair forever. So what the action produces carries `Station.splitFrom` — the id
of the station it came from — and `rejoinStation` merges that group back. The
blocks it recorded are dropped, but only the pairs *inside* the rejoined group:
a pair blocked by an earlier, unrelated split stays blocked. Merging reuses the
original id when the parent still exists, so the next reseed recognises the
group instead of inventing a second id, and a group whose parent id is gone
(the whole station was dismissed) still has a stable id to come back to.

The first shipped station build hung on a real account, and the shape of that
is worth keeping: a viewer with 4,322 stations opened Channel links, whose
button asked for the station count — that seeded the whole catalogue inside a
build, on the UI thread. Seeding then tried to carry over each group's old id
by scanning every stored station for every group, which is quadratic: 161 ms for
the first pass over 4,300 stations but 643 ms for the second, and Android's
restart-into-the-same-screen made it a startup hang. Three changes, all of them
about doing less:

* The old-id carry-over is a member -> station index with an order rank, not a
  scan (643 ms -> 131 ms for the same input, measured on the dev machine).
* Only manual stations are persisted. An automatic station is a pure function of
  the catalogue and its id is the hash of its members, so writing thousands of
  them bought nothing and cost a half-megabyte JSON blob on the UI thread.
* The Stations screen is a flat row list behind `ListView.builder`, and the
  Channel links button no longer asks for a count. Building every station up
  front is the other half of the hang.

Demotion is memory-only (`lib/services/station_failover.dart`). A dead feed is a
fact about this connection right now — a box that overheated, a provider that
was down for a minute — not a property of the channel, so a fresh launch deserves
a fresh try, and a deliberate tap clears its own entry.

Guide coverage (`EpgService.hasPrograms`) is a set lookup on the normalised id
(`_withData.contains(...)`), so asking it once per member is cheap enough for a
guide row. Stage 1 does not ask it at all: the failover walk needs the explicit
link, then the viewer's pick, then stored order, and nothing about which feed
has listings. The coverage rule and its memo land with the collapsed guide row
that shows it.

## Station rows (stage 2)

The collapse happens in `PlaylistManager.visibleChannels`, not in the guide
widget: the guide, search, the multiview picker and the player's own channel list
all read that one getter, so collapsing there is one change instead of four. The
merged list is built first (`mergedChannels`) and the row is the member the merged
list places it at — so a station appears in the group of the member that
represents it, never twice, and the row's programme data is that member's
`epgId`.

Which member represents the station is `StationPreference.rowFor`: the viewer's
explicit pick, then their preferred playlist's member *when the guide has data for
it*, then any member the guide has data for, then the preferred playlist, then
stored order. Coverage is weighed before plain order because a row the guide knows
nothing about draws an empty timeline, which is the thing the station exists to
avoid; a row is resolved once per station and memoised on the station list's
identity plus `EpgService.changeRevision`, never per frame.

Per-playlist browse (`visibleChannels(playlistId: ...)`) stays **uncollapsed**:
"show me this provider's channels" is a question about one playlist, and hiding
its duplicates there would be a lie. The favourite list collapses with the same
helper, and a group filter that hides the chosen member falls back to the first
member still present, so filtering never hides the whole station.

Starring the row stars every member of the station, not just the shown one:
the row already reads as one channel, and a star that vanished when the
preferred member changed would be a bug the viewer cannot explain. Un-starring
clears every member for the same reason — otherwise the star would come straight
back from a sibling starred before. Resume and history keep recording the member
actually played, and `stationRowForChannelId` resolves it back to the row.

The coverage answer is bound once at startup (`bindStationCoverage`) rather than
read from `EpgService` inside the manager, so the player still never opens the
guide database. That is also what keeps the check a bound set lookup instead of
a query, and what lets the tests supply their own merged catalogue without
reimplementing the collapse.

## Merged categories

Collapsing channels still left the category column listing each provider's
groups, so two playlists that both carry USA / Sports / Movies produced six
rows. `PlaylistManager.mergedTvGroups` (`lib/utils/merged_categories.dart`)
merges titles that more than one enabled playlist carries: one row per title,
matched on trimmed lower case (providers capitalise freely) and shown with the
first playlist's spelling, because inventing a label would be worse than
repeating one. Selecting the row already reads that title from every playlist —
`visibleChannels(groupTitle:)` was always cross-playlist — so only the column
had to change.

A merged row uses `allPlaylistsGroupId` instead of a playlist id. Nothing is
stored under that id: hiding, favouriting and moving a merged row expand it to
the playlists that actually carry the title (`_groupCarriers`), or the row would
hide on one provider and come straight back from the other. A title only one
playlist has keeps that playlist's own row, so unique categories and their
preferences are untouched, and a single-playlist account gets its list back
unchanged.

A merged row is hidden only when every copy is hidden, and it reads as
favourited when any copy is. Folders fold a merged column only when every
playlist is organised — a viewer who chose folders for one provider and raw
titles for another asked for exactly that, and the merged list keeps their raw
titles. `LiveCategoryCollection` gained the same scope rule: a merged folder
contains channels from any playlist, a normal folder stays inside its own.

The merge is a switch, not a fact: Settings > Playlists & guide > Merge and
Organize Playlists (`StorageService.get/setMergePlaylists`, **off** by default,
shown only with two or more enabled playlists), and the column cache keys on it
because flipping it changes no catalogue revision. Off is the honest default: a
viewer who never asked for a merged guide should see what each provider
actually carries. The switch lives in `PlaylistManager`
(`liveTvColumnGroups()`), not in the screen, so the source choice is testable.

The first attempt at this merged rows but still produced the mess it was meant
to fix, and the reason is worth keeping: `buildLiveCategoryTree` groups its
input by `playlistId` and builds a tree per playlist, so organised mode gave
each playlist its own `US guide`, its own `Sports` folder and a divider heading
with the playlist's name. Merging identical raw titles never touched that. A
merged column therefore marks *every* row with `allPlaylistsGroupId`
(`mergeCategories(singleColumn: true)`) and the tree builder, seeing one id,
builds one tree: one folder, one guide row, no headings. Selecting any row
still reads channels from every playlist because that id is the sentinel the
getters already understand.

A merged column is always organised, whatever each playlist's own presentation
choice is. It is not any one provider's list, so no single playlist's setting
can describe it, and falling back to raw provider titles whenever one playlist
chose them made "organised" and "merged" mutually exclusive — which is what a
viewer asking for one consolidated list was actually hitting. A catalogue with
no guide categories still gets the provider-aware folders rather than a flat
dump, because `raw` still routes through `_providerCollection`.

Merging exposed a second layer: a provider's own `HOCKEY`, `MOVIES`,
`KID'S CORNER`, `SPECIAL EVENTS` and `USA` are the same content as the curated
folders, but `_collection` only recognised networks, leagues and branded
services, so they stayed at the root and a folded column looked half-done. Those
plain names fold now, into the folder whose own order already lists the label
(`Sports` > `Ice hockey`, `Entertainment` > `Movies`), rather than nesting a
`Movies` collection inside a `Movies` folder.

For the genuinely provider-specific leftovers (`GTA 6 Live Streams`, a
provider's one-off event category) there is a viewer's answer instead of a
longer rule list: hold a category and choose **File under…**
(`PlaylistManager.setCategoryFolder`). Choices are keyed by
`categoryFolderKey(title)` — the classifier's own normalisation, so `🏒 Hockey`
and `HOCKEY` are one choice — and stored device-wide, because a folded category
is a property of the label and a merged column has no single playlist to hang
it on. The tree builder applies a choice before any rule: the viewer's answer
is the more specific one. Destinations are StreamSports' root folders; a path
with `/` in it nests.

Guide regions are folded to one name with the same merge on: `TV Guide (US)`
and `TV Guide (USA)` are the same guide, so they become one `US guide` row
(first copy's spelling). Without that, two providers with different region
spellings kept two nearly identical rows. Only guide categories are folded —
any other title that differs visibly stays its own row. "Move to Top" on a merged
row sends a big negative delta (the session clamps it: that is the documented
"move to top"), since a merged row has no single-playlist `shown` list and
`-0` would have left it put.

Merge keys ignore zero-width/format characters and collapse whitespace
(`mergeKey`): providers pad or BOM-mark titles, and two rows that *look* the
same must merge even when the bytes differ. Anything visible still keeps rows
apart, and `_groupCarriers` uses the same key so hiding a merged row cannot
miss a copy.

The switch added a row above the playlist list, which pushed 'Playlist two'
six pixels below the 540p fold and broke two navigation tests: they called
`ensureVisible` then `tap` with no pump between, so the scroll never advanced
and the tap used stale off-screen coordinates. The tests now settle after the
scroll — the screen layout is legitimate, the test interaction was not.

## Cloud sync (2026-12-04, building)

Sync is specified in `docs/superpowers/specs/2026-12-04-cloud-sync-design.md`: a
Cloudflare Worker with D1 holding one sealed snapshot per household, pairing by a
16-digit single-use link code, three-way merge on the device, a pull at startup and
a debounced push when something changes. Two build notes worth keeping here.

D1 caps a string, `BLOB` or row at 2 MB, and the snapshot cap is 4 MB, so the Worker
stores the ciphertext in 900 KB chunks and reads them back in order. The alternative
was moving blobs to R2, which adds a second binding to every deploy and splits the
write across two systems; chunking keeps one binding, one migration and a CAS that
is still a single `UPDATE ... WHERE version = ?`, and the same five-minute cron that
expires cold syncs also drops orphaned chunks.

The merge reports a conflict whenever both sides changed one value and one had to
win — scalars and group order included, not just the lists. Silently taking the
newer theme or the newer group order is the kind of change nobody notices until it
is wrong, and `SyncMergeResult.conflicts` is what lets the Sync screen say which
setting was settled for the viewer.

The client's wire choices, all in `lib/services/sync_crypto.dart` and
`sync_client.dart`:

- The envelope is `nonce || ciphertext || tag` over gzipped JSON, sent as raw
  bytes rather than the spec's base64. The store transports octets unchanged, so
  base64 would cost a quarter of the 4 MB cap to encode nothing. Inflating is
  capped separately, because a few compressed kilobytes can claim gigabytes.
- The write token is hex, not base64url: the store requires 32 characters and a
  raw 16-byte value in base64url is 22. Changing the encoding to fit a validator
  is cheaper than loosening the validator.
- The 16-digit link code is both the address and the material: HKDF over the
  digits gives the link slot and the sealing key, so the typing TV needs nothing
  else and a wrong code cannot open another code's slot. The code is gone after
  one fetch, which is the whole security model — there is no second reader.
- A `412` re-reads and re-merges *against the base this device last agreed with*,
  not against the snapshot it just failed to replace. Our own edits are still in
  the local snapshot, so the retry keeps both sides' changes; rebasing instead
  would treat our unpublished edits as already agreed and drop them.
- Every stopping state is an enum with its own sentence (`SyncFailure`), because
  "sync failed" on a TV gives the viewer nothing to do.

Cloud sync wiring (`CloudSyncService`, 2026-12-04):

- The fingerprint compares preferences against `applied` — what the last round
  believed they held — not against the base. The base can legitimately differ
  from the preferences (deferred keys merged but not yet applied); comparing
  against it would mistake every held value for a local edit and push the old
  value back over the household. A first-sync device stamps its factory
  defaults 0 ("age unknown") for the same reason: joining must adopt the
  household's theme, not outrank it with a newer stamp on a value nobody
  chose. The service test that seeds a household theme and watches a new TV
  take it is the regression test for both halves.
- Deferred keys are never *detected* differently from live ones — a settings
  change in-session still uploads — they are only *applied* differently. The
  write path is one `replaceRawPreferences` filtered by `syncAppliesLive`.
- Flush hooks ride the existing seams: the app observer for backgrounding and
  a `NavigatorObserver` for route pops (player, Settings), not per-screen
  edits. A flush whose fingerprint matches the base costs no request.
- Nothing is user-visible yet: unlinked TVs (no secret, no server address)
  skip every round, so this ships dormant behind the Sync screen step.

Phone-assisted pairing (2026-12-04, Worker-hosted pages):

- Secrets travel in URL fragments, never query strings: browsers do not send
  the fragment, so the 16 digits and the pickup id never reach Worker logs,
  access logs or history-as-secret. The copy page never transmits anything —
  view-source shows no per-household data — and the paste page only ever PUTs
  the validated id plus the typed digits to the pickup endpoint.
- The pickup table is separate from the link table on purpose: a 5-minute
  TTL and a bare-digits body versus 10 minutes and a sealed envelope. Sharing
  one table would join the expiry sweep and the body validation of two things
  with different lifetimes, and the API's 400-vs-413 shapes differ too.
- TV 2 reuses `_join` verbatim after collecting digits: the poll only fills
  the code field and calls the existing method, so there is one join path to
  keep correct and the pickup's three empty states (not yet sent, expired,
  already collected) all read as "nothing arrived yet" until the deadline.
- The TV's 5-minute countdown starts at QR generation while the row TTL runs
  from the phone's submit, so the poll loop gets a minute of grace past the
  displayed expiry to absorb skew — and no timer survives the screen (dispose,
  success, deadline, Cancel, Stop/Reset all stop it).

Phone-pairing security review (2026-12-04, manual — the `security-review`
skill is not installed in this environment, so this is the recorded review):

- Copy page makes zero requests (verified: no `fetch(` in the file, empty
  network log in a real browser with a fragment set). Digits render only
  after a `^\d{16}$` check; everything is `textContent`, no `innerHTML`.
- Paste page PUTs only `origin + '/api/pickup/' + encodeURIComponent(id)`
  with a validated id and validated digits; the fragment never goes on the
  wire, into an image, or anywhere else. Server re-validates (400/413).
- Stuffing a guessed pickup id parks at most an attacker's own link code:
  joining still needs the victim's screen (bearer model unchanged), the code
  is single-use with a 5-minute row and 10-minute link TTL, and a wrong
  guess surfaces visibly on the TV that tried to join.
- All D1 access is parameterized binds; pickup ids pass `ID_RE`; bodies are
  capped (64 bytes); all new responses are `no-store`; the shared per-IP
  rate bucket covers the API (static pages bypass it — no DB cost).
- Cron sweeps expired pickup rows alongside link rows; a TV polls at most
  ~120 cheap GETs per session, inside the hourly budget.

## The recovery code needed a page, not a QR of itself

The recovery code's QR encoded the 26 Crockford characters as plain text. That
looks like a handoff and is not one: a phone camera shows a text blob with
nothing to tap, no copy button and no way to send it on, so pairing with the
recovery code meant reading 26 characters off a TV across the room. The join
field was worse — `TextInputType.number` with a digits-only formatter, so the
one code that survives every TV being replaced could not even be typed on the
TV that needed it.

Three changes, one per break in that chain:

- The QR now carries `<server>/pair/recover#<code>` and the Worker serves that
  page. Scanning it opens the code big, with a Copy button; the fragment still
  never reaches the server, as with the copy and paste pages.
- Join accepts either code: 16 digits is tried first (it is the common case and
  costs one HKDF), then `SyncKeys.fromRecoveryCode`. The field is
  `TextInputType.text` with an alphanumeric + URL-character allowlist, because
  every phone path ends in a paste that may carry a whole URL.
- `SyncLink.fromCode` and the paste page both pull the first 16-digit run
  bounded by non-digits out of whatever was pasted — the `.../pair/copy#...`
  URL, grouped digits, or OCR text with words around it. A 17-digit run is
  still refused, so a mistyped code cannot address a neighbouring slot.

Android needed the copy fallback rewritten too: `document.execCommand('copy')`
on a `<div>` selection is refused in Chrome and WebViews on Android, which is
why "Copy" appeared to do nothing on a real phone. Both pages now copy from a
temporary textarea, which is the path that works there.

A recovery code that no sync answers is refused before anything is written. It
derives a valid id and a valid key from any 26 Crockford characters, so without
that check a typo would silently create an empty household under an id the
other TVs will never reach — the failure would surface later as "my other TV
joined nothing" instead of "that code is wrong".

Retiring the default sync host left a trap: a TV that pressed Save while
`streamsports-sync.mattmasters.workers.dev` was the default stored that URL
verbatim, and a stored value beats the default forever. Those TVs would keep
polling a host that no longer resolves with no symptom except "sync stopped
working". `AppConstants.retiredSyncServers` lists hosts that are gone, and
`StorageService.getSyncServer()` reads one as unset, so the TV follows the new
default — including the Sync address field, which is filled from the same
getter. A host the viewer typed on purpose is untouched.

With both teams of a fixture mapped to their own feed, the sports board used
to play the home side's channel on a tap - a choice the viewer never made and
could not see. Opening the game now asks once ("Which feed?") and the answer is
kept for the session, not written as a game pick: a pick outranks team feeds
everywhere `channelIdFor` is read, so saving one there would freeze the fixture
against a later re-mapping and against the in-play feed swap the design has
planned. Holding OK on the card lists both mapped feeds from the same rows, so
the choice can be changed there - it falls back to the card's own rows while the
fixture stays unscored, which is why the picker no longer waits for a pass that
will not run. One mapped side, a channel carrying both sides, or an explicit
pick still opens without a question.

Before the answer, the card and the hero showed the home team's feed as if it
were the choice, which is the same misreading the dialog exists to prevent.
Neither names a channel now: both read "Two feeds · Choose" until the viewer
answers. `_displayedMatch` also returns the session's feed choice whether or
not it is playing, because the branch under it named the home mapping, which is
the wrong channel for a game playing the away feed.

Phase 3's swap is a labelled row under the scores panel's cards, not another
focus target. That panel's D-pad already means Left/Right walks games, Up/Down
changes scope and OK tunes the focused game; a second focus group inside it
would have to steal one of those keys, and on a remote a stolen arrow is worse
than a slightly unusual OK. So the row names both feeds and marks the one on
screen, and OK on the game already playing switches it to the other feed
instead of re-matching. The "OK switches" hint only shows while that card has
focus, and a touch or mouse viewer can tap the other chip. The swap is
session-only and lives in the player: no `pickForGame`, so leaving playback,
zapping away or a restart all forget it, and a saved game pick still wins over
the feeds and hides the row.

The Team mapping exercise proposes the teams that play, not the league's
roster: it asks the scores service for four fixture cards at once (yesterday,
today, and the next two days), reads yesterday's for its still-running games
only so an overnight fixture does not lose its teams when the day rolls over,
and takes the first of the remaining days that has any fixture. Four reads in
parallel rather than in sequence, because one slow provider otherwise held the
screen for four round trips before a row appeared. It lists the teams on those
games plus any saved mapping, so a review never hides one. Three days is the
compromise between "today only", which leaves an empty screen on a quiet
Tuesday, and a week out, which costs seven feed reads. With no fixture found at
all the whole roster shows as before, because an empty exercise is worse than a
long one. Apply all writes only the rows on screen, so a narrowed list cannot
quietly map teams the viewer never reviewed.

Opening a league also owns a token. The four fixture reads made a load long
enough to walk away from, and Back stays usable while it runs, so a late answer
from the league just closed could otherwise paint its teams under the next
league's title — and Apply writes `_league`'s id, so those rows would be saved
as `<new league>:<team from the old one>`. Leaving bumps the token, and a load
that finds it changed drops its answer instead of setting state.

Per-playlist "Update content every" now runs, and covers M3U. The setting
existed for catalogue playlists and `PlaylistSession.needsFullSync` read it, but
nothing ever called that: its comment credits main.dart's bootstrap, and
main.dart never asked. So an Xtream playlist could sit stale forever and the
"Update content now?" prompt screen was unreachable code. The schedule now runs
at launch for every playlist type. M3U is included because its content is one
flat file: a successful re-fetch is the whole update, so `loadFromUrl` records
the same per-playlist timestamp the catalogue sync already used, and no new
machinery is needed. Silent rather than prompted - a prompt is a decision at
every launch, and picking the interval is that decision made once. Sequential,
not concurrent: several playlists fetching at once turns a quiet launch into a
burst a provider can rate-limit, and the last one finishes no sooner. A failure
leaves the timestamp alone so the next launch retries. The global "Update
playlists at startup" switch won over the schedule while it existed, since
re-fetching everything is a strictly larger action; it became a per-playlist
switch later - see below.

Intervals are hours now, not days, and a fresh playlist defaults to
twelve. A day is too coarse for a provider that rolls its categories over
during the day, and every launch is too often for one that barely changes:
six and twelve hours are the middle ground, and the old day options keep
their meaning as 24, 72, 168, 240 and 336 hours. The field is stored as
`syncFrequencyHours`, with `_syncFrequencyHours` converting the old
`syncFrequencyDays` key on read, so no existing playlist silently changes
cadence. The one global pref stays in days because only the migration to a
multi-playlist install reads it. The dropdown clamps a value it cannot
show instead of asserting, and the legacy stored value it might meet is
now simply not one of its choices.


Playlists are also checked cheaply between downloads now. The interval alone
leaves a real gap: a playlist synced at 06:00 on a twelve-hour schedule does
not see the provider's game-day channels, which appear inside an existing
category at 09:00, until the afternoon. The probe asks the cheapest question a
transport allows, and only a changed answer turns into the same silent
download. For an M3U file that question is a HEAD: Content-Length and
Last-Modified move when a channel is added, which is exactly the case worth
catching, and the request carries no body. A panel that sends no validators
returns nothing, and then the configured interval is back to being the only
trigger rather than the probe polling blindly. Catalogue playlists are
deliberately left on the interval: `get_live_categories` does not move when a
stream is added inside an existing category, and the only call that sees it is
`get_live_streams`, which is the download itself. The probe runs every twenty
minutes while the app is resumed, once at launch and on resume, and skips a
playlist the schedule is about to download anyway. The new signature is stored
before the download starts, so a provider that fails is not retried every
twenty minutes, and the first probe on an install from before this existed
records what is already there instead of downloading it twice.


"Update at startup" is per playlist now, and the device-wide switch is gone.
It was one answer for every provider, and the viewer with one small Xtream
playlist next to a 20,000-channel dump wants it for exactly one of them. A
launch refresh is still the channel list only - what that switch always did -
while the interval refresh is the one that may walk a whole catalogue; a
playlist that has both re-fetches its channels at every start and still runs
its own interval when that comes due. The legacy key survives for one
migration, which hands its value to the playlists that existed at upgrade and
then sets a marker so a playlist added later starts off: that answer was given
about those playlists, not about one the viewer had not added yet. The phone
pairing page loses the row along with the switch, since it has no per-playlist
form to offer.


The probe runs after a launch refresh, and each refresh records the
fingerprint of what it fetched. Both are the same bug seen from two sides: the
first version fired the probe alongside the schedule, so a playlist that had
just downloaded was compared against its pre-download fingerprint and fetched a
second time seconds later. Measured on the emulator against a local M3U with two
playlists: two downloads at launch before, one after, with a HEAD-only check for
the playlist that was not due.



The catalogue probe asks one category, not the whole list

The twenty-minute check had nothing to ask an Xtream panel: no file validators,
and `get_live_categories` does not move when a stream appears inside an existing
category. `PlaylistSession.probeLiveCategory` asks the smallest question that
does see it - `get_live_streams?category_id=` for a single category - and merges
that category from the answer already in hand, so a channel the provider adds
during the day costs one category's worth of XML rather than the whole channel
list. Channels from other categories are left untouched, the group keeps its
place in the list, and favourites and EPG overrides are stamped exactly as a
full install stamps them.

One category per check, rotating, keeps the cost bounded and gives every
category a turn: the cursor and a signature per category live beside each other
in `xtream_live_probe_<playlistId>`. The signature is a count plus a hash of
each channel's raw id and name, so a rename counts as a change while the panel's
listing order does not. A category list that itself moved - a category added,
removed or renamed - is reported separately and the caller fetches the live list
the ordinary way, because a category the app does not have cannot be merged into
channels it does not hold. It goes through the same `lastContentCheck` gate as
the M3U probe, so resuming ten times in five minutes is still one request.

The honest limit is coverage time, not cost: a panel with forty categories gets
one checked every twenty minutes, so the last category in the rotation can be
half a day behind. That is the trade for never downloading a list to find out it
did not change. If a device pass shows the delay matters, the fix is a budget of
two or three categories per check rather than a shorter interval, which would
multiply every panel request instead of spreading it.


The interval schedule gets a tick, because a phone never restarts

`refreshStalePlaylists` is called once, from the splash sequence, so "Update
content every" really meant "next time you start the app". On a TV box that is
fine - it gets switched off - and on a phone it is the difference between a
twelve-hour setting and a four-day one. `main.dart` now runs a thirty-minute
timer while the app is resumed, and `PlaylistManager.refreshLiveChannelsIfDue`
fetches the channel list of each playlist whose own interval has passed.

Three rules keep the tick harmless. It never walks a movie or series catalogue:
that stays with the launch pass, because `runFullCatalogSync` marks the session
as the foreground one and paints the "Updating content" screen. It keeps its own
timestamp (`nox_last_live_refresh_<id>`) instead of the full-sync one, so a
channel refresh cannot postpone the catalogue walk the same interval schedules -
the launch pass stamps both, so it still answers the tick. And it does not run
while a stream is playing: an account's connection allowance is shared with the
download, and a channel list is not worth dropping a picture for. Coming back
from the background checks as well, which is when a phone that sat in a pocket
overnight is most likely to be overdue.

## Sports configuration from Settings

Sports config lived only in the hub: leagues, My Teams and team mapping are
routes pushed from a 5,600-line screen, and scores, odds and card size are
switches in its own sheets. Someone setting the app up from Settings never
saw them, and there was no way to say "I don't use Sports".

Settings now has one Sports card opening one screen: the hub switch, links to
the three existing lists, and real switches for scores, My Teams scores,
betting lines and card size. It is a second door, not a move - every row
writes the storage key the hub writes, and the hub's own sheets stay where
they are. Duplicating simple switches is cheaper and safer than pulling
configuration out of a screen that is heavily tested around its sheets.

`hideSports` follows `hideMultiview`: one pref in `AppPreferences`, read by
the TV rail and the phone tab bar, and one guard in `TvHomeScreen._openSports`
closes every other route into the hub. It is hidden, not disabled. Nothing
stops fetching and no sports data is dropped, so turning it back on restores
the same board; the switch's subtitle says so, because "off" in an IPTV app
could easily mean "stop spending my provider connections".

The hub reads the display prefs in `initState`, and Settings can open over
it on a phone, so `didPopNext` re-reads them and pops the hub if it was
turned off underneath. That hook already existed for the debounced silent
reload; the re-read is a comparison of four values, so a routine Back costs
no rebuild. App resume re-reads them too: Settings from phone and a sync
from another TV both change the same keys while the hub is backgrounded and
no route pops, so without it the hub kept showing scores the phone had
hidden until the app restarted.

The Teams row in that card opens the hub's own favourites view rather than a
league's standings. A settings row should land on the screen that performs the
action it names: "Favorite teams & athletes" carries an Add favorite button
that walks sport, then league, then team, while a standings table hides the
same action in a star at the far end of every row - on a TV that star sits
off-screen until the row is focused and scrolled. Starring from a table still
works and is still what the hub's tables do; the settings door simply should
not be the one place where following requires knowing that.

## Black screen is not "working": a feed that never draws a frame

Strong-style panels sell channels whose playlist entry is real and whose player
reaches READY while nothing is ever drawn — an audio-only stub, or a video track
whose decoder outputs no frame. Every existing signal says "fine": no error, no
stall, the clock moves, the buffering counter stays at zero. The viewer sees
black and the app has nothing to react to.

`PictureWatchdog` (`lib/services/picture_watchdog.dart`) turns the decoder's own
evidence into a verdict. The native health payload now carries `hasVideo`,
`videoWidth`/`videoHeight` and `videoFrames` (rendered output buffers, from
`getVideoDecoderCounters()`), which the Flutter value object never had. A stream
that has been *playing* for ten seconds with no video format, or with zero
rendered frames, is a dead feed: `StreamPhase.noPicture` shows "No picture from
this feed" with Retry and Switch channel, and — when the channel-links
automatic failover is on — the player walks to the linked backup, exactly as it
does for repeated stalls, with the notice saying why. Ten seconds is a slow
first keyframe with room to spare, and only the playing phase is judged:
buffering, connecting and paused have their own reasons already.

The limit is deliberate and stated in the class: a provider that sends a real
black (or "no signal") video loop renders frames like any other stream, and no
counter can tell that from a dark scene. Only pixel inspection of the decoder
output could, and this player draws into a Flutter texture that exposes none.
When no native sample has arrived yet the watchdog assumes the picture is
there — a feed is called dead on positive proof, never on a missing answer.

## The dead feed that renders frames

That limit is not academic. On an onn. 4K Pro the MLS Direct Kick placeholders
decoded 1920x1080 at 30 fps the whole time they drew nothing, so
`renderedOutputBufferCount` climbed normally and the picture check was right to
stay quiet (measured with the `IPTVPlayback` log described lower down). What
those feeds never do is make a sound, so the second piece of evidence is the
PCM the audio sink is fed, measured by `AudioLevelMeter`
(`third_party/video_player_android/.../AudioLevelMeter.java`): a passthrough
`BaseAudioProcessor` that copies every buffer unchanged and only reads a
duplicate for its peak. `playbackHealth()` gains `hasAudio`, `audioPcm`,
`audioSilentMs` and `audioPeak`.

`silentTooLong` in `lib/services/playback_health.dart` turns that into a
verdict under the same master switch: a stream that has been playing with
nothing above -45 dBFS for `kSilenceGrace` (ten seconds) becomes `noPicture`
with `noSound: true`, so the card says "No sound from this feed" and the info panel says "No sound" — the fault that was
actually found, not the one the phase is named after. Sound is judged only when
PCM was measured: a passthrough bitstream (AC3, E-AC3) never reaches an audio
processor and a stream with no audio track sends no buffers, so both report
`audioSilentMs: -1` and such a feed is never called silent. Silence counts
from the first measured sample, not from boot.

One grace, one clock. The first version asked "is it quiet right now?" with a
two-second floor and then started a ten-second watchdog, which put the card at
about twelve seconds. The meter's `audioSilentMs` already is the clock — time
since the last sample above the floor — so the rule is now a single comparison
against `kSilenceGrace`, pinned by `test/audio_silence_test.dart` on both sides
of the boundary (9999 ms no, 10000 ms yes).

A dead feed is not a dead end on the sports hub either: the hub records the
ranked feeds for the game it started (`SportsFeedQueue`) and `PlaybackService`
appends them after the configured backup (channel link, then another
playlist's copy) when it looks for a target. A hub feed with no backup
configured therefore moves to the next recommended feed for that game instead
of stopping on the card, and the queue is only ever consulted for a channel
that is itself in it, so a Live TV channel is never retuned into a sports
feed.

Sound rather than pixels because of tunneling: on that box the decoder runs
with `android._tunneled=1`, frames going straight to the TV's pipeline, so the
app never holds a frame it could inspect. Audio still passes through
ExoPlayer's sink before it is tunneled, which makes it the one place the
difference is visible without giving up HDR passthrough or 4K bitstreams.

Ten seconds, the same grace the picture rule uses. Twenty was the first
attempt, on the argument that a real broadcast goes quiet for a moment and a
wrong "no sound" card costs more than ten extra seconds on a placeholder. The
viewer's answer was that ten seconds is already long enough to be sitting in
front of a dead channel, and it is the right call: the placeholder is silent
from its first frame, so nothing is gained by waiting. A quiet passage that
reads as silent is what the master switch is for.

## The music channel that is meant to be blank

That verdict has one honest false positive: a music or radio channel draws
nothing because there was never a picture to draw. Radio feeds in particular
are sold in the same playlist as picture channels, so the same black screen
the watchdog is right to call a dead feed on a sports channel is the correct
output for one.

Two switches sit in Settings > Playback & preferences > Playback. **Report
channels that play nothing** is the master, and it ships off. A check
that calls a working feed dead has no per-channel remedy once the viewer is
looking at the card, so the way out of a bad verdict is to stop the verdict,
and that has to be the state a fresh install can reach without knowing the
feature exists. **Treat music channels as playing** only means anything while
the master is on: the exemption is a claim about the viewer's own playlist,
because a provider that serves a blank stub on a channel labelled "Music" is
still serving nothing.

When it is on, a channel whose name, category, or provider name (kept across a
rename) contains *music*, *radio*, *hits*, or a standalone *FM* is exempt. The
rule is `isMusicOrRadioChannel` in `lib/utils/music_channels.dart`, a pure
label test with no opinion about the stream: the labels are the only evidence
that a feed was sold as audio. `PlaybackService` sets
`PlaybackHealthMonitor.pictureExempt` before attaching each controller, so the
watchdog is held back rather than overridden after the fact, and the channel
stays in `StreamPhase.playing` with no card and no failover. Flipping the
switch calls `refreshNoPictureSettings`, so a feed already playing is
re-judged immediately instead of on the next channel change — an escape hatch
that only works after a channel change is not one. The master switch clears the
watchdog as it turns off, so a card already on screen goes away on the spot.

The limit: a music channel with an ordinary name that is genuinely dead stays
undetected while the switch is on, and a picture channel named "Radio
Something" is exempted while it is on. Both are the viewer's own choice, made
in one switch that says which trade it is making.

## Hockey and football guide leagues, minor-league baseball

Five competitions air on North American channels without a usable score feed:
the WHL, the ECHL, the SPHL, the World Juniors and the IIHF World Championship.
They are guide-only leagues like the AHL, and the vocabulary is what keeps them
apart: before this, every hockey broadcast that reached the guide matcher was
labelled AHL. `additionalGuideCompetition` now reads the competition from the
title and the synopsis, most specific first (World Juniors, then IIHF, then WHL,
ECHL, SPHL), and falls back to the AHL only when nothing names a league. The WHL
is matched by its abbreviation alone: "western" is a film genre the extended
filter rejects by design, so "Western Hockey League" never reaches the matcher,
and adding the full name would have meant loosening that guard for every
programme with "western" in its title.

The CFL is the opposite case: ESPN answers `football/cfl` and returns nothing,
so it stays guide-only too. Olympic hockey *is* on ESPN
(`hockey/olympics-mens-ice-hockey`, `hockey/olympics-womens-ice-hockey`) but has
no fixtures outside an Olympic February, so both are score leagues that are off
by default — a viewer adds them for the tournament and they cost nothing the
rest of the time. USL League One is a normal ESPN score league and stays on,
because it runs every year.

The four affiliated minor-league levels read the MLB StatsAPI at
`statsapi.mlb.com/api/v1/`. They are one scoreboard feed with the Australian
league rather than two: a feed is identified by its source and by its one
host and path, and both ask `/api/v1/schedule`. Splitting them would have meant
two catalogue entries for one endpoint, so the competition carries the
difference instead — `kStatsApiScopes` names each level's sport id, its leagues
and whether it publishes a season or a day, and `ScoreboardFeed.windowFor`
reads the cache window from it. The ABL therefore still costs one request per
season and a level costs one per day.

A level's table needs every league of the level in one request
(`leagueId=112,117` for Triple-A): asking by `sportId` alone answers with no
records at all. Divisions arrive as separate record groups, so each becomes its
own table, named by the division and falling back to the league name where a
league has one division. The team filter is the scope's, not a hard-coded
league id: a row from another league, a TBD start or a postponed game is
dropped rather than shown as a fixture. All four levels are off by default with
the other regional feeds, so nothing is requested until a viewer enables them.

## Two bugs in 0.2.181

The High-A team panel was empty because the picker builds its list from the
league table, and one High-A league publishes a table with no division at all:
the Northwest League is a single table, so its rows carry `leagueRank` and
`leagueGamesBack` and no `divisionRank` or `divisionGamesBack`. The row builder
required the division columns, threw on the first row, and the panel fell
through to a team directory that only ESPN answered, so it showed nothing. A row
now falls back to the league column when the division column is absent, and the
picker's directory fallback reads `/api/v1/teams?sportId=` for these levels:
that answers with all 30 clubs of every level whatever shape its table takes.

The WHL, ECHL, SPHL, World Juniors, IIHF Worlds and CFL appeared in Matt's list
without him adding them. `savedSportsLeagues` appends every league in
`kAutomaticSportsLeagues` so a guide-only sport always has a card, and the new
competitions were in that list, so an existing install gained them on update. A
guide league added now declares `enabledByDefault: false`, and the automatic
append honours it: a league joins the list on its own only when it is on by
default or the viewer selected it. The guide leagues that shipped earlier keep
joining automatically, and an existing selection is otherwise untouched.

## HockeyTech: ECHL, WHL, AHL and SPHL

These four were guide-only because ESPN answers 400 for `hockey/echl` and
`hockey/whl`. They publish their own games through HockeyTech (LeagueStat), the
platform behind their own sites, so each is a scored league with a scope in
`lib/services/hockeytech.dart`: the client code, the public key its own stat
page loads, and the id prefix. Nothing polls. A month of fixtures is one
request, cached for the month; the table is one request, cached for 30 minutes;
the team panel reads the season's club list once and caches it for six hours.

- AHL `ahl` (key 50c2cd9b5e18e390), WHL `whl` (f1aa699db3d81487), ECHL `echl`
  (2c2b89ea7345cae8) and SPHL `sphl` (8fa10d218c49ec96). The keys were read from
  each league's own stat page, not guessed.
- Their ids stay `guide.ahl`, `guide.whl`, `guide.echl` and `guide.sphl`, so a
  saved selection still matches. The AHL still ships on; the other three stay
  off until a viewer adds them.
- Every kickoff carries the venue's own UTC offset, so a game is stored in UTC.
  A stamp with no offset is dropped rather than guessed.
- Published state: 1 not started, 2 in progress, 3 or 4 finished. The venue is
  kept on the fixture.
- A guide title for these leagues is still a guide card, but it keeps the
  competition's id, so its coverage attaches to the real fixtures.

## Why the four hockey leagues were missing from Add team

0.2.183 gave the ECHL, WHL, AHL and SPHL real fixtures, but the Add team picker
did not list them. The picker, and Standings with it, does not read the league
catalogue directly: it reads `sportsStandingsLeagues` in
`lib/utils/sports_presentation.dart`, which keeps a competition only when its
source is in a hard-coded list of providers that publish a table or a team
list. HockeyTech was not in that list, so all four were dropped before the
picker saw them, whatever the catalogue said. The list now names HockeyTech, and
one test pins the wider promise: every competition with a scoreboard and two
sides is in the picker, so a league that can be watched can also be followed.

## Why these four leagues have no rules of their own

Two rules were tried for them and both are gone, so the record is here.

0.2.184 made a followed club put its league on the shelf. 0.2.185 then made the
league switch win over that club, with the leagues the viewer turned off kept in
a preference of their own (`vesper_sports_off_leagues`), a `Remove league`
command that also unfollowed every club, and a Teams tab that hid those clubs.
Every part of that was a rule the NHL does not have, and it made the switch read
as broken when a club put the league back. Removing one rule left the other in
place; removing both was the only stable end state.

These leagues now use the same three things as every other competition and
nothing else: the shown-league list from the League manager, a followed-team
list shared by all sports, and the feeds. A league that is on shows its card and
its games; a followed club is a My Teams favourite in whatever league it plays;
a league that is off is off for everyone, whoever is followed in it. The app
never turns a league on or off because of a club, and there is no per-league
state beyond the league list. `test/sports_league_parity_test.dart` runs the
same steps for the NHL and for the ECHL and expects the same answers, so a rule
added for one of these leagues has to be added for all of them.

## Following one club, not the league

A followed club had no games to appear in on Sports. Events loads the leagues
in the shown list, and My Teams reads the games that were loaded, so a club in a
league that is not in that list had nothing behind it. The default leagues hid
this: the NHL and the others are always on, so a followed club seemed to work,
while a followed ECHL or WHL club never had a feed to arrive in.

Two places now read `_followedFeeds`, the leagues of the followed clubs. In
`lib/screens/sports_screen.dart`, `_eventFeedsForScope` adds them to the feeds
that are requested, and `_withGuideGames` keeps a game whose league is not shown
only when `_follows.involves` says a followed club plays in it. The league stays
off: its card, its other games and its row in the League manager do not change,
and nothing new is stored. The club list and the league list stay separate
preferences, and neither writes the other.

`test/sports_league_parity_test.dart` runs the case for the NHL and for the
ECHL and checks both halves: the followed club's game is on the board as a My
Teams fixture, and the other club of that league is not.

## A device name stays sealed (2026-12-14)

The slot list was the only readable part of the store: a hash and a time, and
nothing that says which device is which. A name like "Office TV" would have
been the first thing in that table worth reading, and which room each device
sits in is exactly what a household would rather not hand over. So the name is
sealed on the device — `SyncSlotName`, AES-256-GCM under the same household key
as the snapshot — and the store keeps bytes it cannot open.
`PUT /api/sync/<id>/device` writes it onto the caller's own slot only, and
`GET /api/sync/<id>/devices` returns it as `name`.

The plain text inside carries the slot prefix, so a blob moved onto another row
opens into nothing: the reader compares the prefix with the row it came from. A
name that does not open reads as absent and the row falls back to the slot, so
an old client, a damaged blob or a reset key never breaks the list.

Names sit beside the slot rather than inside the snapshot because a rename in
the snapshot would upload the whole payload, bump the version and make every
other device pull it. A slot name is one small request.

Each device names itself from `DeviceTypeService.transferName()` — Android's own
device name, else manufacturer and model, capped at 40 characters — and keeps
its own copy in `vesper_sync_device_name` so a rejoin publishes it again. The
pencil on this device's row writes a typed name over it. Every other row is
read-only: its owner is the only writer, so the last write wins and there is no
merge rule to get wrong.

A typed name is locked. Any device on the sync can name any row, because the
person holding the living-room remote is usually not standing at the device
that needs the name. That name then has to outrank the name the device reports
about itself: otherwise the next round from the office TV would put "Mi Box S"
back over "Office TV" and the rename would look broken. So a name set through
`PUT /api/sync/<id>/device` sets the slot's locked flag, and `X-Sync-Name` on a
round is ignored for a locked slot. Naming the row again replaces it and stays
locked; a lock is never cleared, because there is no way to tell "unlock" apart
from "rename" without a second action on the row.

The lock lives in the slot row the store already keeps, and only a device with
a slot on the sync may name one, so a leaked write token alone cannot rename
anything.

## The sports guide title dictionary builds in one worker (2026-12-16)

The Sports hub's guide scan runs title queries through the optional title
dictionary (`SportsGuideSearchIndex`). On a slow TV with a large guide, that
dictionary build was a major part of the wait: `maintain` called `compute()`
for every 256-title batch, which spawns a new isolate per batch on Android. A
synthetic guide with 100,000 distinct titles spent about 10.9 s on the desktop
benchmark, roughly half of it spawning 391 isolates. The build now uses one
persistent encoding isolate with 1024-title batches, which brings the same
benchmark to about 5.5 s (encoding itself is about 1.9 s). The worker is
released after 30 s idle and recreated on the next build; a worker failure
falls back to local encoding in yielding slices so the optional index can
never block or lose the exact search path.

The wait matters beyond the build itself. Titles that are not yet encoded take
`fallback=1` in the candidate query, so every guide scan during the build
verifies all pending titles through the exact title matcher. Halving the
build shortens that window, and the build is only scheduled after the first
painted frame and after a guide refresh's reload settles, as before.

These numbers are desktop JIT measurements on a synthetic guide, not device
timings.

A profile build on the `vinoteca-test` x86_64 emulator (software GPU) measured
the same path with a synthetic guide of 8,000 channels and 96,000 programmes
(38,408 distinct titles, sports fixture titles repeated heavily) and 40 events.
With the title dictionary cold, the guide scan took 33.6 s: channel index
0.2 s, guide snapshot sync 7.0 s (6.4 s of it `sportsGuideSlice`), and
matching 26.4 s. The dictionary build took 21.9 s in the background; the first
title query took 8.5 s while its titles were pending and the second took 1.7 s
once indexed. Discovery ran beside these and finished at 14.9 s, with a second
5.3 s slice read and 2.2 s in `guideEvents`. With the dictionary warm, the
same scan took 10.5 s: snapshot sync 1.7 s (1.0 s slice), title query 1.3 s,
matching worker call 5.9 s, discovery 4.6 s. The setup that seeded the 96,000
rows took about 30 s before the scan and is not included. This is an emulator
run with a synthetic guide, not a physical TV measurement.

## Large playlists and guides load without a parser rewrite (2026-12-16)

A benchmark on synthetic large inputs (50,000-channel M3U, 168,000-programme
XMLTV, 39,000 rows inside the guide window) showed the existing loaders already
streamed, used background isolates and cached results. The cost was in three
places: the `xml` package event pipeline allocated an object for every XML
token, M3U attribute parsing ran a RegExp on every EXTINF line, and SQLite
committed every 1,000 rows with the default journal settings.

The XMLTV parser now uses a small hand-written streaming scanner that keeps the
same retention, channel-name, now-playing and error rules. M3U attributes are
scanned manually with the same `key="value"` rules. `EpgDatabase` opens in WAL
mode with `synchronous = NORMAL`, and the parser hands over 5,000-row batches.
Xtream list calls decode JSON and build channels in one background worker
instead of passing the decoded list back to the UI isolate and into a second
worker; that cut the live-list UI pause from roughly 20-50 ms to 7-11 ms on the
desktop benchmark.

On the same synthetic files, the full XMLTV refresh fell from about 3.9 s to
1.3 s, and the M3U load from about 750 ms to 230 ms. A Rust parser core was
measured separately and was faster, but after these Dart fixes it would save
only a few hundred milliseconds on a full refresh while adding FFI and native
build complexity, so it was not adopted. These are desktop JIT numbers; phone
release timings were not measured.

## Old devices and backup restores cannot overwrite the household (2026-12-16)

Adding a TV mid-session used to write the merged playlists and settings into
storage while the running services still held the joining TV's old values.
Those services could save the old values back, and the next sync pushed them as
fresh edits over the household. Joining now applies only live keys and leaves
playlists and settings for the next launch, so the old in-memory values match
what the cursor recorded and are not pushed.

A backup restore on a linked TV had the opposite problem: a restored copy that
matched the old agreed values looked unchanged and was reverted by the next
pull, while a differing copy looked like a local edit and could replace the
household. Restore now asks first: stop sync and restore only this TV, or
restore and replace the household. The replace path uploads the restored
snapshot as the newest state instead of merging it. Device transfer uses the
same replace path.

A key missing from an old device's cursor is now stamped 0 (age unknown), so a
stale local value cannot outrank the household just because that TV has it now.

The store now refuses snapshot writes and deletes from clients that do not send
`X-Sync-Protocol: 2`. Older builds can still read the household and free their
own device slot, but their writes get `426` with `X-Sync-Error: upgrade`. This
keeps an un-updated TV from overwriting newer settings with the old merge and
restore bugs; it can be updated later without risking the household.

## Household sync stays live and cheap while TVs run (2026-12-16)

The 60-second tick used to stop as soon as local content matched the cursor, so
a running TV never checked the store. A TV already showing the guide kept its
old favorites and settings until the next launch or a local edit. An idle tick
now asks with `If-None-Match` and the stored version: `304` costs no body and no
local cursor write, while a newer store snapshot is merged through the same
round and only its live keys are applied. Deferred keys still reach storage at
the next launch. An idle pull passes `allowCreate: false`, so a missing sync
cannot be turned into a new empty household from the timer.

The worker used to write D1 on every GET because `enroll` always refreshed the
slot's `seen` timestamp and set `dirty` before the `304` check. Routine GETs and
`304` responses are now read-only; only a new device, a changed name, a pruned
slot, or the once-a-day expiry check-in writes. The store now creates a snapshot
with the sync row and all chunk rows in one D1 batch. Before, a failed chunk write
left a version-1 row with no chunks: reads answered `404`, while a retry with
`If-Match: 0` got `412` forever. One transaction rolls both back, so the retry
can create cleanly.

A startup sync timeout used to return from the splash while the round kept
running. A late response could still write preferences and the cursor under the
services that had just started. The deadline now passes through the round: it is
checked after the network call and before any local write, `replaceRawPreferences`
returns `false` when the deadline already passed, and the cursor is only stored
after a completed apply. Once a preference write starts it finishes, so a timeout
cannot split one configuration across old and new values. A `304` also skips
cursor persistence now, so a quiet run does not rewrite preferences every minute.

## Household playlists arrive without a restart (2026-12-16)

Adding a playlist on one TV did not show up on another running TV. Two causes
stacked up. First, the Sync screen's Check now called `flush()`, which skips
the network when this TV has no local edit of its own; a TV whose content
already matched its cursor never asked the store, so it could not pull the new
playlist. Second, even a pull that did reach the store merged the playlist into
the cursor and held it as a deferred key until the next launch, and the screen
still said it matched the household.

Check now now runs an idle pull that always asks the store (conditional on the
cursor version) and merges both directions. Playlists are written and the
playlist sessions are reloaded as soon as nothing is playing and no playlist
operation is in flight, including on join and on an idle tick; a list written
this way is also applied from the cursor when offline. While a stream plays the
list waits and is applied by the next tick, player-exit flush or launch, so a
playing stream is never swapped underneath.

## Household settings and sports picks arrive without a restart (2026-12-16)

Settings and sports picks used to wait for the next launch even though an
active TV now pulled them. They now follow the same rule as playlists: when
nothing is playing and the playlist manager is idle, a round writes them and
reloads what owns them. `AppPreferences.reloadFromStorage()` re-reads every
stored setting and notifies the UI; main also refreshes the resume pill and
playback buffer preset. Sports writes bump `SportsService.preferencesRevision`,
and the Sports hub and player scores panel re-read picks, followed teams and
leagues, filters, scores/odds switches, card size and preferred playlist. While
a stream runs, settings and sports picks stay held in the cursor and are applied
by the next tick, flush or launch that finds the TV idle. The offline pending
apply now covers all three held groups and never overwrites a local edit made
while they waited.

## Favorite leagues merge as a set across TVs (2026-12-16)

A league removed on one TV could still show on the other TV, even after Check
now. The favorite-league list (`vesper_sports_leagues`) and the related guide
list (`sports_hidden_guide_leagues`, `vesper_sports_added_leagues`) fell
through to the scalar merge: when both TVs had changed the list, the newer
stamp won the whole list, so one TV's removal and the other TV's addition could
not both survive. They are shown-league sets now: once both TVs have agreed a
base, the three-way set merge keeps a removal on either side, keeps untouched
entries in their base order, and adds entries from both sides. A TV joining
with no base takes the household's list whole, because a fresh install seeds
its own default league list and merging that in would add every league back.

## Team favorites added on a running TV reach the store (2026-12-16)

My Teams (`vesper_sports_followed_teams`) is an ordered list, so a conflict is
settled by stamp. Two defects kept a team added on one TV from reaching the
store:

- A key missing from this TV's cursor was stamped 0 ("age unknown") so a stale
  value cannot outrank the household. That rule also hit a fresh edit made on a
  synced TV whose cursor simply did not have the key yet (the other TV created
  the team list after this TV's last pull). The remote list held a real stamp and
  won the whole list, so the added teams were dropped. The service now records
  which synced keys held a value at the start of each round; a key that appears
  after a completed round on a synced TV is a fresh edit and gets the current
  stamp. A key present before the first round stays age unknown, so the legacy
  cursor case is unchanged.
- A sync round read `_applied` from the preferences after its network round
  trip. A team followed while that round was in flight was recorded as applied
  even though the merged result did not contain it, so later rounds saw no local
  change, uploaded nothing, and wrote the older agreed list over the new teams.
  The round now snapshots the preferences before the request: keys edited during
  the round are not overwritten by the merged values, and keep their previous
  applied hash so the next round pushes the edit.

Same-tick and player-exit flushes are unchanged; no wire format change.

## Household sync catches up within a minute (2026-12-17)

Four remaining delays and blind spots kept a team added on one TV from showing
on the other TV quickly (and sometimes at all):

- **Timing.** Change detection ran every 60 seconds and a push waited up to two
  minutes behind the previous one, so the worst case was about three to four
  minutes. The tick is now 20 seconds and the push debounce is 10 seconds, so a
  local edit normally leaves on the tick that notices it and arrives on the
  other TV on its next tick. The Worker rate cap is 1200 requests per hour per
  address; a 20-second poll is 180 per TV per hour, so a household of several
  TVs stays well under it.
- **Fresh edits after a failed startup round.** The baseline that tells a fresh
  local edit from a stale local value only existed after a round completed. If
  the startup pull failed or hit its four-second budget, a team list added
  before the next good round was stamped 0 ("age unknown") and lost to the
  household's older stamped list. The baseline is now captured before the first
  request (and at the start of any first round), and a key that appears after
  it is a fresh edit even when no round has completed and even on a first
  sync. Keys that were present at the baseline still keep stamp 0, so a joining
  TV with factory defaults still adopts the household's values.
- **Sports picks and teams while a stream plays.** Sports keys were deferred
  with settings and playlists until nothing was playing and the playlist
  manager was idle. A TV on a live preview or an auto-resumed channel never
  became idle, so Check now did not apply teams either. Sports picks, followed
  teams and related sports preferences now apply live at any time; they never
  touch playback and the Sports views and scores panel re-read them from
  storage. Playlists and settings still wait for idle. `onResume()` now applies
  pending live keys and pulls from the store when the app returns to the
  foreground, and Check now applies pending live keys before its round.
- **Quick startup retry.** A failed startup pull waited a full tick (now 20
  seconds, formerly 60) before trying again. `start()` now arms a five-second
  retry when the startup pull failed; it repeats until one round succeeds, and
  stops with the service.

No wire format change and no Worker change.

## Restore, transfer and sync reload everything a replaced configuration changes (2026-12-17)

A backup restore or a device transfer could replace a running device's
settings and still leave the old theme, clock format, language, resume pill
and playback buffer on screen until the next launch: only the playlists
reloaded. `AppPreferences.reloadAfterReplace()` now re-reads the cached
settings, re-applies the language, and updates the resume pill and buffer
preset; backup restore (file and phone), device transfer and household sync
all call it.

## Update downloads are checked before install (2026-12-17)

The release body publishes the APK's SHA-256 and byte size, and the updater
now parses and checks both. `download()` streams the file, compares its length
and SHA-256 against the release, and deletes a file that does not match instead
of caching it. `install()` repeats the check before opening Android's
installer, so a truncated or swapped download fails with a clear message and
never reaches the installer. Releases without a published digest keep the size
check only.

## A configuration replace is staged and rollback-safe (2026-12-17)

A restore or transfer used to delete keys and write new values one commit at
a time, so a failed write or a killed process could leave old and new settings
mixed. `replaceRawPreferences` now validates every value first, stages the
full replacement under one device-only marker key
(`vesper_pending_replace_v1`, excluded from sync and transfer), then applies
the keys. A write failure restores the snapshot and clears the marker; a
process killed after staging has the replacement finished by
`StorageService.init()` on the next launch. The device lands on all-old or
all-new, never a mix.

## Playlist profile writes are serialized (2026-12-17)

Profile mutations wrote the whole playlist list from a snapshot read before
the async write, so a background update (working server, expiry, connection
counts) and a settings edit could overwrite each other. All writers now go
through `StorageService.updatePlaylists` / `updatePlaylist`, a single queue
that reads the freshest list immediately before each change. A user edit
(`updatePlaylist`) keeps the provider-observed fields from the stored record,
and backup-server add/remove and `rememberWorkingServer` apply field-level
changes to the fresh profile so an intentional clear still sticks.

## CI gates the privacy audit and matches the release Flutter version (2026-12-17)

The privacy scan and tools unit tests ran only from an unbundled workflow, and
CI analyzed/tested with Flutter 3.47.4 while releases built with 3.47.7.
`ci.yaml` now has a `privacy` job running `tools/audit_repository.py` and the
tools unit tests, and pins `FLUTTER_VERSION` to 3.47.7.
docs/development.md no longer asks for a manual workflow copy.

## SQL and preload work for a 60,000-channel guide

A 60,000-channel playlist with a full XMLTV guide made the first paint wait
for every current programme in a four-hour window. The measurements below use
a disposable synthetic database of 60,000 channels x 26 hourly slots (1.56M
programme rows, 578MB) through `sqflite_common_ffi` on the desktop. They are
relative measurements, not a claim about a specific Android TV box.

- **One current+next preload instead of two queries.** Startup used to run
  `channelIdsWithData` (1.2 s) and then `programmesBetween(now, now+4h)`
  (5.1 s, 300,000 rows, followed by about 3.2 s of conversion).
  `EpgDatabase.programmesNowNext` uses a recursive skip-scan over the
  `(channel_id, start)` primary key to return each channel's current row(s)
  and its first non-ended future row in one query (120,000 rows).
  `_withData` is now the returned keys, which removes the separate directory
  query. Full `EpgService.init()` fell from about 10.4 s to 7.5 s. The next
  programme is no longer capped at four hours, so a channel with a long gap
  still has a next answer and still counts as having guide data. The trade-off
  is that `_soon` now holds current+next rather than every row in the next
  four hours; the guide's full timeline still loads on demand through
  `programmesFor`, and the sports slice now reuses this loaded map (see
  below), falling back to `programmesForWindow` when no preload ran.
- **The forced start index sorted the whole preload.** `programmesBetween`
  used `INDEXED BY idx_programme_start` and then sorted the result by
  `channel_id, start`. The table's primary key is already in that order; the
  forced plan took 2.5 s of SQLite time for a four-hour slice against 0.85 s
  for an ordered primary-key scan. Schema v4 drops `idx_programme_start` and
  removes the hint. The v3->v4 migration only drops one index (about 0.3 s),
  and the stop index is left unchanged so existing guides do not pay a full
  index rebuild on update.
- **Multi-row writes.** Android compiles each distinct SQL string in a
  sqflite batch, so a refresh of millions of rows paid that cost per row.
  `insertBatch` now sends 100 rows per `INSERT OR REPLACE` statement (800
  bound parameters, under the 999 limit on older Android SQLite). In-memory
  benchmark: 20,000 rows fell from 931 ms to 223 ms. Duplicate keys inside a
  batch still resolve last-row-wins.
- **No full-guide prune on every launch.** `SportsGuideSearchIndex` pruned
  stale titles whenever the dictionary held over 100,000 titles, and that
  check ran on cold startup as well as after refreshes, scanning the whole
  programme table on the guide's single connection. Pruning now runs only
  when a successful guide refresh requests it (`warmSportsSearchSoon(pruneStale: true)`); startup still fills in pending titles. A separate idea,
  changing the tracking trigger to `INSERT OR IGNORE`, was reverted: SQLite
  applies the outer `INSERT OR REPLACE` conflict action inside the trigger, so
  replacing a programme replaced its dictionary row instead of ignoring it.
  The `WHERE NOT EXISTS` trigger stays.

On an onn 4K Pro (Android 14, armeabi-v7a) with the user's large cached playlist (StrongMod, 19,859 channels) and its stored guide (16,416 channels with listings, 32,460 now/next rows, 78,256 distinct title tokens), temporary release-build timers measured three cold starts each:

- Stock 0.2.201: guide preload finished 28.3-33.6 s after `EpgService.init`
  started (33.6 / 28.3 / 28.7 s). The old four-hour `programmesBetween` query
  alone took 22.9-27.8 s for 57,115 rows, after a separate directory query of
  0.5-4.4 s, and conversion took about 1.2 s. From Android's `START` line to
  preload completion was 34.3-39.6 s.
- New code: 17.3-22.0 s after init started (22.0 s on the first run, which
  included the 0.67 s v3->v4 migration and 1.9 s database open; then 18.3 s
  and 17.3 s). `programmesNowNext` took 13.8-18.4 s for 32,460 rows and
  conversion took 1.0-3.4 s. From `START` to preload completion was 23.3-27.8 s.
  Startup warming did not prune stale titles (`prune=false`).
- The device's guide holds 16k channels, not 60k; the 19,859-channel cache is
  the largest live playlist loaded there. The preload saves about 10-11 s per
  cold start on that data. Refresh parse/insert timing was not measured on the
  device because the guide was not due to refresh during the benchmark.

### Sports Hub guide wait

On the same onn 4K Pro, opening Sports Hub right after cold start used to take
about 70 s until all 8 events were checked. Temporary `IPTV_PROFILE_SPORTS`
timers showed three full guide-slice reads for the hub: two concurrent
`sportsGuideSlice(24636)` calls took 9.9-10.2 s each, one hit the worker's
10 s timeout and cooldown, and a child guide-only worker then read the slice
again (6.2 s). The slice repeated the four-hour window read even though
startup preload had already built the now/next map for every channel.

- `EpgService.sportsGuideSlice` now returns the already-loaded `_soon` entries
  for the requested ids after preload completes, joins a preload that is in
  flight, and falls back to `programmesForWindow` only when no preload ran or
  it failed. Device slice reads dropped from about 10 s to 36-214 ms.
- `_BackgroundSportsMatcher._sharedLightGuide` now streams progress updates to
  every attached listener, including one added after warm-up already started
  the guide-only scan, so guide cards can appear while the scan continues.
- Tap to all 8 events checked dropped from about 70 s to 45-59 s across three
  cold runs, with some variation from system load. The final clean build
  finished at 59 s and showed all channels checked / "Ready to browse". An
  experimental fast-path change that skipped waiting for guide discovery before
  matching took about 50 s and caused an extra discovery pass, so it was
  reverted. The remaining waits are mostly channel index build (~12-17 s),
  guide discovery scan (~8-10 s), title queries (~1.2-3.0 s) and matching
  (~2-5 s) on the 29,901-channel sports catalogue.

### Sports Hub large-catalogue waits

Profiling the remaining Sports Hub wait on the onn 4K Pro (build 0.2.202+2706, `IPTV_PROFILE_SPORTS=true`) found a library-only playlist (`includeLive=false`, 57,637 cached live channels) leaking its old live cache into the sports catalogue.

- `PlaylistSession.ensureLiveChannelsLoaded` loaded the cached live channels even when the active profile had live channels disabled. Sports then indexed a 29,901-channel catalogue; the background playlist restore cleared those live channels, bumped `liveRevision`, and invalidated the first pass's index, discovery scan and matches. The guard now returns early when `!profile.includeLive`, so the first pass starts with the final 20,499-channel catalogue (one pass, one index build, one discovery scan). Regression test: `library-only playlist never loads its old live channel cache on demand`. Tap to saved dropped from about 58 s to 43 s on that run.
- A second discovery scan still started after the first batch of 7 events. `SportsScreen._guideVersion` is `(changeRevision, currentGuideRevision)`, but the discovery worker reports `evidenceVersion` as `(changeRevision, currentGuideRevision, lastUpdated)`. The equality checks rejected every progress update, so discovery stayed pending and triggered another scan. `sportsGuideEvidenceVersion` now drops `lastUpdated` before the comparison; test: `screen guide evidence ignores a changed freshness timestamp`.
- Final cold run (build 0.2.202+2707): tap at 17:21:07, all 8 events saved at 17:21:40 (~33 s). Channel text cache reused 20,313 of 20,499 channels; warm-up index finished in 2.6 s; guide slice wait 6.9 s; one discovery scan (14.2 s on that run, 8.7 s on the previous run); all 8 events checked in one batch; screenshot showed all channels checked and "Ready to browse". A warm-up reindex was seen after that save; see the review follow-up below.
- Remaining measured waits: guide slice wait for preload (6.7-6.9 s), discovery scan (8.7-14.2 s), title queries and matching (~2.5-4.5 s). The 3.4 s warm-up index build no longer blocks the pass because it starts before the screen pass.

### Sports Hub large-catalogue waits (review follow-up)

- Review fixes: `EpgService` now marks the preload complete only after the clear/epoch guard, and `clearAll` marks the empty map as authoritative; the dead `_initialDirectoryPending` field is gone. The new recursive CTE in `programmesNowNext` is named `guide_channels` so it cannot be mistaken for a table. In the worker, a memory-pressure trim now waits one event-loop turn and only stops the isolate when the queue stays empty, so the warm-up and Live Sports follow-up jobs keep the prepared index.
- Build 0.2.202+2708, two cold runs: tap-to-saved was 30.3 s and 29.5 s, with one pass, one 20,499-channel index and one discovery scan (8.9-9.0 s). The guide slice wait was 5.1-5.2 s; titles took about 3.1 s and matching 4.8 s. No extra index build ran after the save.
- Build 0.2.202+2710 under forced memory pressure (`am send-trim-memory <pid> RUNNING_LOW` 8 s after the tap): the worker stayed alive through the queued pass, trimmed only after all queued jobs finished, and did not rebuild the index. Tap-to-saved was about 29 s (guide slice 5.3 s; fallback discovery 9.1 s). Build 2709 under the same forced trim rebuilt the index for about 2 s just after discovery.
- Warm-up reindex cause: the extra index build after the first save in build 2707 came from a memory-pressure trim stopping the worker between queued jobs (`_workerPrepared=false`); `(channel_text reused=20313/20499)` then rebuilt it on the next job. The signature did not change. The worker now defers the trim instead of stopping between queued jobs.
