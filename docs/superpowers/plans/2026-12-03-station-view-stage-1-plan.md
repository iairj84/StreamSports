# Station view — stage 1 implementation plan

Companion to `docs/superpowers/specs/2026-12-03-station-view-design.md`.
Stage 1 is stations and the failover walk. The guide row is stage 2 and is not
in this plan.

Each task is one commit and leaves the tree green on its own. Nothing here
changes what a viewer sees in the guide: the observable change is that a
channel which stalls or fails to open falls over to its next feed instead of a
spinner, and the new Station rows appear under Settings > Channel links.

## Ground rules

- Stage 1 touches no guide rendering. If a row changes, it is stage 2.
- Every new rule lives in a pure function in `lib/utils` so it can be tested
  without a player, a widget or the clock. `PlaybackService` only wires it.
- One pass over the catalogue, cached: nothing here runs per row or per frame.
- Preferences keys are new; nothing existing is migrated or rewritten.

---

## Task 1 — Station model and storage

Files: `lib/models/station.dart` (new), `lib/utils/constants.dart`,
`lib/services/storage_service.dart`.

- `StationMember { playlistId, rawId }` with value equality, `toJson`/`fromJson`.
  It deliberately *mirrors* the `ChannelLink` record's shape rather than reusing
  it: the manager imports the model, so the model cannot import the manager.
- `Station { id, List<StationMember> members, StationMember? preferred,
  bool manual, Set<String> blockedKeys }`, JSON round-trip, `copyWith`,
  `hasMember`, `addMembers` (dedupe by member identity), `withoutMember`
  (returns null below two members), `labelFor(nameOf)`.
- Label: shortest member name carrying the service core, ties by member order.
- `AppConstants.keyStations = 'vesper_stations'`, **not** viewer-namespaced:
  stations describe the catalogue, not a viewing profile. Document that in the
  constant's doc comment next to `keyChannelLinks`.
- `StorageService.getStations()` / `setStations()`: one JSON blob, corrupt or
  missing reads back an empty list, same tolerance as `getChannelLinks`.

Tests — `test/station_model_test.dart`: round-trip, corrupt blob returns `[]`, a
blob naming an unknown field survives, `withoutMember` drops to one member,
`addMembers` is idempotent, label picks `ESPN` over `SPT | ESPN`.

Done when: `flutter analyze` clean, the new test file passes, no other file
changed except the storage and constants additions.

## Task 2 — Seeding, as a pure function

Files: `lib/utils/station_seeding.dart` (new), plus one helper in
`lib/utils/channel_name_matching.dart` for the backup-suffix rule.

```
List<Station> seedStations({
  required List<Channel> channels,
  required List<Station> existing,
  Set<String> blockedKeys = const {},
})
```

Three tiers, in this order, unioned into groups:

1. **Exact key** across playlists: `canonicalChannelKey` equality (today's
   `planAutoPairLinks` cross-playlist rule).
2. **Provider backup copy** in one playlist: same `channelNameCore`, one name
   ending in decoration (`ESPN` / `ESPN *`) — reuse `hasTrailingNameMarker`.
3. **Backup suffix**: same `channelNameCore` once a trailing `BK`, `BACKUP` or
   `ALT` token is dropped (`ESPN BK` / `ESPN`). New, token-based only.

Rules that keep it safe:

- A `canonicalChannelKey` appearing more than once in a playlist is ambiguous
  and merges with nothing — same refusal `planAutoPairLinks` makes today.
- A pair whose blocking key is in `blockedRediscoveredKeys` never merges.
- `manual` stations are returned untouched; `preferred` survives if the member
  does.
- Auto stations that fall below two members are dropped; so are auto stations
  that would duplicate an existing manual station's member set.
- Idempotent: seeding twice with the same input is a no-op.

