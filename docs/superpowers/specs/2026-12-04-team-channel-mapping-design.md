# Team-channel mapping and the feed swap — design

Date: 2026-12-04. Status: built and released — Phase 1 (the mapping screen)
shipped in 0.2.148, Phase 2 (the answered-skip and the card marker) in 0.2.154,
the both-feeds dialog in 0.2.155, and its later refinements through 0.2.159:
session-only dialog choices (0.2.156), "Two feeds · Choose" on the card
(0.2.157), the feed swap (0.2.158), and proposing only the teams that play
plus the picker's "Stop using this team channel" with Undo (0.2.159). Read the
rules below as shipped behaviour; docs/ROADMAP.md carries the per-item
versions. Where the built code differs from this text, the note says so and
the code is what shipped.

Decided with Matt: a mapped team channel **always wins** over anything matching
finds, and the in-playback feed swap is the escape hatch. The mapping is set
semi-automatically by a "Team mapping" exercise in the Sports options, reusing
the pick plumbing that already backs "Always for the 49ers".

## Intent and why

Providers list a channel named for the team — `San Francisco 49ers`,
`Portland Trail Blazers`, `San Francisco Giants` — that is always on for that
team. Matching those to fixtures is work the hub does not need to do: a table of
team → channel answers the question directly. Mapping every team once also gives
a game two feeds (home and away), which is what makes a swap toggle possible at
all.

The exercise is semi-automatic because scanning ~120 teams by hand is the same
labour the feature exists to remove, and because the channel names make the
mapping almost mechanical: the proposal is the channel whose name *is* the team.
Nothing is written until the viewer applies it.

## Goals

- Sports options gains **Team mapping**: pick a league, get proposals for its
  teams, review, apply. Applied rows are ordinary team picks.
- A game whose team is mapped resolves to that channel without the matcher
  scoring name groups or guide slices for it — and, once Phase 2 lands, without
  being re-batched or re-discovered on a reload.
- The game card says why it chose that channel ("Team channel"), so a mapping is
  never invisible.
- Once both sides of a fixture are mapped, playback can swap between the two
  feeds, with the feed remembered for the session.
- Every "always" choice can be seen and cleared from one place — one row, one
  league, or the whole list. Today the only way to forget one is the Reset on a
  live game whose team it was.
- Reusing `SportsChannelPicks.teams` outright: same storage, same precedence,
  same household sync, no new key and no new merge kind.

## Non-goals

- Learning a team's channel from the guide, from EPG listings, or from history.
  The exercise is the only writer.
- Fuzzy or substring proposals ("Niners Talk", "49ers Rewind"). Strict only —
  see What a proposal is.
- Per-viewer mapping. Like every other sports pick it is household-wide and
  syncs as such.
- Team feeds for event sports. `pickForSeries` already covers F1, golf, tennis.
- Swapping between arbitrary matched channels (network A vs network B). Phase 3
  swaps between the two mapped team feeds only.
- Auto-applying proposals on first run of the screen, or mapping from the app's
  startup path.

## Anti-goals (failure even if it works)

- A mapping overriding an explicit choice: a game/series pick, or a "not this
  channel" rejection, must still beat it.
- A proposal that maps a talk or highlight show as the team's feed.
- The exercise blocking the hub: it lives on its own screen, does its roster and
  channel work there, and Back leaves everything as it was.
- Rows that don't survive: a mapping lost on the next sync pull, on a playlist
  refresh, or when the channel list is reindexed.

## Constraints

- D-pad only, English strings (new strings go in `test/fixtures/l10n_untranslated.txt`).
- No new dependencies, no network work inside matching.
- Channel ids are per playlist: a row points at one channel of one playlist.
- Low-memory devices skip the second discovery isolate; the roster fetch must be
  cached and must not run alongside a hub match pass for the same league.
- Verified through `tools/preflight.py` during development and CI's four shards
  on the release commit.

## Approaches

- **A. Auto-filled registry, nothing shown (dropped).** Scan and apply silently.
  Cheapest to use, but a wrong row is indistinguishable from a right one and the
  card gives no sign of why it opened a channel — it reads as the app picking
  wrong.
- **B. Semi-automatic exercise, applied by the viewer (picked).** Proposals are
  strict name matches, reviewed per league, applied in one press. Costs one
  sitting per provider, keeps the hub honest, and reuses the whole pick path.
