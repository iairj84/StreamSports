# Station view: one guide row per service, with a failover list

Status: implemented. Stage 1 (stations, failover walk, undo) shipped in
0.2.134-0.2.135; stage 2 (the collapsed guide row, feed count, star and
resume resolution) follows it. docs/NOTES.md, "Stations" and "Station rows",
has the decisions taken while building.

## Intent

Two enabled playlists that carry the same services produce two of everything:
`ESPN`, `ESPN *`, `SPT | ESPN`, another provider's `ESPN`, plus a `ESPN BK`
that is plainly the same channel under a different suffix. The guide lists each
copy as its own row, so Live TV is longer than it should be and the viewer has
to remember which copy of a channel actually works today.

The goal is a consolidated guide that collapses those copies into one row per
service, and — because a merged row must still play something — a preferred
feed with a fallback list that walks to the next member when the current one
stalls or dies.

This is deliberately **not** about programme titles (`NCAAF - MIA vs LOU` vs
`Miami vs. Louisville`) or group titles (`NCAAF` vs `College football`). See
"What I'd cut".

## What exists today

Worth stating plainly, because most of the failover half is already built:

- **One-to-one channel links.** `StorageService.getChannelLinks(playlistId)`
  stores `rawId → (playlistId, rawId)` per playlist; `ChannelLinkingScreen`
  edits them; `planAutoPairLinks` seeds them across playlists by exact
  `canonicalChannelKey` and to a provider's own backup copy (`ESPN` →
  `ESPN *`) via `channelNameCore`. A link does two jobs: it usually names a copy
  of the same service, but it can just as well pair two different channels
  (`ESPN` → `ESPN2`, a provider's overflow feed). Stations must not take the
  second kind away.
- **Buffering failover.** `BufferingFailoverWatcher` counts stalls ≥3s, two
  inside ten minutes; `PlaybackService._onHealthChanged` then plays the linked
  channel, announces the switch and offers Undo. The
  `_autoFailoverFromId/_autoFailoverToId` guard stops two struggling feeds
  bouncing.
- **Permanent-error knowledge.** `isPermanentPlaybackError` already classifies
  401/403/404/410/429, but only backup *servers* consult it.
- **Preferred playlist.** `getSportsPreferredPlaylistId` ranks Sports
  suggestions only. It decides nothing anywhere else today.
- **Favourites** are a viewer-namespaced `Set<String>` of composite
  `Channel.id`s. **Resume** is `keyLastChannelId` plus
  `nox_last_position_<channelId>`. Both key off `playlistId::rawId`.
- **No channel numbers.** The guide numbers rows by position, so there is no
  numbering space for a merge to reconcile.

So the new work is: a station that holds *many* members, a guide that shows one
of them, and a failover list that walks.

## Goals

- One guide row where several members are the same service, in merged browse.
- That row plays a sensible feed without the viewer choosing, and moves to the
  next member when the current one stalls or refuses to open.
- Favourites and resume keep working for every member, before and after a
  collapse.
- No silent loss: splitting a station must be one action, and a wrong merge must
  never remove the only working feed from reach.

## Non-goals

- Merging programme rows across providers into one guide cell.
- Merging group titles, or reorganising groups by league/sport.
- Bitrate probing to pick a "better" feed.
- Any cross-device or server-side station catalogue.

## Anti-goals

These count as failure even if the feature works:

- A station that hides a channel the viewer can no longer find anywhere.
- A station whose row plays a feed with no programme data when another member
  had it.
- A merge the viewer cannot undo.
- A station merge that quietly overrides, or drops, a link the viewer made on
  purpose.
- A catalogue rebuild that changes station membership behind their back.

## Approaches considered

1. **One-to-many links, guide unchanged.** Replace the single link with an
   ordered list per channel and walk it on stalls. Small and safe, but the
   duplicates stay on screen — it is the failover half without the point.
2. **Station layer collapsing the guide.** A station is an ordered member list;
   the guide renders one row per station in merged browse; the player receives
   the members. Larger, touches the guide, delivers what was asked.
3. **Same provider only.** Collapse copies within one playlist, leave
   cross-playlist to today's links. Smaller blast radius, but it does not solve
   the two-provider case that started this.

**Chosen: 2**, staged. Stage 1 is approach 1's storage and failover walk, which
stage 2 needs anyway; stage 2 adds the collapsed row. Approach 3's caution is
kept as a seeding rule rather than as the whole design.

## The station

A station is an ordered list of members that share one display identity.

```
Station {
  id: opaque, stable string      // never a channel id; survives members leaving
  members: List<ChannelRef>      // ChannelLink's (playlistId, rawId) shape, reused
  blocked: Set<String>           // pair keys the viewer split apart
  manual: bool                   // viewer edited membership; auto-seeding leaves it alone
  dismissed: bool                // "these are not the same channel"
}
```

- Storage: one JSON blob of `List<Station>` in prefs, device-wide (stations span
  playlists, so per-playlist storage is the wrong shape). It rides the existing
  device-transfer bundle for free, since that copies prefs wholesale.
- Label: the shortest member name that carries the service's `channelNameCore`
  (`ESPN` beats `SPT | ESPN`), ties broken by playlist order. Renaming a station
  is out of scope for v1 — the label always comes from a real channel.
- Members are live channels only (`Channel.isLiveId`); nothing VOD.

### Seeding

Reuse `planAutoPairLinks`' bucketing (`canonicalChannelKey`, `channelNameCore`)
and union its pairs into groups instead of 1:1 links. Three confidence tiers:

1. **Exact key** — `canonicalChannelKey` equality across playlists. Today's
   cross-playlist rule.
2. **Provider backup copy** — same `channelNameCore`, one name ending in
   decoration (`ESPN *`). Today's same-playlist rule.
3. **Backup suffix** — same core once a trailing `BK` / `BACKUP` / `ALT` token
   is dropped. New, and still a token rule, not a fuzzy one.

Ambiguous keys stay out, exactly as `planAutoPairLinks` already refuses them
(two `ESPN` in one playlist: no automatic merge, ever).

Re-seeding runs on catalogue load and is keyed by member set:

- `manual` stations are never recomputed. A viewer's edit is final.
- `blocked` pair keys are never merged again, in either direction. A group
  that holds a blocked pair is refused **whole** — the group is built first and
  then rejected — because dropping only the blocked edge would attach a third
  copy to one side of the pair, which is a guess about which side it belongs
  to. The blocked member's own manual station takes it out before grouping, so a
  refused group only ever costs a merge, never a channel.
- An auto station whose members shrink to one is dropped.
- A dismissed pair key stays dismissed.

Seeding must be one hash pass over the catalogue, riding the existing
`_liveCatalogueStampOf` invalidation rather than a timer.

## The guide row

Collapse happens in `PlaylistManager`, not in the guide widget: every surface
(guide, search, favourites, multiview picker) reads `visibleChannels` /
`visibleLiveChannels`, so collapsing there is one change instead of four.

- The row **is** a `Channel` — the preferred member, unchanged in shape. Nothing
  downstream needs a new type; a `Map<String, Station>` keyed by channel id
  answers `stationForChannel(channel)`, `membersFor(channel)` and
  `feedCount(channel)`.
- **Which group it appears in:** the group of its preferred member. A station
  therefore never appears twice. The row shows the member count beside the name
  and the playlist name on focus. Trade-off, accepted: when a station's
  preferred feed comes from the other playlist, its row sits in that playlist's
  group.
- **Per-playlist browse is left uncollapsed** (`visibleChannels(playlistId:)`),
  so "show me this provider's channels" stays truthful.
- **Programme data is the preferred member's `epgId`.** Choosing the preferred
  member therefore also chooses the guide data — which is why the play rule
  below weighs guide coverage instead of ignoring it.
- The collapsed row is cached with the merged list it belongs to, under the same
  stamp plus a stations revision.

## Favourites, history, resume

No migration, no new favourite namespace:

- **Starring** a row stars the member currently shown (its composite id, as
  today). Any row is starred when *any* of its members is in
  `getFavorites()`, so a favourite made before stations existed still lights its
  station up.
- **Un-starring** clears the ids of every member of that station, so the row
  cannot come back starred as soon as the preferred member changes.
- **Resume/history** keep recording the member actually played
  (`keyLastChannelId`, `nox_last_position_<id>`); on restore, a member id
  resolves to its station's row, so "Continue watching ESPN" lands on the
  station that contains it, on whichever feed it was.
- A member leaving the catalogue does not orphan anything: the station keeps its
  id and its remaining members, and the stale favourite id simply stops
  matching.

## Which feed plays

One rule, evaluated per station:

1. A viewer's explicit per-station order, if set.
2. Otherwise the preferred playlist's member, if that playlist is enabled and
   `EpgService.hasPrograms(member.epgId)` is true.
3. Otherwise any member with `hasPrograms` true, in playlist order.
4. Otherwise the preferred playlist's member, then playlist order.

**The coverage check is a set lookup, not a query.** `hasPrograms` is
`_withData.contains(normalizeEpgId(id))` against an in-memory set the guide
already maintains, so it costs the same as a hash lookup and needs no database
row, no programme scan and no await. It is still not evaluated while a row
renders: the preferred member is resolved **once per station** when stations are
seeded or re-ranked, memoised on the station entry, and recomputed only when
`epg.changeRevision` moves or the member list changes. Rendering a row reads a
field. A catalogue-wide reseed therefore costs one lookup per member, which is
one pass over channels the manager already walks.

"Has data" means the channel has any programme that hasn't ended — the same
test the guide uses to decide a row has anything to show — not "a programme is
running in this exact slot". A slot-level check would mean scanning
programmes per member and cannot run per row; it is not in stage 1, and a
station whose preferred member has data later in the evening but nothing now
behaves exactly as the guide already does for that channel.

At playback time the order collapses to what a failure can use: the explicit
link, then the viewer's pick, then stored member order. `hasPrograms` is a
question about which row to *show* and needs the guide, which the player has no
business reading; it belongs to stage 2's row, not to the failover walk.

Then, during playback: a member that fails to open or keeps stalling is
**demoted for 30 minutes** and the station walks to the next one. Demotion is
in memory only — restarting the app gives every member a fresh chance — and a
manual tap on a demoted member clears its demotion, because the viewer
overruling the app is always allowed.

### Manual links keep their meaning

A deliberate pairing (`ESPN` → `ESPN2`) is not a station: seeding never invents
it, and no rule above outranks it. It must keep driving failover once the walk
takes over, so the failover targets for a channel are one ordered, deduped list:

1. its explicit link target, when the link exists, the target's playlist is
   enabled and the target is not demoted;
2. the station's remaining members in preferred order, minus the current one and
   minus anything already in the list;
3. nothing — the error is shown, once.

Links are therefore a first-choice hint and stations are the breadth behind it.
A link that happens to point at a station sibling (the usual auto-paired
`ESPN → ESPN *`) collapses to one candidate instead of being tried twice, and a
link to a channel in a *different* station is followed as a plain channel: stage
1 does not then walk that station's members.

Splitting or dismissing a station never reads, writes or removes a link, and a
link survives every reseed. Demoting a linked target leaves the link in place —
demotion is temporary, a link is the viewer's decision.

Why this order: the preferred playlist is the viewer's stated taste, but it
should not win against a member whose guide holds no data at all — a feed the
guide knows nothing about is the one that produces a station row with no
timeline. In practice the two agree, because providers with good guide data are
usually the ones people rank first.

### Failover triggers

- **Stalls** — the existing `BufferingFailoverWatcher` (≥3s, twice in ten
  minutes). Replaces the current "one linked backup" target with "next
  undemoted member".
- **Dead open** — `isPermanentPlaybackError` on the first frame, or the
  existing open-failure path ending without a picture. This is new: today a 404
  feed is a spinner forever.
- **Never** retune for a decoder error (`isDecoderPlaybackError`): no other feed
  fixes a device codec limit, and the existing note says so.
- The `_autoFailoverFromId/_autoFailoverToId` ping-pong guard becomes "do not
  return to a member that failed in this session unless the viewer tapped it",
  which generalises the same idea to lists longer than two.

## What I'd cut

Cut from this design, on purpose:

1. **Programme-level consolidation.** Turning `NCAAF - MIA vs LOU` and
   `Miami vs. Louisville` into one guide cell is guide surgery that belongs to
   the sports matcher (`_schoolAliases`, the fixture matcher), not to a station
   layer. It is the more impressive demo and the worse first step: it touches
   `EpgProgram` identity across providers and has no undo.
2. **Group-title merging** (`NCAAF` ↔ `College football`). Separate concern with
   its own taxonomy work, and it changes the guide's navigation rather than its
   rows.
3. **Fuzzy or scoring-based name matching.** No edit distance, no
   "probably the same channel". Three token rules, ambiguity refused.
4. **Per-station renumbering.** There is no number field; the guide numbers by
   position.
5. **Station rename.** Names come from members. If the label reads wrong, split
   the station or rename the channel (`keyChannelNames` already exists).
6. **Bitrate/quality ranking and time-of-day member rules.** Neither is
   observable from the player today, and both invite the app to pick silently.
7. **An approval flow for auto-pairs.** The existing Auto-Pair review screen
   covers seeding; v1 adds only split/dismiss.

## Staging

**Stage 1 — stations and failover, guide unchanged.** Station storage, seeding
by the three tiers, manual split/dismiss, `membersFor`, the walk on stalls and
dead open, demotion — with the viewer's existing links tried ahead of the walk.
Ships a reliability win and, critically, is the part a red test would catch
before any visual change.

**Stage 2 — the collapsed row.** `visibleChannels` collapse, feed-count badge,
favourite/star resolution, resume resolution, and the multiview picker reading
the same rows.

## Risks

- **A wrong merge hides a channel.** Mitigated by exact-token keys, refusing
  ambiguity, manual split, per-playlist browse staying uncollapsed, and the
  station label naming a real channel.
- **The guide row's programme data is one member's.** The row carries the
  preferred member's `epgId`, and rules 2–4 only prefer a member the guide has
  *any* data for. A member with a programme in one slot and nothing later cannot
  hand the row on for that later slot; that is a stage-2 refinement, and until
  then the row simply reads as that feed does today.
- **Cost.** Seeding and collapse must be one pass over the merged list, cached
  under the existing stamp, or an 80k-channel catalogue pays for this on every
  rebuild. The `hasLiveChannels` guard exists for that same reason.

## Left to the builder

- Where the station store lives (a `StationManager`, or prefs on `PlaylistManager`
  beside channel links) — I lean to prefs on `PlaylistManager`, since links and
  stations invalidate the same caches.
- The exact prefs key and JSON shape.
- Whether the feed count badge is text or an icon at 10-foot size.
- Whether `_autoPairFlow`'s review screen gains a "these are one station" summary
  in stage 1 or waits for stage 2.
