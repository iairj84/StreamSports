# Team-channel mapping, Phase 1 — implementation plan

Companion to `docs/superpowers/specs/2026-12-04-team-channel-mapping-design.md`,
Phase 1 only: the stored mapping, the proposal engine, the mapping screen, and
clearing. Phase 2 (the matcher short-circuit and the "Team channel" marker) and
Phase 3 (the playback feed swap) are out of scope here and get their own plans.

Status: for review — nothing built.

Each task is one commit and leaves the tree green on its own.

## Ground rules

- No matcher change. A mapping wins its games through the existing pick path
  (`channelIdFor` → `MatchReason.pick` at confidence 1000), which is already how
  a hand pick behaves. Phase 1 therefore still scores every fixture; it only
  makes the decision come out right.
- Phase 1 does not shorten a reload on its own. Measured cost is answered-state
  lifetime, not per-fixture scoring (spec, "Where the cost actually is"): the
  session's checked set dies with the process and expires after 60 minutes, and a
  guide revision forces a day scan. Phase 1's contribution is that a mapping is a
  permanent answer. Consuming it is Phase 2's answered-skip over the batch plan
  and the discovery gate; Task 5 records the reload baseline those thresholds are
  judged against.
- Storage is `SportsChannelPicks.teams`, keyed `leagueId:teamId`. No new
  preference key, no sync-shape change: `keySportsChannelPicks` is already
  `SyncKeyKind.jsonEntries` (`lib/services/sync_merge.dart`).
- New UI strings are English, and every one of them goes into
  `test/fixtures/l10n_untranslated.txt` in the same commit, or `l10n_parity`
  fails.
- D-pad first: every row reachable with the arrows, OK activates, Back leaves
  without writing.
- No new dependencies. The only network on the screen is the existing roster
  fetch, and it must be cancellable when the screen closes.
- Run `python3 tools/preflight.py <changed test files>` while working. The full
  suite comes from CI's four shards on the release commit, not from a local
  shard run.

## Task 1 — team-feed writers on `SportsChannelPicks`

Files: `lib/services/sports_channel_matcher.dart`,
`test/sports_channel_picks_test.dart`.

