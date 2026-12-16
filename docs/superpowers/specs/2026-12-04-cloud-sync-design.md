# Cloud sync design — settings and lists across a household's TVs

Status: building. Worker + D1, the Dart client (keys, envelope, HTTP with
412 re-merge) and the app wiring (startup pull, debounced push, live vs
deferred apply) are built and tested; the Sync screen, translations and the
deploy runbook are not.

## Intent

Three or more TVs in one house, each with StreamSports installed, each configured
by hand. A favourite added on one is invisible on the others; a channel renamed on
the bedroom TV is still the old name in the living room. The owner's words: *"change
something on one TV and I want the others to follow"*, automatic and seamless, with
no sign-in, no extra app on the TVs, and no requirement that the other TVs are
powered on or running.

The last requirement is the one that shapes everything: an app that is not running
cannot receive anything and cannot be woken reliably on a TV box. So nothing can be
delivered *to* a closed TV. What can happen instead is that a closed TV finds the
change waiting for it when it next starts — which requires an always-up store the
devices talk to, and no background service on any device.

## Goals

- Change a list on any TV; every other TV has it the next time it opens, without
  anyone pressing anything.
- No account, no email, no sign-in. Pairing is a code shown on one TV and typed on
  another, the same gesture as Device transfer.
- No extra software on the TVs, no firmware change, no home server.
- Nothing but ciphertext leaves the device. The store cannot read lists, channel
  names or playlist logins.
- A TV that has been off for a week catches up in one pass.

## Non-goals

- Losing no edits when two TVs change the same list while both are offline. v1
  merges what it can and reports the rest; it does not promise a conflict-free
  merge for arbitrary object edits.
- Resume positions, watch history, "Continue watching" and EPG caches. They change
  constantly, they are device-local by design in this fork
  (`settings_bundle.dart` `_deviceOnlyPrefixes`), and syncing them would push
  megabytes every few minutes for no benefit.
- Sync of anything on the Live TV hot path. Applying a pulled value must never
  stall a guide paint or a playing stream.

## Anti-goals

- A background service, job scheduler, alarm or wake-lock on any TV. If the feature
  needs one, the design is wrong.
- A sync that can overwrite a working configuration with a half-applied or corrupt
  payload. A bundle that does not decode is discarded, never partially written.
- Silent failure. Every stopped-sync state (expired code, revoked, full, wrong
  version) has visible words on the Sync screen.

## Constraints

- Android TV boxes: no reliable background execution, 1–2 GB RAM, D-pad input, a
  10-foot UI. Anything requiring typing more than a six-digit code is out.
- The fork ships no accounts and `allowBackup="false"`; nothing may reintroduce an
  OS-level backup of settings.
- GPL-3.0. Upstream VesperTV's sync exists and is GPL; its protocol and merge rules
  are a legitimate reference and a compatibility target, but its hosted relay
  (`pair.vespertv.app`) is not available to forks per `TRADEMARKS.md`.
- One new dependency at most, and only with owner approval.

## Approaches considered

| Approach | Why not |
|---|---|
| LAN peer gossip while both apps are open | Both apps must be open at once; TVs are usually off. Cannot deliver to a closed device. |
| One "keeper" TV that stays awake | Needs a device running StreamSports all day; a TV in standby cannot be it. |
| Router USB share (Linksys LN1301) | The model's USB 3.0 port is dead in stock firmware ("reserved for future use"); only OpenWrt/DD-WRT expose it, and the owner declined flashing. |
| GitHub private repo as the store | Works (blob sha maps onto the conditional write), but needs a long-lived token pasted onto every TV, and its history grows by a commit per push. Power-user only. |
| Shared folder carried by Syncthing | No server, but asks the user to install and pair Syncthing on every TV — the extra software the owner ruled out. |
| **Cloudflare Worker + D1, upstream's protocol** | **Chosen.** Always up, free at this scale, no device software, no token on any TV, ciphertext only, and the same wire shape as upstream's relay so a self-hosted `tools/pair_relay` can serve it later. |

Chosen store, concretely: one Worker with a D1 database, on the Workers Free plan —
100,000 requests/day, 5M D1 row reads and 100,000 row writes/day, 5 GB storage, five
cron triggers. A three-TV household pulls about 900 times a day, under 1% of the
allowance. The Worker holds one row per sync: an opaque id, a hashed write token, a
version counter, an expiry, a JSON device-slot list and the ciphertext.

## Design

### Identity and pairing