Tests — `test/station_seeding_test.dart`: ESPN + `SPT | ESPN` + `ESPN *` +
`ESPN BK` across two playlists collapse to one station; `ESPN+` stays out (its
`+` is part of the name) while `ESPN HD` *does* join, because a quality marker
is dropped by `canonicalChannelKey` on purpose — a correction to the earlier
wording here, which had both staying out; `BK Racing` is not a spare
feed because the backup word must be last; two unmarked copies (or two marked
ones) in one playlist merge with nothing; a blocked pair stays split through a
reseed; a manual station survives with its pick and blocks and its members stay
out of auto stations; single-member stations never appear; running twice changes
nothing; a 4,000-channel fixture seeds without a per-channel allocation blow-up,
asserted by result rather than by wall clock, to keep the test off the timing
flake list.

Done when: the seeding test passes and `test/channel_name_token_parity_test.dart`
and `test/channel_names_test.dart` still pass — the suffix rule must not change
what `canonicalChannelKey` or the rename screen do.

## Task 3 — Manager wiring and the preferred-member resolver

Files: `lib/services/playlist_manager.dart`,
`lib/services/station_preference.dart` (new).

- `PlaylistManager` gains `_stations`, `stations`, `stationForChannel`,
  `membersFor(Channel)`, `membersForChannelId(String)`. Member resolution reuses
  the existing `resolveChannelLink`, so an id that outlives its playlist simply
  yields fewer members.
- `failoverTargetsFor(Channel)` returns the ordered, deduped candidate list:
  the channel's explicit link target first (when the link exists and its target
  is a playable channel), then the station's remaining members in preferred
  order, minus the current channel and minus anything already present. A link to
  a station sibling therefore appears once. This is the only function the player
  needs, and it is what keeps a deliberate `ESPN → ESPN2` pair driving failover.
- Split and dismiss never read or write `channelLinks`. A link survives every
  reseed; demotion never deletes one.
- `splitStation(Channel)`: gives the channel its own station, marks both
  stations `manual`, records the blocking key so seeding cannot rejoin them.
- `dismissStation(Station)`: removes it and records the key the same way.
- Seeding runs when the live catalogue stamp moves (the same hook
  `_liveCatalogueStampOf` already drives), not on a timer, and never inside a
  build.
- ~~`StationPreference`~~ moved to stage 2. Nothing in stage 1 asks which row
  to show, and the guide-coverage rule needs an EPG the player should not read;
  the walk uses the explicit link, then the viewer's pick, then stored order.
  The resolver lands with the guide row that needs it, where `hasPrograms` is
  already in hand.
- Stations are built lazily on first read and guarded by
  `_liveCatalogueStampOf`, not recomputed in `notifyListeners` — seeding reads
  every live channel and notifications can arrive mid-build. Persisting happens
  only when the station fingerprint changes, so an unchanged catalogue writes
  nothing.

Tests — `test/station_store_test.dart`, following the `_FileStorage` fixture in
`test/playlist_sports_only_test.dart`: seeding on load, members resolve across
playlists, split persists and survives a reseed, dismiss persists, a removed
playlist shrinks its stations instead of throwing, and two seeds with an
unchanged catalogue produce identical JSON.

Stage 2 owns `StationPreference` and its memo test, since it owns the row that
reads guide coverage.

`test/station_failover_targets_test.dart`: link target first even when the
station's preferred member outranks it; a link pointing at a sibling member
appears once; no link means the station order; a link to another station is
followed as a plain channel with no transitive walk; split and dismiss leave the
link intact.

Done when: both test files pass, and `test/channel_link_backup_test.dart` still
passes — links and stations coexist, and a link still wins for the one-press
backup button. Its `_Playlist` fake already overrides exactly the surface
stations read (`visibleChannels`, `resolveChannelLink`, `playlistNameFor`), so
extend that fake rather than writing a new harness.

## Task 4 — The failover walk

Files: `lib/services/station_failover.dart` (new),
`lib/services/playback_service.dart`, `lib/services/buffering_failover.dart`
(only if the watcher needs an id-agnostic reset).

- `StationFailures`: in-memory demotion map `channelId → until`, injected clock,
  `demote(id)`, `isDemoted(id)`, `clear(id)`, `clearAll()`. 30 minutes.