- Add to `SportsChannelPicks`, beside `pickForTeam`:
  - `Map<String, String> feedsOf(String leagueId)` — team key → channel id for
    one league (the screen's "already mapped" state).
  - `Map<String, String> allFeeds()` — every non-game entry in `teams`, so the
    screen can list team rows, series rows (`league:*`) and `redzone` together.
  - `Future<void> setTeamFeeds(Map<String, String> byTeamKey)` — one
    `_reloadBeforeEdit()` and one `_save()` for a whole league's apply.
  - `Future<void> clearTeamFeeds(Set<String> teamKeys)` — same shape for
    clearing, and it must not touch `events` or `rejected`.
- Keys stay in the `teamKey`/`seriesKey`/`redzone` formats the matcher already
  writes, so `channelIdFor` needs no change and `decisionsRevision` bumps as it
  does for any other pick edit.

Tests — extend `test/sports_channel_picks_test.dart`: a batch write survives a
reload and reads back through `feedsOf`/`allFeeds`; `channelIdFor` returns the
batched channel for both teams of a fixture; clearing one key leaves the other
league's and the series/RedZone entries alone; clearing does not drop
`rejected`; a stale instance still cannot clobber another route's newer write
(the existing reload-before-edit test shape, extended to the batch call).

Done when: `flutter test test/sports_channel_picks_test.dart` is green.

## Task 2 — the proposal engine

Files: new `lib/services/team_channel_proposals.dart`,
`lib/services/sports_channel_matcher.dart` (expose the team phrases), new
`test/team_channel_proposals_test.dart`.

- Expose `_teamPhrases` for non-matching callers (`SportsChannelMatcher`
  currently keeps it private): a public `static List<String> teamPhrases(
  SportsTeam t, {bool college, bool soccer, bool shortCodes})` that forwards to
  it, rather than renaming every call site.
- Pure, synchronous, testable without Flutter:

  ```dart
  List<TeamChannelProposal> proposeTeamChannels({
    required SportsLeague league,
    required List<SportsTeam> teams,
    required List<Channel> channels,
    Set<String> excludedPlaylistIds = const {},
    String? preferredPlaylistId,
  });
  ```

  `TeamChannelProposal` carries `team`, `channel`, and the matched `phrase`.
- Matching rule, exactly as the spec's "What a proposal is": token sets via
  `normalizedChannelTokens`; equality against a phrase; at most two trailing
  provider decorations dropped from a closed set (`VIP`, `BACKUP`, `BKP`, `ALT`,
  `ALTERNATE`, `FEED`, `MAIN`, `24/7`, `PLUS`, `LIVE`, a pure trailing digit);
  unstripped equality tried first. No substring, no fuzzy.
- Ambiguity: a one-token phrase is proposed only when the channel's group or
  playlist name carries the league (`NFL`, `NBA`, `MLB`, `NHL`, `NCAAF`, …) or
  the group names the team; otherwise it is left for hand search.
- Duplicate collapse: preferred playlist, then non-SD over SD, then the
  provider's own order.
- Skip channels from `excludedPlaylistIds`.

Tests — `test/team_channel_proposals_test.dart`, fixture lists rather than
widgets: `San Francisco 49ers` proposes; `San Francisco 49ers HD`,
`San Francisco 49ers VIP`, `San Francisco 49ers Backup 1`,
`SPT | San Francisco 49ers` all propose; `49ers Talk`, `Niners Rewind`,
`49ers vs Seahawks`, `49ers Postgame Live` do not; a one-token phrase without
league evidence is not proposed; duplicate collapse picks the preferred
playlist and then non-SD; an excluded playlist's channel is never proposed.

Done when: `flutter test test/team_channel_proposals_test.dart` is green.

## Task 3 — the mapping screen and Apply

Files: new `lib/screens/sports_team_mapping_screen.dart`,
`lib/screens/sports_screen.dart` (one row in `_openOptions()`),
`test/fixtures/l10n_untranslated.txt`, new
`test/team_channel_mapping_screen_test.dart`.

- Entry: a `SportsChoice` in `_openOptions()` — "Team mapping", subtitle "Propose
  a channel for every team" — opening the new screen. Wording stays English like
  the other Sports options.
- Screen layout follows `sports_league_manager_screen.dart`: the league list from
  the same set the league manager shows, one league expanded at a time, a header
  line ("NFL — 31 of 32 mapped"), then rows.
- Rosters: `SportsStandingsService.teamDirectory(league)` on demand, cached by
  the service; a fetch failure shows "Couldn't load teams" with Retry and leaves
  the screen usable (already-mapped rows still appear from storage).
- Rows: team badge (reuse `SportsLogo` as the league manager does), the proposed
  channel with `CachedChannelLogo` and its playlist name, "Nothing found" when
  there is no proposal, and buttons **Change** / **Skip**. Already-mapped teams
  show their stored channel instead of a fresh proposal.
- Change opens a channel search over `playlist.visibleLiveChannels` (substring on
  the name, `CachedChannelLogo` rows, one OK to choose). Do **not** fake a
  `SportsGame` to reuse `SportsChannelPickerDialog` — it requires a real fixture
  and would invent one.
- Apply all: collect the league's non-skipped rows into one `setTeamFeeds` call,
  then pop with a result. Before popping, no per-row writes.
- Back/dispose cancels the roster fetch and writes nothing.

Tests — `test/team_channel_mapping_screen_test.dart` with a fake standings
source and a small channel list: proposals render for the league; Skip removes
a row from the apply set; Change replaces the channel; Apply all writes exactly
the expected `leagueId:teamId` keys in one pass; Back writes nothing.

Done when: `python3 tools/preflight.py test/team_channel_mapping_screen_test.dart
test/team_channel_proposals_test.dart test/sports_channel_picks_test.dart`
passes.

## Task 4 — clearing what is already mapped

Files: `lib/screens/sports_team_mapping_screen.dart`,
`test/team_channel_mapping_screen_test.dart`, `l10n` fixture.

- A "Saved mappings" section above the league list, built from
  `SportsChannelPicks.allFeeds()`, grouped: Team channels, Series channels, NFL
  RedZone. Each row carries the team badge (series/RedZone use the league's),
  the channel with its playlist, and **Clear**.
- Clear on a row, Clear league on a league group header, and Clear all behind a
  confirm that names the counts ("Clear 32 team channels, 3 series channels and
  RedZone?"). Each action is one `clearTeamFeeds` call.
- A mapping whose channel is no longer in the channel list reads "Channel
  missing" and can still be cleared.
- Clear all must leave game picks (`events`) and `rejected` untouched.

Tests: extend the screen test — clear one row, clear a league group, clear all
with the confirm accepted and declined; "Channel missing" row still clears;
`getSportsChannelPicks()` afterwards still contains `events`/`rejected` when
they were present before. Plus a `sync_merge` case: a removal merged against an
untouched peer stays removed.

## Task 5 — hand-off back to the hub, docs, manual pass

Files: `lib/screens/sports_screen.dart`, `README.md`, `docs/NOTES.md`.

- The screen reports no result. Sports reloads the picks and rematches once
  (`_rematch()` / a `_load()` with the existing scope guard) when the screen
  closes, so applied *and* cleared rows both reach the cards without reopening
  the hub. A visit that changed nothing costs one pass that the batch plan finds
  already answered.
- README: one line under the sports features for team channels and where the
  exercise lives.
- `docs/NOTES.md`: why the mapping reuses the pick map, why proposals are strict
  with a closed decoration set, and why clearing lists every entry in `teams`.
- Manual pass on a TV with the provider that has team channels. Checklist, D-pad
  only, on a real playlist:

  - [ ] Sports options lists **Team mapping**; it opens and lists the chosen
    team-sport leagues with an "N of N mapped" count.
  - [ ] NFL opens and lists the roster; a team with a dedicated channel shows
    it with the playlist name, one without says "Nothing found".
  - [ ] A channel called "… Live", "… Plus" or "… Feed" is not proposed for
    that team.
  - [ ] **Change** opens the channel search, typing filters it, OK opens the
    keyboard, and the chosen channel stays in the row.
  - [ ] **Apply all** closes the screen; an upcoming NFL card opens that team's
    channel (the player's info names it), and reopening Sports keeps it.
  - [ ] **Skip** then Apply leaves that team unmapped: re-running the league
    proposes it again.
  - [ ] Back on the chooser, the saved list shows the league's rows under its
    name; **Clear** on one row drops it, and the card falls back to ordinary
    matching after returning to Sports.
  - [ ] **Clear league** removes only that league; another league's rows stay.
  - [ ] **Clear all** names the counts first; accepting removes team channels,
    series channels and RedZone, and a game pick set with "Always for this
    game" survives.
  - [ ] A mapping whose channel was removed from the playlist reads "Channel
    missing" and still clears.

  Record the result (pass, or the row that misbehaved) in the delivery message.
  A mapping that never got looked at on a real channel list is unverified.
- Reload baseline for Phase 2, same session: one cold open and three reloads
  (~5 minutes, ~61 minutes, and after an EPG refresh), with
  `adb logcat -s flutter | grep IPTV_SPORTS`. Record `restore hit=`, `pass=`,
  `batch=done events=… ms=`, `guide=… ms=`, `guide_prepared ms=`. These are the
  numbers Phase 2 is built against — or dropped for.

Done when: `python3 tools/preflight.py` (no test files) is green, the manual pass
is recorded, and CI's four shards on the release commit are green.

## Out of scope, on purpose

- The answered-skip in any layer — `SportsMatchBatchPlan`, the discovery gate in
  `_matchVisibleGames`, or `matchDay` — plus the `MatchReason.teamFeed` marker and
  its card label: all Phase 2.
- The playback feed swap: Phase 3.
- Per-viewer mappings, guide-derived proposals, or auto-applying without the
  exercise (spec's non-goals).
- Settings-screen mirrors of the mapping UI: the screen owns it.
