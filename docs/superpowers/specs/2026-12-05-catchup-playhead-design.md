# Catch-up: from a URL trick to a playhead

Status: design only, nothing built. Researched 2026-12-05 against VesperTV
`main` (1.0.75-dev.1170, `dev-notes/catchup-plan.md` and its `catchup_*`
services) and this fork at 0.2.160. Revised the same day after a critical
second pass: see "Second pass: the cuts, and why".

## Intent

Catch-up here is a URL trick with two buttons. A past guide block, or the
player's "Watch from start", asks `lib/utils/catchup.dart` for a link and hands
it to `PlaybackService.play(urlOverride:)`; the player then plays it as if it
were live. There is no timeline, no seek, no continuation past the programme,
and — because the guide keeps one hour of past and the database two — almost
nothing of the archive a provider advertises is actually reachable.

Upstream treats catch-up as a **playhead**: one channel plus an absolute
wall-clock time, where programmes are markers and a request is just the
current chunk of that timeline. That model is what makes seeking, continuing
past a programme end and resuming fall out for free instead of each being a
special case.

This document maps what we have, states what upstream learned the hard way,
takes the idea, and leaves most of the machinery.

## What we have today

### The data

- `Channel.catchupMode` / `catchupDays` / `catchupSource`
  (`lib/models/channel.dart`), with `hasCatchup` = "mode is non-empty". They are
  threaded through `copyWith`, `toJson`/`fromJson` and `withUniqueIds`, and
  `playlist_session.dart` compares them, so a reload does not drop them.
- M3U: `catchup`, `catchup-days`, `catchup-source` from `#EXTINF` attributes
  only (`m3u_parser.dart:126-152`). Header-level attributes and the aliases
  `catchup-type`, `tvg-rec`, `timeshift` are not read.
- Xtream: `tv_archive == 1` becomes mode `'xc'` with `tv_archive_duration` days
  (`xtream_api_service.dart:507-524`). The stream id is *not* stored; the
  timeshift URL is derived from the live URL's `/live/{user}/{pass}/{id}.ts`
  shape (`_xtreamTimeshiftUrl`).

### The URL layer

`lib/utils/catchup.dart` is small and testable, and it already refuses to
guess: an unknown mode without a `catchup-source` template returns null instead
of emitting a confident broken link. Two dialects:

- `default` / `append` / `shift` → the live URL plus
  `?utc=<start>&lutc=<minutes>` (minutes, not the `lutc=now` most providers
  expect — see open questions).
- `catchup-source` template with `${start}`, `${timestamp}`, `${end}`,
  `${offset}`, `${duration}`, `${lutc}`; anything still in braces refuses.
- `xc` →
  `{server}/timeshift/{user}/{pass}/{minutes}/{yyyy-MM-dd:HH-mm}/{id}.m3u8`.

### The entry points

- `PlayerControls` shows "Watch from start" when `canWatchFromStart` resolves
  the current guide slot (else a bounded three-hour rewind), and "Back to live"
  while `PlaybackService.isCatchUpPlayback` (`player_controls.dart:317-447`).
- A past guide block passes the programme through `onOpenProgram` and
  `_previewOrOpenChannel(channel, program:)`, which builds the override
  (`tv_home_screen.dart:1577-1590`).
- `play()` stores `_catchupUrl`, retunes even for the same channel, and clears
  it on the next plain play or `stop()`. Because the playing object stays the
  live `Channel`, history, "last channel" and guide lookups keep working with
  no special cases — the one thing upstream had to invent a transient id for,
  and we do not need it either (see below).

### Where it stops

1. **Reach is one hour.** The timeline guide's window is one hour back
   (`_windowBefore = Duration(hours: 1)`, `tv_home_screen.dart:4483`), the
   parser drops past rows older than `epgPastRetention` (2 h,
   `xmltv_parser.dart:229`), the purge deletes them (`epg_service.dart:613`),
   and `_loadPending` only loads from that cutoff. A `catchup-days=7` channel
   therefore behaves like a one-hour channel: the advertised archive is
   unreachable, not because the provider lacks it but because the guide forgot
   it.
2. **No timeline.** The request *is* the programme. Programme end is a dead
   end rather than a hand-off, nothing can be skipped or rewound inside a
   request, and the player shows the live bar (`isLive` comes from the
   channel, not from the stream), so there is not even a position readout.