- `StationFailures.nextTarget({required List<Channel> candidates, required
  Channel current, required bool Function(Channel) usable})` returns the first
  candidate that is neither the current channel nor demoted, or null when the
  list is exhausted. Its `candidates` are exactly `failoverTargetsFor(current)`,
  link first — so a deliberate `ESPN → ESPN2` is tried before the station walk,
  and the demotion map is the single reason a candidate is skipped. Pure.
  `buffering_failover.dart`'s `autoFailoverTarget` is deleted: its two-id bounce
  rule is what demotion plus "skip the current channel" now does for lists of
  any length, and leaving both would give the next reader two answers.
- `PlaybackService`:
  - **Stall path** (`_onHealthChanged`): after the watcher fires, walk
    `failoverTargetsFor(channel)` instead of `channelLinkFor`'s single target.
    The `_autoFailoverFromId/_autoFailoverToId` pair is replaced by demotion plus
    "skip the current channel", which generalises to lists longer than two.
  - **Dead open** (`play()`'s `.catchError`, after `_retryOnBackupServers`
    returns false and before `error` is shown): demote and replay the next
    member. The viewer sees the error only once every member has failed.
    `isDecoderPlaybackError` never walks — no feed fixes a device codec limit.
  - **Manual tap** clears that member's demotion.
  - Demotion is memory-only and cleared on `stop()` and dispose.
  - `channelLinkFor` stays: the one-press backup button keeps its meaning as
    "the other feed I know about", independent of the walk order.

Tests — `test/station_failover_test.dart` (pure): order respected, demoted
member skipped, all-demoted returns null, demotion expires with the injected
clock, clearing one id does not clear the rest, a two-member station cannot
bounce (the second failure exhausts the list rather than returning the first),
and the link-first candidate order is what a station with a linked sibling and a
linked stranger both see.

Plus a wiring case in `test/playback_recovery_test.dart`, which already has the
harness for this: its `FakePlayer` records every `initialize` and can be made to
fail, and its `TestPlaylist` overrides `isPlaylistEnabled`. Add:

- a station of two where the first member's `initialize` fails → the log shows
the second member initialised and no error surfaced to the viewer;
- the same station with the second member failing too → the error is shown
  once, not twice;
- a `MediaCodecVideoRenderer` failure → no second `initialize` at all.

Done when: the pure tests pass, the new wiring cases pass,
`test/buffering_failover_test.dart` still passes,
`test/playback_error_message_test.dart` still passes, and the existing follow-back
to a single linked backup is unchanged for a station of two.

## Task 5 — Settings surface, docs, and the exit check

Files: `lib/screens/settings/channel_linking_screen.dart` (or a small
`station_screen.dart` it links to), `README.md`, `docs/NOTES.md`,
`test/fixtures/l10n_untranslated.txt`.

- Settings > Channel links gains a Stations section: station label, member
  count, the members by playlist name, Split for each member, "Not the same
  channel" for the station, and — when the channel has one — its manual link
  target named plainly, so a viewer can see both mechanisms on one row.
  `ValueKey('station-<id>')` on rows for the layout tests.
- README: one bullet under the playlist/guide section — a channel that stalls
  or fails to open now falls over to the same channel from your other provider.
- NOTES.md: a "Stations" section recording why membership is three token rules
  rather than fuzzy matching, why demotion is memory-only, and why the
  coverage check is a set lookup resolved once per station.
- Any new user-facing string goes in `test/fixtures/l10n_untranslated.txt`,
  same convention as the sports-only chooser.

Done when: `flutter analyze` clean, `test/l10n_parity_test.dart` and
`test/settings_polish_test.dart` pass, and `python3 tools/preflight.py` is
green.

---

## Not in this plan

- The collapsed guide row, feed-count badge, favourite/star resolution and the
  multiview picker reading stations — stage 2.
- Programme-level or group-title consolidation (design doc, "What I'd cut").
- Any change to `channel_linking_screen`'s existing one-to-one links.
- A release. Stage 1 ships when you ask for a cut; the four commits above are
  landed first and the cut carries them together.

## Order and cost

1 → 2 → 3 → 4 → 5. Tasks 1 and 2 are independent of the app and can land in one
sitting; 3 depends on 2; 4 depends on 3; 5 depends on 3. Expect five commits and
four new test files, no dependency changes, no `pubspec.yaml` change.