- The first device invents a **16-byte sync secret** (`Random.secure`), stored in the
  device-only preference `vesper_sync_link`. From it, HKDF-SHA256 (label space
  `streamsports-vault-v1`) derives three things: the sync **id** (base32 of the
  first 10 bytes, 16 characters), the **write token** (next 16 bytes, written as 32
  hex characters because the store requires at least 32) and the **AES-256-GCM key**
  (last 32 bytes, expanded). The secret is never typed and never leaves the device.
- **Link code**: 16 digits, shown on a linked device, single-use, valid 10 minutes.
  The code *is* the address: HKDF over the digits yields both the store's link slot
  (`PUT /api/link/<slot>`) and the key that seals the secret for it, so the typing
  device needs nothing else and a code cannot open another code's slot. The linked
  device uploads the secret sealed; the new device types the code, fetches it once,
  and now holds the same secret.
- **Recovery code**: the secret itself as 26 Crockford base32 characters, shown once
  at setup behind the profile PIN, and as a QR. This is the only way back if every
  linked device is lost.
- **Devices**: at most 10 per sync, each a random `SyncState.deviceId` sent as
  `X-Sync-Device`. The store keeps only a hash plus last check-in. A silent device
  loses its slot after 30 days. "Devices on this sync" lists slots and frees one.
  The cap is the store's alone, and the app names no number, so it can move without
  an app release (raised from 4 to 10 on 14 December 2026).
- **Device names**: each device names its own slot, and the name rides every sync
  round in `X-Sync-Name`, so a device that never opens the Sync screen is still
  named. Any device on the sync may name any slot with `PUT /api/sync/<id>/device`
  and `X-Sync-Slot`; a name set that way is locked, so the slot's own device cannot
  overwrite it by reporting its own name, and naming the slot again replaces it.
  The name is sealed on the device with the household key (`SyncSlotName`, AES-256-GCM,
  base64url) and names its own slot prefix inside the plain text, so a store-side swap
  opens into nothing. The store keeps bytes it cannot read, and `GET .../devices`
  returns them as `name`. The name sits beside the slot rather than in the snapshot
  because a rename in the snapshot would upload the whole payload and make every other
  device pull. A name that does not open reads as absent, and the row falls back to the
  slot (added 14 December 2026).
- **Stop syncing** frees this device's slot (`DELETE /api/sync/<id>/device`) and
  deletes the local secret. **Reset** overwrites the snapshot with a reset marker,
  drops all slots, and refuses the old id with 410 for 30 days.

### What syncs

Reuse `transferSectionOf` in `lib/services/settings_bundle.dart` — it already
classifies every known preference into playlists / settings / sports / lists, and
already names device-only keys. Synced sections: all four, and specifically:

- **Lists** (`_listKeys`): favourites (`vesper_favorites`), favourite series,
favourite groups, hidden and shown groups, hidden channels, group order, channel
links and their auto-paired variants, EPG id overrides, and channel names
(`vesper_channel_names_<playlistId>`, synced per playlist).
- **Sports** (every `vesper_sports_*` key): followed leagues, added leagues, My Teams
(`vesper_sports_followed_teams`, `leagueId|teamId` in follow order), the channel
picks blob, filters, card size, preferred playlist, opening league, score and odds
switches.
- **Settings** (everything else `transferSectionOf` calls settings): theme palette
and surface, clock, language, startup behaviour, guide and playback options,
update channel, PIN hash.
- **Playlists**: synced, but applied only at the next launch (see Applying while the
app runs) — swapping a playlist under a playing stream is the one change that could
interrupt what someone is watching.

Within the channel picks blob (`vesper_sports_channel_picks`), only two of its three
parts travel:

- `teams` — the "always use TSN 1 for the Canadiens" choice, which is the setting the
owner named explicitly;
- `events` — per-fixture picks, which already expire after 7 days on load.

`rejected` stays device-local: it is a 12-hour record of what *this* viewer declined
while browsing on *this* TV, and carrying it would suppress a channel the other
room never rejected.

Not synced, as today: resume positions, last channel, watch history and Continue
watching, EPG cache, layout mode, update checks, PIN lockout counters, active viewer,
recent searches, archive history, the transfer/sync bookkeeping and the sync link
itself. History is out by the owner's explicit call and by cost: it changes every
few minutes of playback and would be most of the write traffic.

### Envelope