3. **One container.** Xtream always asks for `.m3u8`. A panel that serves only
   `.ts`, or builds an HLS archive on demand and takes 12-44 s, has no fallback
   — the latter is upstream's LOG-76X9CH, and the same panels are in the wild.
4. **Times are device-local.** `catchupRangeFor` starts from `EpgProgram`
   times, which are `.toLocal()` (`xmltv_parser.dart:528`), and the path is
   formatted with those fields. The link is only right when the panel's
   timezone equals the device's. Upstream reads `server_info` at auth and
   formats in server-local time.
5. **A narrow template dialect.** Six placeholders, absolute templates only,
   no Flussonic kinds: "unknown mode" is a refusal where a template would have
   worked.
6. **The native player fights a finite stream.** The vendored Android player
   runs `LivePlaybackRecovery` for every live channel: `STATE_ENDED` and most
   errors are treated as a stall and re-opened with
   `player.setMediaItem(mediaItem, true)` — from the start of the *same*
   request (`LivePlaybackRecovery.java`, `ExoPlayerEventListener.java:314-338`).
   A catch-up recording that reaches its end is silently replayed from the top
   today, and continuation cannot be built without a finite mode.
7. **Errors are generic.** A 404 for an expired window lands on the same
   playback error screen as a dead channel.

## What upstream built, and why

`dev-notes/catchup-plan.md` is a design history worth reading in full. The
decisions that matter:

- **Wall-clock playhead.** A session is `live channel + start time T`. Shown
  position = `requestStart + controller.position`; a request spans
  `min(now - T, 6 h)` rounded up to whole minutes (Xtream links are
  minute-granular). On `ENDED`, `T = requestStart + position`: within 90 s of
  now, go live; otherwise request again. That single rule is why "keep playing
  into the next programme" and "catch up with live" need no programme logic.
- **Seek = native, else a new request.** Native seek when the target is inside
  the request and the controller reports a seekable duration; otherwise
  re-request at that minute. The fallback is what makes seeking work on panels
  that stream timeshift through ffmpeg with no `Content-Length`.
- **A transient identity.** They synthesise the playing channel as
  `cu_<liveRawId>_<startEpoch>`, `isLiveId` false, `transientPlayback` true, so
  their same-id no-op cannot swallow a retune and the archive URL never enters
  history. That problem is already solved here by `urlOverride`.
- **A finite recovery mode.** Catch-up controllers get a native `reportOnly`
  flag: no in-place re-prepare, no reconnect-on-end, no frozen-video restart.
  Errors and `ENDED` reach Dart, and the session re-requests from T.
- **Container learning.** Xtream asks `.m3u8` first (exact start via
  `PROGRAM-DATE-TIME`, cheap seeks, a finite recording) and falls back to
  `.ts` when the playlist refuses it or gives no picture within 4 s; the
  choice is saved per playlist on the device. Dispatcharr's `/timeshift/`
  serves `.ts` only.
- **Server clock.** `server_info.time_now`/`timestamp_now` at auth give an
  offset rounded to 15 minutes, persisted so playback works before re-auth.
- **Guide reach.** Past rows are kept per catch-up id (7-day cap) instead of
  the global 2 h; a mutable guide window shifts back three hours at a time;
  a day/time menu jumps and filters the group. Their panel's guide only reached
  12 h back while its archive held 2 days, so they added hourly placeholder
  blocks to reach older archive time.
- **Resume.** A place per `channel|programme start`, device-only, written every
  15 s, forgotten near the end, when caught up with live, or after 15 days; a
  thin line under the guide block; "Resumed at 21:43" on reopen.
- **Pause = timeshift.** Pausing a catch-up-capable live channel and pressing
  play later starts a catch-up session at `pausedAt` (a separate native
  rolling copy is their other feature, "Live pause & rewind").
- **Skip cost.** In a `.ts` recording, a 4-minute skip made media3 read the
  file request by request: 18.3 s, where a fresh request from the target took
  ~5 s. Their rule: seek only inside the buffered window, otherwise re-request.

## What we take, adapt, and leave

**Take:** the playhead, the finite native mode, the server offset, a richer
builder, per-id guide retention, and an anchored guide window with a day and
time picker.

