# Team-channel mapping, Phase 2 — implementation plan

Companion to `docs/superpowers/specs/2026-12-04-team-channel-mapping-design.md`,
Phase 2 only: the answered-skip over the batch plan, the discovery gate, the
`matchDay` short-circuit and the "Team channel" marker. Phase 3 (the playback
feed swap) is out of scope.

Status: Tasks 1 and 2 built; Task 3 not started.

Each task is one commit and leaves the tree green on its own.

## The answered set

An event is **answered** when either

- a saved pick still resolves to a live channel (`channelIdFor` for a game,
  series, team or the RedZone pill, checked with `PlaylistManager.liveChannelById`
  so a pick whose channel has left the playlists does not count), or
- its evidence identity is completed in the session (`_matchSession.checked`).

Only the first half is durable: it survives a restart, a guide revision and the
60-minute browse window, which is the reload the viewer notices. The session half
keeps today's window.

## Task 1 — the answered set and the batch-plan skip

Files: `lib/screens/sports_screen.dart`.

- `_pickChannel(playlist, game)` is the single reader for "a pick that still
  resolves"; `_acceptsChannel`, `_displayedMatch` and the new `_answeredByPick`
  all go through it, so acceptance and the card can never disagree.
- `_checkedGames` becomes the answered set: the session's completed checks plus
  events with a resolving pick. `SportsMatchBatchPlan(alreadyComplete:)` consumes
  it unchanged, so an answered event is not rebuilt into a batch, and the ready
  cohort is not rechecked just because it arrived from disk.
- The early broadcaster-hint pass also skips answered events: a hint can neither
  improve nor outrank a pick.
- The activity bar's `checkedCount` reads the answered set, so a mapped board
  reads "checked" instead of "not all checked" forever.
- Profile log: `IPTV_SPORTS answered=<n> events=<n>` beside the existing
  `batch=done` line.

Tests: with a mapping and no browse snapshot the mapped card shows its channel,
`epg.requests` stays empty (no day scan) and the status line reads
`Channels: checked`; an unmapped board still batches and still scans.

## Task 2 — the discovery gate

Files: `lib/screens/sports_screen.dart`.

`discoveryPending` may only force `discoverGuideEvents` while some visible
fixture is unanswered (`_boardAnswered`). Discovery binds programmes for cards
that have no answer; with every card answered it changes nothing on screen and the
day scan is pure cost. Measured on a mapped board, the scan is the remaining
per-visit work after Task 1 removed the batches.

Tests: covered by Task 1's widget test (an answered board makes no guide
request); the unmapped control test still makes exactly one.

## Task 3 — the per-fixture short-circuit and the marker

Files: `lib/services/sports_channel_matcher.dart`,
`lib/utils/sports_automatic_scope.dart`, `lib/screens/sports_screen.dart`,
picker row label, `l10n` + fixture.

- In `matchDay`'s per-fixture loop, after rejections: when a mapped feed resolves,
  emit its row(s) at pick-level confidence and skip name-group and guide scoring
  for that fixture. Both mapped sides emit a row, home first.
- New `MatchReason.teamFeed`: `isConfident` and `isStickyEvidence` true,
  `shortLabel` "Team channel", `evidenceRank` immediately below `pick` and above
  `name`. The card and the picker show it.
- `automaticSportsMatches` keeps `teamFeed` rows from excluded playlists, as it
  already does for `pick`.

Tests: a mapped fixture returns its feed rows without consulting name groups (a
channel list that would otherwise match a different channel, and a guide stub
that fails if queried); a rejection beats the mapping and matching resumes; a
mapping pointing at a deleted channel falls back to ordinary matching; both sides
mapped emits two rows, home first.

## What is still open after Tasks 1–2

- Task 3. Until it lands, a mapped game has no session match rows: the card comes
  from the pick (`_displayedMatch`), and the picker opens with the mapped channel
  selected but without scored alternatives for that game.
- The on-TV reload measurement the design asks for (`restore hit=`, `pass=`,
  `batch=done`, `guide=`) has not been recorded on this build; the desktop floor
  (prepare 203–394 ms; 120 fixtures 59–68 ms first pass, 1 ms warm) is what these
  two tasks were built against.
