# Roadmap

Planned work, newest thinking first. Nothing here is a date or a promise; it is
where the next changes are heading and what already constrains them.

## Removing a device from a sync (not started, 0.2.188)

A device can only free its own slot today: `DELETE /api/sync/<id>/device` drops
the caller's row, and "Devices on this sync" has no remove button. A TV sold, a
phone wiped, a tablet handed on — each keeps its slot until it is silent for 30
days, and the cap of ten counts them.

Wanted: a `Remove` action on every other row of "Devices on this sync".

What constrains it:

- Every device holds the same household secret, so a removed device still has
  it. Its next round enrols it again on a free slot. Removing a row is not, by
  itself, keeping a device out.
- To keep it out, the store needs either a refused list of slot hashes, or a new
  household secret after the removal, which makes every remaining device join
  again with a code.
- The refused list is the cheap one: the device id is stable, so its slot hash is
  stable, and a `403` with a named error ("This device was removed from the
  sync") keeps it out without touching the others. It needs pruning — drop the
  hash 30 days after the slot went.
- The removed device should say so on screen, not quietly rejoin.

Ranked: the remove row with the refused list first, the wording on the removed
device second, rotating the household secret a separate later decision.

## Catch-up: the playhead model (design, nothing built)

Design and plan: `docs/superpowers/specs/2026-12-05-catchup-playhead-design.md`.

Catch-up today is a URL trick with two buttons: the request is the programme,
the guide keeps one hour of past and the database two, so a seven-day archive
is three actions deep at best. Vesper's model — a session is one channel plus
a wall-clock time, and a request is just the chunk of that timeline being
played — is what makes seeking, continuing past a programme end, resuming and
a day view fall out instead of each being a special case.

Ranked, because the order is the plan:

1. **Correct requests, no UI.** A URL builder with a kind enum, the server
   clock from `server_info` for timeshift paths, a native finite mode so a
   finished recording stops replaying itself, and one `.ts` retry when the
   first request fails. Nothing visible changes; a wrong timezone, a `.ts`-only
   panel and a self-repeating recording are fixed.
2. **The session.** `CatchupSession` beside the existing `urlOverride` (no
   synthetic channel), continuation from the playhead, the 90-second live edge,
   the expired-window message, and the player's clock / behind-live / skip
   readouts.
3. **The reachable past.** Per-id EPG retention, a three-hour default guide
   window, one day-and-time menu that re-anchors it, dimmed ended programmes
   with a replay mark, and past blocks routed through the session.

There is no fourth stage: resume places, the `.ts` seek policy, the back buffer
and a scrub bar are deliberately not planned. The first draft also had a
Left-at-the-edge window shift beside the menu; the second pass cut the gesture
and kept the menu, because the anchorable window is the mechanism and the edge
is the expensive trigger. The spec's "Second pass: the cuts, and why" has the
reasoning, including the upstream machinery this fork does not need (transient
channel ids, container learning, Dispatcharr detection, pause-as-timeshift).

Do stage 1 first even though nothing shows: it is the only stage that needs a
provider probe, and every later stage assumes its URL is right.

## Team-channel mapping: the ranked follow-up list (0.2.155)

Ranked by what most puts 0.2.155's value at risk first, then the planned work,
then polish. Nothing started.

### 1. Device pass on the whole mapping story — verification, not a feature

Phases 1–2 and the both-feeds dialog have only ever run in widget tests. Worth
doing: the mapping screen's names/fold, Apply/Skip/Clear, an already-mapped card
on a cold open, Live/Plus/Feed not being proposed, which feed the dialog focuses
first on a remote, and the reload measurement the design gates on
(`restore hit=`, `pass=`, `batch=done`, `guide=`). That measurement decides
whether Phase 2's speed story is real or whether it is "the marker only" — and
right now nobody has seen any of this on a TV.

### 2. Settle the both-feeds choice against "no persisted pick"

Real collision, worth doing first among the code items. The dialog as shipped in
0.2.155 saves the answer with `pickForGame`, but the spec says Phase 3's swap
must not persist a pick because "a game pick outranks team feeds and would
freeze the swap for that fixture forever". As built, one tap on the dialog
freezes that fixture: the swap could never move it, a later re-mapping of that
team would be ignored, and the card changes from "Team channel" to "Your
pick". Either the choice becomes a separate, session- or feed-level preference,
or the spec's rule changes — but shipping Phase 3 on top of 0.2.155's
behaviour produces a game that cannot be switched.

Status: released in 0.2.156 — the choice is session-only now. The spec text
still states the rule this item reconciles.

### 3. Phase 3: the feed swap in the player's scores panel

Planned, now higher value. The dialog forces the choice before kick-off, and a
wrong guess currently has no in-play remedy — exit, hold the card, open the
full menu. One "Feeds 49ers ▸ Eagles" row re-tuning playback is the design's
escape hatch and the reason both mapped sides emit rows at all.

Status: released in 0.2.158 — the scores panel shows a Feeds row for the game
being watched, and OK on that game's card switches feeds.

### 4. The hold-OK menu should list both mapped feeds

An answered game has no scored rows, so `_openGame` passes a single `titleMatch`
and the picker shows one feed with no alternatives, including the other mapped
side. Passing `_rowsFor(game)` makes the menu the natural "change my answer"
path and closes the plan's own open item about pickers for mapped games.

Status: released in 0.2.156, with #2's change.

### 5. Say which feed the card is showing when there are two — new

Before the ask, the both-feeds card and hero show the home channel as if it were
the answer. "Two feeds · Choose", or the team name next to "Team channel",
means the card stops implying a decision the viewer has not made. Cheap, and a
direct consequence of 0.2.155.

Status: released in 0.2.157 — the card footer and the hero box say "Two
feeds · Choose" until the question is answered, and then keep naming the feed
that is playing.

### 6. Propose only teams that actually play — new

The exercise's whole point is removing ~120 rows of manual labour; proposing the
teams in the visible/next window (plus an "all followed teams" switch) turns a
league scan into a dozen reviewed rows, with the same strict-equality rule.

Status: released in 0.2.159 — the exercise lists the teams with a fixture in
the next three days plus any saved mapping, offers a "Show all N teams"
toggle, and reads its four fixture days at once.

### 7. A "wrong channel" exit in the moment — new

Today a bad mapping is only fixable in the mapping screen (or by an unrelated
reset). One action in the picker — "Use the other feed" / "Stop using this
team channel" — covers the case the marker exists to make visible.

Status: released in 0.2.159 — a row that came from a team mapping carries
"Stop using this team channel" in its hold-OK menu, which clears that team's
saved channel, rejects the channel for this fixture so matching cannot hand it
straight back, and leaves the picker's Undo in place so a mis-tap can put the
mapping back for every future game. "Use the other feed" was #3's swap,
shipped in 0.2.158. A rejection and a stop share one Undo slot, so Undo always
reverses the newest change.

### 8. Show mappings that no longer resolve — new

A mapping whose channel left the playlists, or that was synced from another TV's
playlist, falls back silently: the tested behaviour is right, but invisible. A
"needs a channel" row in the mapping screen's saved section makes "why is this
game not on the team channel" answerable without a log.

### 9. Don't prime the guide for a fully answered batch — new, measurable

`matchDay` still runs its batch-wide title query once even when every fixture is
a mapped feed (the Phase 2 test saw one query for a fully mapped fixture).
Skipping it when the batch holds no unanswered game is a real, easily measured
cut on the reload path Phase 2 was built for.

### 10. Carry the team on the match, not in `detail` — Phase 3 prereq

`ChannelMatch.detail` is a display string holding the team name; the dialog
works around it by reading picks directly, but the swap needs to know which row
is home and which is away. A team id field keeps Phase 3 from string-matching a
label.

### 11. Coverage meter and undo on the mapping screen — new

"12 of 32 mapped, 3 without a channel" tells the viewer whether running the
exercise on another league is worth it, and one undo for Clear all/Apply matters
because these rows are household-wide and synced — a mistaken Clear all across
five leagues is slow to rebuild.

### 12. Documentation truth-up — cheap

The team-channel spec still reads "Status: awaiting approval (nothing built)"
while Phases 1–2 are built and shipped, and neither doc mentions the
both-feeds dialog. Reconciling it with #2's decision is what keeps the next
session from re-deriving the rules.

If only one thing is done next, it is #1: everything above is a judgement made
from tests rather than from a TV. #2 is the one to fix before #3 ships, not
after.

## Release channels: beta first, then promote (shipped)

Two channels share one build. Every cut ships from the `beta` branch as a
prerelease tagged `v<version>-<build>`, plus the rolling digit-free
`beta-latest` mirror (`StreamSports-early.apk`, deliberately not GitHub
latest) that testers on the Early channel are offered. The next step below
is done:

- **beta** — early builds, published exactly as now: a prerelease per version
  and the `beta-latest` mirror.
- **main** — stable builds. A beta that has survived a week of real use is
  promoted into main, and the app's normal "new version available" prompt serves
  it.

Promotion reuses the APK that was already published, so the stable download is
byte-for-byte the tested build and keeps the same SHA-256. Adding a stable
mirror release mirrors how `beta-latest` works; it must stay digit-free for the
same reason, because the updater ranks candidate releases by the build number in
the tag.

### In the app

**Settings → Devices & app → App updates** gains a channel choice:

- **Stable only** (the default): only main promotions are offered. A user who
  never opts in is never prompted for a beta.
- **Include early builds**: the newest beta is offered as well, using the same
  download/install flow.

The updater currently asks GitHub for the newest release and ranks candidates by
the build number parsed out of the tag (`lib/services/app_update_service.dart`).
That is enough to ignore `beta-latest`, but not enough to tell a beta from a
stable build of the same version, so the channel has to come from the release
itself — the prerelease flag, or a `stable-latest` mirror asset — rather than
from the version string. Store the preference with the other update settings and
keep the hourly check reading only the channel the user chose.

### Constraints to keep

- One application ID and one `versionCode` stream. A device on beta must not be
  offered a stable build with a lower build number, so promotion never rewrites
  the build number and never re-publishes older bytes.
- Keep the existing tags and assets intact: the Downloader code `1976156` and
  `.../releases/latest/download/StreamSports-beta.apk` are already published and
  cannot be repointed.
- Do not add side-by-side installs (a second application ID) for this; two
  channels over one app is the whole point.
- The release notes name the channel, so a user can tell from the prompt whether
  a build is early or promoted.

### Open naming question

The early channel is called beta today. If a third, rougher tier is ever added as
alpha, the stable channel stays **main** and the opt-in keeps meaning "offer me the
early builds", not "offer me alpha as well".