**Adapt:** our builder already refuses unresolvable templates (upstream leaves
an unknown placeholder in the URL); keep the refusal. Our `utc`/`lutc` mapping
needs checking against a real provider (ours sends minutes as `lutc`, upstream
sends a now-epoch). Our guide window is a `late final` fixed origin with an
`onWindowStale` remount, so "anchored" means a deliberate remount, not mutating
the field. Container choice becomes an error-driven `.ts` retry rather than
upstream's learned per-playlist preference.

**Leave:** the transient `cu_` channel, the resume places and their guide
line, the day *filter*, container learning with its 4 s patience and
Dispatcharr detection, `timeshift.php`, the hourly placeholder blocks, Flussonic
kinds, the back buffer and in-memory seek policy, the scrub bar, pause-as-
timeshift, the native rolling live-pause copy, and the Windows/Apple ports.

## The model, our version

```dart
class CatchupSession {
  final Channel live;          // the channel the viewer picked
  final DateTime requestStart; // UTC, floored to the minute
}
```

- `PlaybackService` keeps `currentChannel` as the **live** channel and holds
  `catchup` beside the existing `_catchupUrl`; `playCatchup(live, at)` builds
  the link and calls the same `play(..., urlOverride:)` path, so teardown, the
  spinner, the health monitor, the zap list and the one-connection rule behave
  exactly as today. `backToLive()` is `play(live)`, and the plain-play path
  clears the session.
- **No transient id.** `Channel.isLiveId` has about 60 call sites across 20
  files in `lib/`, and the same-channel no-op that forced upstream to invent
  `cu_` is already bypassed here by `urlOverride`. Keeping the live channel
  means history, the last-channel key, favourites, the guide line, multiview,
  failover and the live bar need no changes at all. `isCatchUpPlayback` becomes
  `catchup != null`.
- Playhead: `requestStart + controller.position`. On `ENDED`,
  `T = requestStart + position`; within 90 s of now, play the live channel;
  otherwise request again from T.
- No `startOffset` and no `until`. Requests start on the minute and the
  readout shows the request's clock, so the bar never claims seconds it did not
  ask for; a session always continues past a programme end.
- Errors: an HTTP 404/410 in the first 3 s means the window is gone —
  "This programme is not in the provider's catch-up" (new string) rather than
  the generic error. Once, retry the same request as `.ts` (see below); then
  re-request from T at most 3 times per 60 s; then the error screen.
  `reloadCurrentChannel`, the backup-server retry and the restart loop are
  explicitly not reachable in catch-up.

## The URL layer

- `enum CatchupKind { xc, defaultKind, append, shift }` derived at the parser
  edge from the raw attribute (`catchupMode` stays as it is). Aliases:
  `catchup`/`catchup-type`, `catchup-days`/`tvg-rec`/`timeshift`, header
  attributes inherited by entries. Days with no kind: Xtream-shaped URL →
  `xc`, template present → `defaultKind`, else `shift`. Kind with no days →
  7. Days clamped 0..30. Flussonic kinds are not built (see cuts).
- Placeholders: `{start}`/`{utc}`, `{end}`/`{utcend}`,
  `{now}`/`{lutc}`/`{timestamp}`, `{duration}`, `{Y}{m}{d}{H}{M}{S}`,
  `{start:FMT}`. Upstream's `{duration:N}` and `{offset:N}` divisors are left
  out until a template needs them. Unknown → null, as today.
- Container: `.m3u8` normally, and exactly one `.ts` retry when the first
  request fails (refused, 404, or the existing 30 s open timeout). Remembered
  for the session only — no preference, no watchdog, no per-playlist cache.
  Span capped at 6 h, whole minutes, minimum 1.
- Keep a log-safe shape helper (`scheme + kind + placeholder names`, and a path
  with credentials starred) so a report can be read without leaking an account.

## The server clock

`XtreamApiService.authenticate()` reads `server_info` and stores
`Duration? serverOffset`, rounded to 15 minutes, on the profile (JSON key,
absent ⇒ null) so playback after a cold start, which loads a cached catalogue
without authenticating, still formats correctly. With an offset, `xc` times are
formatted in server-local time; without one, keep today's device-local
behaviour and log once (`Catchup: no server offset; using device time`). Never
log the URL. DST is accepted as one-hour staleness until the next auth, as
upstream accepts.