- **C. Suggestions only, mapping never used until a hand pick exists (dropped).**
  Same screen without the batch apply; leaves the hub doing today's work for
  every team the viewer didn't map individually, which is the labour this exists
  to remove.
- **D. No table — just make matching cheaper (dropped as the answer).** Indexing
  and evidence work with no registry: removes the false-default risk, but gives
  neither the speed nor the two feeds the swap needs. Worth its own pass some
  day; not this feature.

**Always-wins vs. gap-filler (decided: always wins).** Gap-filling would leave
full matching running on exactly the games that matter and would usually prefer
a real network feed; Matt's "always on" framing says the team channel is the
intended default, and the swap toggle is the way out when a nationally televised
game should be watched instead.

## Design (decided)

### Where a mapping lives

`SportsChannelPicks` (`lib/services/sports_channel_matcher.dart`) already holds
`Map<String, String> teams`, keyed `'${leagueId}:${teamId}'` by `teamKey`, and
`channelIdFor()` already reads it ahead of every other evidence — game pick,
then series (event sports), then home team, then away team.

The mapping reuses that map. Two writers are added next to `pickForTeam`, since
mapping has no game to read the league and team from:

```dart
Future<void> setTeamFeed(
    {required String leagueId, required String teamId, required String channelId});
Future<void> clearTeamFeed({required String leagueId, required String teamId});
Map<String, String> feedsIn(String leagueId); // for the screen's "already mapped" state
```

Both go through the existing `_reloadBeforeEdit()` / `_save()` pair, so
`decisionsRevision` bumps, caches invalidate, and the JSON shape is unchanged.
No sync work follows from this: `keySportsChannelPicks` is already
`SyncKeyKind.jsonEntries` (`sync_merge.dart`), so a batch of `pickForTeam`-shaped
rows merges per key and reaches the other TVs exactly like hand picks.

Two consequences, accepted: a mapping is indistinguishable from a hand pick
(`clearFor(game)` removes both teams' rows, and the screen cannot label a row
"from the exercise"), and a viewer who maps a team and later individually picks a
different channel for one game gets the game pick for that game only — which is
the ordering `channelIdFor` already implements.

### The mapping screen

Entry: a new row in `_openOptions()` in `lib/screens/sports_screen.dart`
("Team mapping — propose a channel for every team"), opening
`lib/screens/sports_team_mapping_screen.dart`. Layout follows
`sports_league_manager_screen.dart`'s list patterns.

```
Team mapping                      Preferred playlist: Provider A
NFL        31 of 32 teams mapped          Review · Apply all
 San Francisco 49ers   →  San Francisco 49ers HD      Change
 Seattle Seahawks     →  Nothing found               Search
NBA        14 of 30 teams mapped          Review
```

- One league at a time, chosen from the leagues the app knows; the screen fetches
  that league's roster on demand (`SportsStandingsService`'s directory call,
  `/teams?limit=1000`, already cached per league) and matches locally.
- Every row shows what was proposed, the channel's logo and playlist name, and
  two actions: **Change** (the same all-channel search the game picker uses) and
  **Skip**. Rows without a proposal offer only Search.
- **Apply all** writes the league's rows in one batch (one `_save()`), then
  returns to the hub with results rematched, so cards show their channel without
  reopening Sports.
- Already-mapped teams show their current channel first, so re-running the
  exercise after a provider change is a review, not a reset.
- Leaving without applying writes nothing.

### Clearing what is already mapped

