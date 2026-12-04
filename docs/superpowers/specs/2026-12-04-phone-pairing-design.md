# Phone-assisted pairing — design

Date: 2026-12-04. Status: awaiting approval (nothing built).
Approach picked by Matt: **A. Worker-hosted pages** (B. TV-hosted LAN page dropped — see Approaches).

## Intent and why

Pairing a second TV means typing 16 digits with a D-pad remote — the worst
moment in the sync flow, and a once-per-TV event worth smoothing. The phone
everyone already holds becomes the courier: scan TV 1 to copy the code,
scan TV 2 to paste it. No phone app, no account, no Bluetooth, no LAN setup.
The phone needs internet (mobile data works); the TVs keep working exactly
as today for anyone without a phone nearby.

## Goals

- TV 1's show-code card QR opens a Worker page showing the digits big, with
  a Copy button. Phone clipboard carries them from there.
- TV 2's Join section gains "Pair with phone": it shows a QR, the phone
  opens a paste page, the user pastes, TV 2 joins itself and confirms.
- Manual typing keeps working unchanged on both ends.
- Pairing stays a bearer-code model with the same bounds as today
  (single-use, short expiry, 4 device slots, rate limits). Approve-on-TV is
  explicitly deferred (see Non-goals).

## Non-goals

- Approve-on-TV (a linked TV confirming each new join). Stronger, but a new
  prompt surface on every TV; deferred unless pairing abuse shows up.
- A phone app, push, Bluetooth, or TV-hosted LAN pages.
- Changing the 16-digit link crypto, the snapshot format, or the merge.
- Translated phone pages: English only, same as the Sync screen.

## Anti-goals (failure even if it works)

- The 16 digits landing in Worker logs, access logs, or history-as-secret:
  they travel in URL **fragments** (`#...`), which browsers never send.
  The copy page's digits never leave the phone at all.
- A guessable or replayable pickup session letting a stranger park their
  own code onto someone's TV 2.
- Widening the API into a general messaging bus: two narrow endpoints,
  tiny bodies, short TTLs, then done.

## Constraints

- Worker is public and untrusted-adjacent: ciphertext-only stays;
  plaintext carried is only the 16 digits (a bearer code either way).
- Bodies stay tiny (digits only); reuse the existing per-IP rate bucket.
- `security-review` skill runs before these pages go online (project rule:
  before putting a web tool online).
- Client tests run against local `wrangler dev`, not mocks.

## Approaches

- **A. Worker-hosted pages (picked).** Copy page + paste page + two narrow
  pickup endpoints on the existing Worker. Phone needs internet only.
  Fails in fewest homes; no TV listening sockets. ~1 day + review.
- **B. TV-hosted LAN page (dropped).** TV 2 serves a page on the home
  network; zero cloud change. Dropped: guest Wi-Fi/VLANs break it, and a
  listening TV is its own review item for a worse outcome.
- **C. Status quo (dropped as the whole answer).** QR-as-readable-digits
  already shipped: phone as reading glasses, last hop still manual.
  Kept as the fallback that remains working regardless.

## Design (decided)

**TV 1 — copy page.** The show-code card QR encodes
`https://<worker-host>/pair/copy#<16 digits>` (digits in the fragment).
The page is static HTML + inline JS: reads the fragment locally, renders
the digits big in `1234 5678 9012 3456` grouping, Copy button via
`navigator.clipboard` with a manual-select fallback. The digits are never
fetched, posted, or logged — view-source shows nothing per-household.

**TV 2 — paste flow.**
1. New "Pair with phone" row in the Join section generates a random 128-bit
   pickup id (CSPRNG, base32, no derivation from anything household) and
   shows a QR for `https://<worker-host>/pair/paste#<pickup-id>` plus a
   5-minute countdown. TV polls `GET /api/pickup/<id>` every ~3 s.
2. The paste page reads the pickup id from the fragment, offers one numeric
   field (same forgiving parse as `SyncLink.fromCode`: spaces/dashes ok),
   Submit does `PUT /api/pickup/<id>` with the bare digits, shows sent state.
3. TV 2's poll returns the digits once (single-use read, then row deleted),
   feeds them into the **existing** `_join` path unchanged, and shows the
   normal joined confirmation. Expiry with no submission → "code expired,
   make a new one" (same sentence shape as today's link errors).

**Worker changes (migration `0002_pickup.sql`).**
- `pickup(id TEXT PK, code TEXT, expires_at INT)`; TTL 5 minutes; cron sweep
  alongside the link sweep.
- `PUT /api/pickup/<id>`: body = exactly 16 digits (else 400); store
  `INSERT OR REPLACE`, 204. Reuses the per-IP rate bucket; 64-byte body cap.
- `GET /api/pickup/<id>`: 404 when missing/expired (deleting the row);
  single-use: valid read deletes the row, returns the digits with
  `cache-control: no-store`.
- `GET /pair/recover`: the same shape for the household's recovery code, so
  the recovery QR opens a page that copies it instead of decoding to a text
  blob a phone camera cannot use. Join accepts either code (16 digits first,
  then `SyncKeys.fromRecoveryCode`) and refuses a recovery code that no sync
  answers rather than creating an empty household under it.
- `GET /pair/copy`, `GET /pair/paste`: static pages, no per-household data
  server-side, `no-store`. Pickup id and digits live only in fragments.
  Built as `worker/src/pages/*.html`, imported into the Worker entry as
  Text modules (`rules` in `wrangler.jsonc`).
- All new paths return the existing `x-sync-error` shapes on failure.

**Threat notes (for the security review).** Pickup id is the only new
capability: unguessable (128-bit), 5-minute life, single-use, and stuffing a
wrong code only makes one TV fail one join visibly (TV shows whose
household it joined via the device list). Stealing a copy URL == seeing the
screen: bearer model unchanged, 10-minute link expiry unchanged.

## Left to the builder

- Exact page markup/styling (keep it tiny, no framework, dark-readable).
- Poll interval/backoff constants and the countdown UI wording.
- Worker test additions: pickup put/get single-use, expiry, digit
  validation, oversized body; pages return `no-store`.
- Manual pass: two TVs + a real phone (copy page, paste page, expiry path,
  airplane-mode-off data path).

## Calls made in this doc (check while reading)

- Digits and pickup id in URL fragments, never query strings.
- Reuse `link`-style table pattern as a new `pickup` table (not the same
  table — different TTL and body shape).
- TV 2 reuses `_join` verbatim after collecting digits; no second join path.
- Builder-check note (accepted as a builder call): the TV's 5-minute UI countdown starts at QR generation while the row TTL is server-side, so the poll loop gets a short grace period past the displayed expiry to absorb skew.