This is the cheapest fix in the plan and the one with the largest silent-bug
surface: when the panel's zone differs from the device's, every `xc` link is
hours wrong and fails as "not in the archive".

## The guide

- **Retention per catch-up id.** `EpgSource` gains
  `Map<String, int> catchupDaysById` (normalised EPG id → days, filled from
  enabled playlists' `hasCatchup` channels). The parser keeps a past row when
  its id reaches back to it (`min(days, 7)`), the purge becomes
  `deleteEndedBeforeExcept(cutoff, perId)`, and `_loadPending` loads from that
  id's own horizon. Everything else keeps 2 h: the widening is per id, not
  global, or an 80k-channel feed pays for it.
- **`programsBetween(epgId, from, to)`** served from the in-memory list, with
  the same queue-and-signal contract as `getPrograms` (`guideRowsLoaded`, never
  `notifyListeners`).
- **One mechanism, one trigger.** The window origin becomes settable (a
  remount, `onWindowStale`'s existing trick); the day + time menu sets it.
  There is no edge-shifting gesture: Left stays clamped exactly where it is
  today, so the remote's navigation rules and their tests do not change.
- **The casual case needs no menu.** `_windowBefore` goes from one hour to
  three, so "the game started 90 minutes ago" is simply on screen and Left
  reaches it the ordinary way. One constant; the cost is two more hours of
  canvas (720 px on an 8,640 px row) and a few more blocks per row. Rows without
  catch-up show a blank past, which is what a gap already looks like.
- **The day + time menu.** A day chip in the channel column, beside the
  filter button that already sits there (`_TimelineFilterButton`), lists today
  back to the oldest archive any row reaches, then the hours that have begun on
  the chosen day; picking one remounts on a window around it. Pure helpers
  (`floorOf`, `days`, `times`, `dayLabel`) like upstream's, without their
  `reaching` filter or `suggested` rule: a row whose archive does not reach the
  picked time simply has nothing there, and the menu opens on the window's own
  time.
- **One way back.** A "Now ▸" chip while the window is away from now, and Back
  while it is away returns to the window at now; the next Back walks to the
  groups as today. One rule, one target — no per-row cursor restoration.
- **Styling.** Ended programmes on catch-up rows are dimmed; past ones inside
  the archive carry a small ⟲ before the title; the label cell shows `⟲ 7d`
  like the existing channel tags. The hold menu adds "Watch this programme" and
  "Back to live".

## The player

- The bar stays the live bar (CH±, preview, multiview, the guide line all keep
  working). Catch-up adds a gold `CATCH-UP` tag, clock times
  (`20:14 / 21:00`), "−1:23 behind live", ±30 s skips and a gold **Live**
  button. No scrub bar (see cuts).
- Skips go through one function: native `seekTo` when the controller reports a
  seekable duration covering the target (`.m3u8` recordings), otherwise
  `playCatchup(live, target)` at the minute floor. No start offset, no
  back-buffer policy, no in-memory seek budget.
- The Live button and the back-to-live path always play the live `Channel`;
  never a seek "forward to the end".

## Staging

Three stages, each a release of its own under this repo's rule, and none of
them changes behaviour for providers without catch-up.

**Stage 1 — correct requests, no UI.** `CatchupKind` and the rewritten
builder, the server clock, the finite native mode, and the one-shot `.ts`
retry. Nothing visible changes, but three real defects go: a wrong timezone,
a `.ts`-only panel, and a finished recording that currently replays itself
from the top.
Tests: extend `test/catchup_test.dart`, new `test/catchup_url_test.dart` and
`test/catchup_server_clock_test.dart`; the native flag and the `.ts` retry are
device checks, since the Java side has no harness and the retry needs a real
refusal.

**Stage 2 — the session.** `CatchupSession` beside `_catchupUrl`, continuation
and the live edge, the player's clock / behind-live / skip readouts, and the
expired-window message. Tests: `test/catchup_session_test.dart` (pure rules:
span, continuation threshold, programme lookup) and
`test/catchup_playback_test.dart` with a fake controller, following
`test/playback_recovery_test.dart`'s pattern.

**Stage 3 — the reachable past.** Per-id retention, `programsBetween`, the
anchorable window with its three-hour default, the day + time menu and Now
chip, the dimming and ⟲ marks, the hold menu, and past blocks routed through
`playCatchup`. Tests: `test/catchup_retention_test.dart`,
`test/catchup_days_test.dart`, `test/guide_catchup_window_test.dart` through the
existing layout harness.

There is no stage 4. Resume places, the `.ts` seek policy, the 30 s back buffer
and a scrub bar are not planned; each needs a reason from use.

New English strings go in `test/fixtures/l10n_untranslated.txt` as usual;
"CATCH-UP", "Watch this programme", "Behind live", the day-picker labels and
the expired-window message are the likely ones.

## Second pass: the cuts, and why

The first draft had four stages and two ways to move the guide. Both were wrong
for the same reason: it copied the shape of upstream's work instead of the
work that has a reason here.

**1. The guide gets one mechanism, not two.** The anchorable window is the
mechanism; the edge gesture and the menu were two triggers for it. The edge
is the expensive one — a remount in the middle of a Left press, cursor
restoration, Back rebound, a `late final` origin to unwind, and the highest
chance of regressing the guide's remote navigation, which this fork has spent
several releases hardening. The menu is a popup that sets an anchor. Casual
reach comes from the three-hour window instead of from a gesture, and a viewer
who wants last night gets two presses. If a device pass shows people walking
back further than three hours, the edge can be added then, on top of a window
that already moves — an addition, not a redesign.

**2. Four stages was one stage of features plus one stage of polish.** Stage 4
was resume plus three performance refinements. Resume is a second feature with
its own storage, pruning, sync exclusion and per-block repaint, and nobody can
miss it until they have watched a recording twice. The `.ts` seek policy,
back buffer and scrub bar are optimisations on top of a session that does not
exist yet; the first version can re-request and be a few seconds slower. Stage
1 stays separate because it is invisible, cheap, and the only part where being
wrong makes stage 2 fail silently.

**3. Upstream machinery we do not need.** The transient `cu_` channel and
`transientPlayback` (about 60 `isLiveId` call sites, and `urlOverride` already
solves the same-id no-op); `startOffset` and `until`; container learning with
its 4 s patience and per-playlist preference; Dispatcharr detection (this app
has no Dispatcharr support); `timeshift.php`; the day filter; the `suggested`
rule; hourly placeholder blocks; Flussonic kinds; `{duration:N}` and
`{offset:N}`; the resume store and its guide line; the back buffer and
in-memory seek policy; pause-as-timeshift; the native live-pause copy; the
desktop and Apple ports.

What survives from upstream is the one idea that is actually load-bearing: the
playhead, a finite player mode, and the observation that the guide — not the
player — is the archive's real interface. Everything else there is machinery
for a product with more platforms and more surface than this fork has.

## Risks

- **One-connection accounts.** Catch-up uses the same connection as live.
  Today's teardown already serialises that; a session that re-requests on
  `ENDED` must not overlap the previous request.
- **Guide database growth.** Seven days of past rows for the catch-up ids only.
  Measure parse and load time (`guide=` lines) before and after; abort the
  widening if the parse pass grows materially on a big feed.
- **The three-hour window costs the guide.** More blocks per row on every
  category, including rows with no archive. If the layout tests or a box show
  a cost, the fallback is one hour plus the menu alone.
- **A wrong offset is worse than none.** If `server_info` is absent or lying,
  server-local formatting breaks links that work today. Keep device-local as
  the fallback, and probe one panel before stage 1 ships.
- **`.ts` egress.** Six hours at 8 Mbit/s is ~22 GB. Keep the span cap and
  prefer `.m3u8`.
- **DST.** A persisted offset can be an hour stale until the next auth; accept
  it, and log the offset so a report shows it.

## Open questions

- **Probe first.** One panel's `server_info` (`timezone`, `time_now`), whether
  its archive honours `?utc=&lutc=` with minutes or a now-epoch, and whether
  `.m3u8` or `.ts` starts faster. This decides stage 1's defaults and is the
  only item that needs credentials.
- Is three hours enough for the common "I missed the start" case, or does the
  menu need a "recently started" shortcut on its first screen? Answer from one
  device pass, not from a design.
- Does the guide keep the one-hour floor for non-catch-up rows once the default
  is three? I would take the constant change and keep every row the same.
