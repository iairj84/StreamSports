# Phone-assisted pairing — implementation plan

Companion to `docs/superpowers/specs/2026-12-04-phone-pairing-design.md`
(approved). Each task is one commit and leaves the tree green on its own.
Nothing here changes pairing without a phone: manual typing works exactly as
today, and the bearer-code bounds (single-use, short expiry, 4 slots, rate
limits) are unchanged.

## Ground rules

- Secrets stay in fragments. The 16 digits and the pickup id travel in URL
  `#...` only; the Worker never sees them in a path, query, or log. The
  copy page never sends the digits anywhere.
- TV 2 collects digits, then runs the existing `_join` verbatim. There is no
  second join path to keep in sync.
- The pickup id is opaque on both ends: 16 CSPRNG bytes, base32, 26 chars
  (inside the existing `ID_RE` 16–64 window). No HKDF, no derivation — the
  link code's crypto is untouched.
- Client tests run against local `wrangler dev`, not mocks
  (`SYNC_BASE=http://127.0.0.1:8799`).
- `security-review` runs before these pages go online (project rule).

---

## Task 1 — Worker pickup store and endpoints

Files: `worker/src/index.js`, `worker/migrations/0002_pickup.sql` (new),
`worker/test/sync.test.mjs`.

- Migration: `pickup(id TEXT PRIMARY KEY, code TEXT NOT NULL, expires_at
  INTEGER NOT NULL)`; 5-minute TTL (`now + 300`); swept in `scheduled`
  next to the link sweep.
- Routing: the new pages live at `GET /pair/copy` and `GET /pair/paste`
  (static, no id in path — the secret material is fragment-only), so the
  router must serve them *before* the `parts[0] !== 'api'` 404. New API:
  `PUT /api/pickup/<id>` and `GET /api/pickup/<id>`, same `ID_RE` check as
  link ids.
- `PUT`: body must be exactly 16 ASCII digits (else 400 `code`), 64-byte
  read cap like `handleLink`; `INSERT OR REPLACE`, 204, `no-store`.
- `GET`: missing or expired → 404 `missing` (deleting the row); valid read
  deletes the row first (single-use), returns the digits as
  `text/plain; charset=utf-8` with `cache-control: no-store`.
- Errors reuse the existing `fail()` shapes (`x-sync-error`); the per-IP
  rate bucket is shared, no new limiter.

Tests — extend `worker/test/sync.test.mjs`: put/get round-trip, second GET
is 404, expired row is 404 and swept, non-digit/short/long bodies are 400,
oversized body is 413, both pages return 200 HTML with `no-store`.

Done when: `node --test` against local `wrangler dev` is green
(`cd worker && npx wrangler d1 execute streamsports-sync --local
--file=./migrations/0001_init.sql` then 0002, `npx wrangler dev --port 8799
--local`).

## Task 2 — The two phone pages

Files: `worker/src/pages/copy.html`, `worker/src/pages/paste.html` (new,
inlined or imported into the Worker entry — builder's call, one line in the
doc either way), served by the Task 1 routes.

- Both: one file each, no framework, inline `<script>`, dark-readable,
  English only, viewport meta, `no-store`. Read their input from
  `location.hash` only.
- Copy page: parses `#<16 digits>`, renders `1234 5678 9012 3456` big, Copy
  button via `navigator.clipboard` with a manual-select fallback for
  browsers that refuse clipboard on non-HTTPS origins. Nothing fetched,
  nothing posted — view-source shows no per-household data.
- Paste page: parses `#<pickup-id>`, one `inputmode="numeric"` field with
  the same forgiving parse as `SyncLink.fromCode` (strip spaces/dashes,
  16 digits), Submit → `PUT /api/pickup/<id>`, then a sent state. Bad input
  and failed PUTs get the same plain sentences as the TV's join errors.
- Neither page may put the fragment into a fetch URL, an image, or
  analytics (there is none).