The synced preferences, with a per-key stamp, as JSON → gzip → AES-256-GCM (random
12-byte nonce, `nonce || ciphertext || tag`), sent as raw bytes: the store already
carries octets unchanged, and base64 would spend a quarter of the 4 MB cap on
padding. The JSON carries the sync id it belongs to, so a payload from another
household is named as unreadable rather than merged.

Cap 4 MB on the sealed bytes. A payload that fails to decode or authenticate is
dropped whole, with a visible message; it is never partially applied. Inflating is
capped as well, so a small hostile payload cannot expand into an allocation the TV
does not have.

### Merge

Each device keeps a **base**: the snapshot it last agreed with. On sync, per key:

- changed only here → ours;
- changed only on the server → theirs (including removals);
- changed on both → by shape:
  - **string list** (`lists` section: favourites, hidden channels/groups, group
    order, channel names): 3-way set merge — server's set, plus our additions, minus
    our removals, with a tombstone list so a removal wins over a stale copy;
  - **JSON list of objects with `id`** (playlists): 3-way per `id`, newer stamp
    wins an entry both changed;
  - **the channel picks blob** (a JSON object of objects, no per-entry stamps):
    3-way per entry inside `events` and `teams` — added here, kept there, removed
    here, removed there; an entry both sides changed goes to the server's value and
    is listed in the sync report rather than resolved silently. `events` keeps the
    existing 7-day expiry on load, so a merged blob can never resurrect a stale
    fixture pick. `rejected` is stripped before upload and never merged;
  - **anything else** (scalars: theme, surface, clock, update channel): newest
    per-key stamp wins.
- a device joining with no base merges its lists in and adopts the server's scalars.

Stamps are the device's clock at the moment it first uploaded that change, kept in
the snapshot. Clock skew between TVs is tolerated because the stamp only breaks ties
between changes to the same key.

### Writes are conditional

`GET /api/sync/<id>` → `200` + `ETag: "<version>"` + ciphertext, `304` when
`If-None-Match` matches, `404` before the first push. `PUT` with `If-Match:
"<version>"` (`"0"` to create) → `204` + new ETag; `412` when another device wrote
first, in which case the client re-downloads, re-merges and retries, at most 3 times.
`403` wrong token, `413` over 4 MB, `429` over 1,200 requests/hour/IP. A pulled
value is written locally only after our upload (if we had one) is acknowledged —
`SyncResult.busy` when the user changed a key during the round.

### When it runs — and why nothing needs the app open

- **Pull**: once at startup, before the services load (see below), plus a
  conditional check on the 60-second tick while the app is in front, and a
  "Check now" on the Sync screen. An idle tick sends `If-None-Match`; a `304`
  costs no body and no local write, while a newer remote snapshot is merged and
  its live keys apply at once. Deferred keys still wait for the next launch.
- **Push**: after a change, debounced to at most one push per 2 minutes, with the
  trailing change always flushed; plus one flush when the player is left and one
  when the app goes to the background, so a session ends with the server up to date
  instead of waiting for a timer that will never fire again.
- **Change detection is a local fingerprint, not a hook in every writer.** On a
  60-second tick while the app is in front, fold the synced keys' names and value
  identities out of `rawPreferences()` and compare with the last pushed
  fingerprint. Nothing is encoded and nothing is sent unless it moved; when it
  does, the bundle is built and compared byte-for-byte with the last pushed
  payload, so a replaced-but-identical value costs nothing. This also catches
  preferences added later without instrumenting them — the same reason
  `SettingsBundle.capture()` reads raw preferences instead of 79 typed getters.
- **A 412 during a push is its own pull**: re-download, re-merge, retry (three
  times), so a TV that has been off for days reconciles on its first push rather
  than waiting to be restarted.
- No timer runs while the app is closed. A closed TV learns about changes the
  moment it next starts, which is what "follow" means for a device nobody is
  using.
- **Budget**: a normal evening is one pull and a handful of pushes — tens of
  requests per TV per day, against a 100,000/day allowance. 

A running TV now sees another TV's edit on its next conditional tick; it does not
send its snapshot back when the store already has that merged content. Startup
still runs the same pull before services load so local data is right at launch,
and a slow or failed store never blocks the splash past the 4-second budget.

### Applying while the app runs

Services read storage once at launch and keep their own copy, so a value written
underneath them can be saved back over by the service that owns it.

- **Live keys** — favourites, favourite groups, hidden groups and channels, own
  groups, group order, channel names, theme palette — are written immediately and
  followed by the existing reload hooks (`applyActiveViewer`, the palette reload,
  `ChannelRenames.bind`), so the guide repaints with the new list.
