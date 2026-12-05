# Team-channel mapping, Phase 2 — implementation plan

Companion to `docs/superpowers/specs/2026-12-04-team-channel-mapping-design.md`,
Phase 2 only: the answered-skip over the batch plan, the discovery gate, the
`matchDay` short-circuit and the "Team channel" marker. Phase 3 (the playback
feed swap) is out of scope.

Status: Tasks 1–3 built. The batch-plan edge case (an answered live game
re-scored while other live games were unanswered) is fixed in Task 1's plan.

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
- `SportsMatchBatchPlan.next` returns only ready events that are not already
  answered, and `complete()` no longer widens `_readyKeys` from a batch: one
  mapped live game beside an unanswered one used to let the answered game back
  into the next batch, which re-checked it and re-derived its card.
- With an answered game no longer scored, the preview and a tap read
  `_rowsFor(game)`: the scored rows, or the channel the card shows when there
  are none. Without that fallback the hero went blank for a picked game
  (`test/live_layout_fit_test.dart` caught it).
- Profile log: `IPTV_SPORTS answered=<n> events=<n>` beside the existing
  `batch=done` line.

Tests: `test/sports_match_batch_plan_test.dart` covers the answered live game
beside an unanswered one: the next batch holds only the unanswered game and the
answered one is not rechecked.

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

- The mapping is read through an optional `SportsMatchTeamFeeds` capability
  (`teamFeedFor`), so a caller that only knows fixture picks is unchanged.
- The loop's shared tail moved into a `finish()` closure: the mapped path and
  the scored path publish through the same code, and the mapped path returns
  before `contexts[g]` is touched.
- The second feed scores one point lower so the sort cannot order the two mapped
  sides arbitrarily.

Tests: `test/sports_team_feed_matching_test.dart` - a mapped fixture returns its
feed row while a channel that names both sides is absent from the result (the
fixture was not scored; the batch's shared guide prime runs for an unmapped board
too, so the test proves the skip by the row set rather than by call counts); a
rejection beats the mapping and ordinary name matching resumes; a mapping
pointing at a deleted channel falls back to ordinary matching; both sides mapped
emit two rows, home first.

## What is still open after Tasks 1–3
- The on-TV reload measurement the design asks for (`restore hit=`, `pass=`,
  `batch=done`, `guide=`) has not been recorded on this build; the desktop floor
  (prepare 203–394 ms; 120 fixtures 59–68 ms first pass, 1 ms warm) is what these
  two tasks were built against.