Done when: pages load from local `wrangler dev`, copy page renders digits
from a fragment without any request in the network log, paste page round-
trips through Task 1's endpoints, `flutter analyze` unaffected (no Dart).

## Task 3 — Dart pickup client

Files: `lib/services/sync_client.dart`, `test/sync_client_test.dart`.

- `SyncClient.putPickup({required String pickupId, required String code})`:
  PUTs the bare digits, throws via the existing `_throwFor` mapping
  (400 → named failure, not a hang).
- `SyncClient.fetchPickup({required String pickupId})`: GET; 200 returns
  the digits string; 404 returns null (not yet submitted counts the same
  as expired — the TV owns the deadline, see Task 4).
- Pickup-id generator in `sync_crypto.dart` next to `SyncLink`: 16
  `Random.secure` bytes → 26-char base32. Pure, unit-testable.

Tests — `test/sync_client_test.dart` (live group, same harness): put/fetch
round-trip, second fetch is null, unknown id is null, non-digit put is a
named failure. Plus pure cases for the generator (length, alphabet, two
calls differ).

Done when: `SYNC_BASE=http://127.0.0.1:8799 flutter test
test/sync_client_test.dart` passes (9 existing + new live cases).

## Task 4 — TV UI: copy QR and pair-with-phone

Files: `lib/screens/settings/sync_screen.dart`.

- Show-code card: the QR's `data` becomes
  `'$server/pair/copy#${_outgoingLink!.code}'` where `server` is the TV's
  configured `getSyncServer()` trimmed of trailing slashes. The digits
  display and hint text stay; hint gains "or open the page".
- Join section gains "Pair with phone instead" (`TvMenuTile`, D-pad
  reachable): generates a pickup id, shows the paste-page QR
  (`'$server/pair/paste#<pickupId>'`) with the 5-minute countdown, polls
  `fetchPickup` every ~3 s with the Task-1 grace period past the displayed
  expiry, and on digits feeds them into `_join` by setting `_joinCode.text`
  and calling the existing method — no duplicated logic. Expiry → the
  existing "ask the other TV for a new code" sentence shape.
- Polling stops on dispose, on success, and on Stop/Reset navigation; no
  timer survives the screen.

Done when: `flutter analyze` clean; existing widget suites covering the
settings screens (`test/settings_polish_test.dart`) still pass.

## Task 5 — Strings, docs, review, deploy

Files: `test/fixtures/l10n_untranslated.txt`, `README.md`, `docs/NOTES.md`,
`CHANGELOG.md`, `worker/README.md` (only if the runbook needs the new
routes — one line each).

- Every new user-facing string (tiles, hints, countdown, phone pages'
  English copy is Worker-side and out of `tr()`) goes in
  `l10n_untranslated.txt`, same convention as the sports chooser.
- README: one bullet under the sync section — pair with the phone in your
  pocket instead of typing. NOTES.md: why fragments, why a separate
  `pickup` table (different TTL and body shape from `link`), why TV 2
  reuses `_join`.
- CHANGELOG: dated line, newest first.
- `security-review` skill, then remote migrate (`0002`) + `wrangler
  deploy`, then the manual pass: two TVs + a real phone (copy page, paste
  page, expiry path, mobile-data path with the phone off Wi-Fi).

Done when: `flutter analyze` clean, `test/l10n_parity_test.dart` and
`test/settings_polish_test.dart` pass, `python3 tools/preflight.py` green,
review recorded, Worker live.

---

## Not in this plan

- Approve-on-TV (deferred in the design; its own spec if pairing abuse
  shows up).
- Translated phone pages; a phone app; LAN pairing; any change to link
  crypto, snapshot format, or merge.
- A release cut. The five commits land first; a cut carries them together.

## Order and cost

1 → 2 → 3 → 4 → 5. Task 2 needs 1's endpoint shapes; 3 needs 1's wire
format; 4 needs 3; 5 needs 4. Expect five commits, no dependency changes,
no `pubspec.yaml` change.