- **Everything else** (playlists, settings, sports picks) is merged and held
  (`SyncState.deferred`) and written by the sync that runs **before the services
  load** at the next launch (`syncBeforeLoad`, capped at 4 s of splash; a slow or
  failed sync never blocks startup).
- A held key is never pushed back as an old value: the local edit that produced it
  is already in the base.

### Screen

Settings → Devices & app → **Sync between TVs**, sitting beside Transfer:

```
  Sync between TVs
  ─────────────────────────────────────────────
  On. 3 TVs on this sync.
  This TV: Living room — synced 2 minutes ago

  [ Add a TV ]          [ Devices on this sync ]
  [ Cancel sync on this TV ]
  [ Reset the sync code ]        Recovery code
```

Failure states, each with its own words: wrong or expired code; this sync is full;
sync was reset on another TV (link again); the store could not be reached
(keep working, it retries); a payload this build cannot read (nothing was changed).

### Server

One Worker (`worker/`), one D1 database, no other resources. Routes mirror
upstream's relay so a self-hosted `tools/pair_relay` can replace it unchanged:
`GET|PUT|DELETE /api/sync/<id>`, `DELETE /api/sync/<id>/device`,
`GET /api/sync/<id>/devices`, `PUT|GET /api/link/<id>`. Version check is one
`UPDATE ... WHERE version = ?`; snapshot creation writes the row and all chunks in
one D1 batch so it is all-or-nothing. Routine GETs and `304` responses do not write
the row; only enrollment, a name change, or the daily check-in does. A five-minute
cron deletes expired rows (90 days without a check-in; link codes after 10
minutes). No request logging, no IP storage; a per-IP token bucket in memory is the
only counter. The app's base address is a runtime setting (`vesper_sync_base`),
never a compile-time constant, so the same build can point at a Worker, a Pi or a
future hosted relay.

## Size and sequence

1. **Worker + D1** — routes, CAS, expiry cron, `wrangler dev` tests. 1–2 days.
2. **Client core** — secret/keys/codes, HTTP client with retry, gzip+AEAD envelope,
   pure merge module, unit tests. 4–5 days.
3. **Wiring** — `syncBeforeLoad` in `_bootstrap`, lifecycle + revision hooks, live
   apply, Send-log-style one-line status. 2–3 days.
4. **Screen + translations** (fr, es, it + existing set), docs (`install.md`,
   `README.md`, `docs/NOTES.md`), deploy runbook. 2 days.

About two weeks of focused work, with the merge module and the apply-while-running
split carrying most of the risk.

## Verification

- Pure merge tests: every 3-way branch, tombstones, per-id merges, a joining device,
  clock skew.
- Sports: a team pick ("always for this team") added on one device reaches the other;
  `rejected` is stripped before upload and never arrives; a stale `events` entry is
  dropped by the existing 7-day expiry after a merge; My Teams order survives a merge
  between two devices that each followed a different team.
- Client tests against `wrangler dev`: create, 412 → re-merge → retry, 304, 413, 403,
  410 after reset, the 4th-device refusal, link-code single use.
- Two-client integration on a local Worker: change on A, B pulls, both converge;
  simultaneous edits on both converge to the merged set; a reset stops B with words.
- Startup: a corrupt payload, an unreachable Worker and a 4 s timeout all open the app
  with local data intact.
- Cadence: a change on A is present on B after B's next launch and not before; the
  fingerprint tick sends nothing when nothing changed; a session's last change is
  flushed on backgrounding; no network call happens on the tick itself.
- On device: two TVs on the same build, one edit each, verify both directions and
  that a pull never interrupts playback.

## Calls made here (correct these if wrong)

1. Playlists are synced but applied at the next launch, never mid-session.
2. Favourites, favourite groups/order, My Teams and the team channel picks
   ("this channel always for this team") all sync; resume positions, watch history
   and Continue watching do not. Confirmed by the owner.
3. Ten TVs per sync, 30-day idle release of a slot.
4. Server address is a runtime setting; sync is off until a code is entered.
5. Sync pulls once at startup plus a manual "Check now"; there is no periodic
   pull, no server push and no background service, because a TV app can neither
   receive one nor be relied on to run one.

## Later (not this design)

- A project-hosted relay so other users can turn this on.
- Splitting the snapshot so a big playlist change does not resend everything.
- Syncing resume positions, if the write traffic turns out to be tolerable.