Today the only way to forget an "always" choice is the game menu's Reset on a
fixture whose team it was: `clearFor(game)` (called once, from
`_openGame`'s reset path) needs that team on screen right now. Nothing lists the
saved picks, so a mapping made for last season is invisible and practically
unclearable. This screen fixes both, since it is already the one place that
reads the `teams` map wholesale.

**What it lists.** Every entry in `teams`, grouped: **Team channels**
(`league:team`), **Series channels** (`league:*` — F1, golf, tennis) and **NFL
RedZone** (`redzone`). They are one kind of choice ("this channel, always"), so
one list, not three places. A row shows the team badge, the channel with its
playlist, and — when the channel has gone from the playlist — "Channel missing",
with Clear still offered so a dead row cannot sit there unseen.

**Clearing.** Clear on any row, Clear league on a league header, and **Clear
all** at the top of the list behind a confirm that names what will go ("32 team
channels, 3 series channels and RedZone"). Each action is one `_save()`, so the
household sees the same list the next time it syncs.

```
Team channels (32)                         Clear all
NFL                                       Clear league
 San Francisco 49ers   →  San Francisco 49ers HD      Clear
 Seattle Seahawks      →  Seattle Seahawks            Clear
NBA
 Portland Trail Blazers →  Portland Trail Blazers     Clear
Series channels (3)                        Clear all
NFL RedZone           →  NFL RedZone 8              Clear
```

**Sync.** Removals travel. `_mergeEntries` drops a key that one side removed and
the other left untouched (`inBase && same(theirs, base)`), so a Clear in the
living room lands on the bedroom TV; if the other TV changed that row in the
meantime, its change wins and the Sync screen reports the conflict, the same
rule as every other picks entry.

**Scope.** Clear all touches `teams` only. Game picks (`events`, seven-day life)
and `rejected` (this TV's twelve-hour declines) are not "always" choices and are
left exactly as they are.

### What a proposal is

1. Names are compared as token sets using helpers the app already has.
   `normalizedChannelTokens` (`lib/utils/channel_name_matching.dart`) drops a
   leading region tag and pure quality/format markers, so
   `SPT | San Francisco 49ers HD` reduces to `{SAN, FRANCISCO, 49ERS}` — note
   that `normalizeSportsName` alone only folds case and punctuation and would
   leave `HD` in place. `SportsChannelMatcher._teamPhrases` gives the phrases a
   team may be called by: full name, nickname, abbreviation, plus the club-marker
   and short-code aliases the matcher already builds (`49ers`, `SF`, `SFO`).
   A proposal requires the channel's token set to **equal** one of those phrases
   after at most two trailing **provider decorations** are dropped — never
   substring, never fuzzy. The decoration set is closed and lives beside the
   proposal code, not in `_qualityTokens` (channel linking shares that one):
   `VIP`, `BACKUP`, `BKP`, `ALT`, `ALTERNATE`, and a pure trailing number (which
   is how `… 2` and `… 24/7` come off).

   Only words that mean *another copy of this channel* are in that set. `Live`,
   `Plus` and `Feed` mark a different feed — often one showing something other
   than the game — so `San Francisco 49ers Live` is not the team's channel and
   is left for hand search rather than mapped.

   Trailing only, and bounded, so a talk show cannot pass: `San Francisco 49ers
   VIP`, `San Francisco 49ers Backup 1` and `SPT | San Francisco 49ers HD` all
   reduce to the team, while `49ers Talk`, `Niners Rewind` and `49ers vs
   Seahawks` keep a word that is not decoration and are not proposals. The
   unstripped token set is tried first, so a name that genuinely ends in one of
   those words still matches itself; the review row always shows the channel's
   full name, so a VIP or Backup copy is visible before it is applied.
2. Ambiguity fails closed: a bare `Panthers` with no league evidence is not
   proposed for the NFL team (two leagues have one), and a channel whose category
   names the league is preferred when it does. A team with no exact match simply
   has no proposal.
3. Duplicates collapse to one channel per team, preferring: the preferred
   playlist (`getSportsPreferredPlaylistId`), then non-SD over SD, then the
   provider's own order (there is no channel-number field to sort by).
4. Scope: channels from `playlist.sportsMatchChannels`, minus playlists the
   viewer excluded from sports matching (`sportsSearchExcludedPlaylistIds`) —
   a mapping is a sports suggestion like any other. (If an existing mapping
   later points into an excluded playlist it still wins; see Phase 2.)

## Where the cost actually is

Measured on the desktop host with a throwaway harness (name-only matching, no
guide rows, so this is the floor of a pass):

| Channels | `prepare` (index) | 120 fixtures, first pass | second pass |
|---|---|---|---|
| 6,012 | 203 ms | 59 ms | 1 ms |
| 20,012 | 394 ms | 68 ms | 1 ms |

Per-fixture scoring is about 0.5 ms and hardly moves with the channel count, so
"matching is slow because it scores every game" is not what the viewer feels.
What they feel is the **reload**, and the cause is answered-state lifetime:

- `SportsBrowseCache` keeps a completed board for 60 minutes, and only trusts
  its guide-discovered events when `cached.guideVersion == _guideVersion`.
- The "already checked" set the batch plan is built from is
  `_matchSession.checked` (`_checkedGames`), restored with that snapshot — so it
  dies with the process and expires with the window.
- `_matchVisibleGames` then rebuilds every visible fixture into batches
  (`SportsMatchBatchPlan(alreadyComplete: _checkedGames)`), and after any guide
  revision `discoveryPending` forces a whole-day `discoverGuideEvents` scan on top
  of that.

A mapping is the only answer that survives all three: cache expiry, a guide
revision bump, and an app restart. That is where its reload value comes from,
and it only lands if the pass consults mappings — which is why Phase 2 is scoped
as an answered-skip, not a `matchDay`-only short-circuit.

**Reload measurement (before Phase 2 is built).** On the TV, with
`flutter run --profile` or `adb logcat -s flutter | grep IPTV_SPORTS`, record one
cold open and three reloads: after ~5 minutes, after ~61 minutes, and after an
EPG refresh.

| Log line | Read it for |
|---|---|
| `restore hit=` | whether the board was reused at all |
| `pass=start` / `pass=refresh` | whether a pass ran on arrival |
| `batch=done events=… ms=…` | per-fixture work actually spent |
| `guide=search … ms=`, `worker=… ms=` | discovery and worker cost |
| `guide_prepared ms=`, `programme_index … ms=` | index cost, which no mapping shortens |

| Reload evidence | Verdict |
|---|---|
| `restore hit=false` plus several `batch=done` | the win is answered-state lifetime: the batch-plan skip is the fix |
| `restore hit=true` but discovery dominates | the discovery gate is the fix; batches alone would not have helped |
| `batch=done` totals under ~300 ms per reload | nothing here is worth building for speed; keep Phase 2 for the marker only |
| `batch=done` totals ~1 s or more on a 100+ fixture day | answered-skip is justified, and it must cover the batch plan and the discovery gate |

## Phase 1 — the mapping screen (ships alone)

Everything above, no matcher change. Cards behave exactly as today, except that
a team pick now exists without anyone opening a game, so mapped games rank their
channel first through the *existing* pick path.

Touches: `sports_channel_matcher.dart` (two writers + one reader),
`sports_screen.dart` (options row), new `sports_team_mapping_screen.dart`,
`l10n` strings + fixture, tests.

Tests: proposal exactness (a `49ers` channel proposes; `49ers Talk` and
`Niners Rewind` do not); duplicate collapse order; ambiguity fails closed;
apply writes `league:team` keys, bumps `decisionsRevision`, survives a reload and
a sync merge round-trip; Cancel writes nothing; Clear on a row, Clear league and
Clear all write the expected removals (Clear all leaves `events` and `rejected`
intact); a removal merged against an untouched peer stays removed.

## Phase 2 — the answered-skip and the card marker (ships alone)

An event is **answered** when it has a mapped team feed that still resolves to a
live channel, or its evidence identity is already completed in the session, or it
has a game/series pick. Answered events are skipped at three layers, in order
from cheapest to most expensive:

1. **The batch plan** (`lib/services/sports_match_batch_plan.dart`). `pending()`
   already skips `alreadyComplete`; mapped and picked keys join that set, so a
   reload stops rebuilding them into batches. This is the layer that fixes the
   reload, because it is reached before any scoring happens.
2. **The discovery gate** (`sports_screen.dart`'s `_matchVisibleGames`): when
   every visible fixture is answered, `discoveryPending` must not force a
   whole-day `discoverGuideEvents` scan. A guide revision bump then costs a
   restore plus the answered set, not a day scan.
3. **`matchDay` itself** (`sports_channel_matcher.dart`, the per-fixture loop
   where `picks.channelIdFor(g)` is added at confidence 1000 and scoring
   continues): emit the rows and skip name-group and guide scoring. Rejections
   are checked first (`rejectedKeysFor`), so the card's "not this channel" still
   beats the mapping, and a mapping whose channel has gone falls through to
   ordinary matching.

Presentation: a new `MatchReason.teamFeed` — `isConfident` and `isStickyEvidence`
true, `shortLabel` "Team channel", `evidenceRank` immediately below `pick` and
above `name`. The card and the picker show it, so a mapped game never looks like
an unexplained choice. Both mapped sides emit both rows, home first, which is
where Phase 3's swap gets its two feeds. `automaticSportsMatches` keeps
`MatchReason.pick` rows from excluded playlists today; that check extends to
`teamFeed` so a mapping is never filtered by a playlist-wide rule.

Answered-via-mapping is durable; answered-via-session keeps today's 60-minute
window. That difference is the point: the reload after a cache expiry, a guide
bump or an app restart is the one the viewer notices.

Touches: `sports_match_batch_plan.dart`, `sports_screen.dart` (answered set and
discovery gate), `sports_channel_matcher.dart`, `utils/sports_automatic_scope.dart`,
`l10n`, the picker's row label, tests.

Tests: with a mapping and no browse snapshot, the pass batches nothing and runs
no discovery; unmapped fixtures still batch; an answered board after a guide
revision bump does not trigger `discoverGuideEvents`; a mapped fixture returns
its feed rows without consulting name groups (a channel list that would otherwise
match a different channel, and a guide stub that fails if queried); a rejection
beats the mapping for that game and matching resumes; a mapping pointing at a
deleted channel falls back to ordinary matching; both sides mapped emits two rows
in home-first order.

## Phase 3 — the feed swap (ships alone)

With both sides mapped, a game has two feeds. In the player's scores panel
(`lib/screens/player_screen.dart`, `_playScoreGame` already rebuilds the match for
the picked game), the watched game gains one row:

```
Feeds   49ers ▸ Eagles
```

Choosing the other feed re-tunes playback to that channel and updates
`_watchedGameChannelId`. It is **session-only**: no `pickForGame`, because a game
pick outranks team feeds and would freeze the swap for that fixture forever.
Teams with one mapped side get no row. When only one side is mapped, the row
still offers the game's other confident matches — the same toggle keeps working
for teams the exercise missed.

Touches: `player_screen.dart` (panel row + re-tune), `l10n`, tests.

Tests: the row appears only with two feeds; switching plays the other channel and
switching back returns; no persisted pick is written; one mapped side falls back
to the game's other confident matches.

## Each phase stands alone

| Phase | Needs the others? | Value if it ships alone |
|-------|-------------------|-------------------------|
| 1 | No | Mapped teams win their games; no reload saving on its own |
| 2 | No (works with hand picks too) | Answered fixtures are not re-batched or re-discovered on a reload; mapping is visible on the card |
| 3 | No (uses whatever feeds exist) | Swap between mapped feeds mid-game |

Phase 2 is worth doing even if nobody ever runs the exercise: a hand pick answers
a fixture the same way, and a completed session check already does.

## Left to the builder

- Expose `_teamPhrases` for the screen (a public accessor or a thin copy in a
  shared helper), since it is private to the matcher today.
- Where the league-evidence rule for ambiguous names lives (channel category
  first, playlist name second).
- Screen styling, loading/progress states, and whether leagues are listed
  lazily or all at once.
- Whether the roster fetch reuses `SportsStandingsService` directly or a thin
  cached wrapper; keep it cancellable when the screen closes.
- The panel row's key bindings in Phase 3 (must not collide with the scores
  panel's existing navigation).
- Test fixtures: a fake channel list with team-named channels, a fake roster,
  and a guide stub that fails on use for the Phase 2 fast-path test.

## Calls made in this doc (check while reading)

- Mappings live in the existing `teams` map, not a new `feeds` map plus a third
  precedence tier and a new sync shape.
- Strict equality only; ambiguity fails closed rather than guessing.
- Rejection beats a mapping (a per-game statement outranks a per-team default).
- A mapping outranks the playlist-exclusion rule once it exists; the exclusion
  only keeps proposals from being *made* in excluded playlists.
- Phase 3's swap is not persisted — persistence would fight `channelIdFor`'s
  ordering.
- Phase 2 is an answered-skip over the batch plan, the discovery gate and
  `matchDay`, in that order, because the reload cost is answered-state lifetime
  rather than per-fixture scoring.
- Reload speed is measured before Phase 2 is built, against the thresholds in
  "Where the cost actually is"; if `batch=done` stays under ~300 ms per reload,
  Phase 2 shrinks to the card marker.
- Clear all covers team, series and RedZone rows together (one idea: a channel
  that is always this), and leaves game picks and rejections alone.
- The mapping screen, not Settings, owns clearing: Settings would need the same
  roster and channel lookups the screen already does.
- No CHANGELOG entry for this doc; entries come from the release cut.
