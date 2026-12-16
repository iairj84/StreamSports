# Cloud sync store

The server half of StreamSports cloud sync: a Cloudflare Worker with a D1 database.
It stores one encrypted snapshot per household plus a hashed write token, a version
counter and device slots. It never holds a key and never sees a preference — the
snapshot is sealed on the TV with AES-256-GCM under a key derived from a secret that
exists only on the paired devices.

Design: [`docs/superpowers/specs/2026-12-04-cloud-sync-design.md`](../docs/superpowers/specs/2026-12-04-cloud-sync-design.md).
Phone pairing: [`docs/superpowers/specs/2026-12-04-phone-pairing-design.md`](../docs/superpowers/specs/2026-12-04-phone-pairing-design.md).

## Local

```sh
cd worker
npm install
npm run migrate        # create the schema in the local D1
npm run dev            # workerd on http://127.0.0.1:8799
npm test               # integration tests against that server
```

`npm run dev` and `npm test` run in separate shells; the tests read `SYNC_BASE` if you
move the port. Nothing here needs a Cloudflare account — `wrangler dev --local` runs
the real Worker runtime with a local SQLite-backed D1.

## API

All `/api/sync/<id>` calls send `X-Sync-Token` (a hashed write token) and, from a
paired TV, `X-Sync-Device` (a random per-device id, 8–64 chars). Snapshot writes
and deletes also send `X-Sync-Protocol: 2`; older builds can still read and free
their own slot, but get `426` with `X-Sync-Error: upgrade` on snapshot writes so
their old merge bugs cannot overwrite a newer household.

| Call | Result |
| --- | --- |
| `GET /api/sync/<id>` | `200` + body + `ETag: "<version>"`, `304` on `If-None-Match`, `404` before the first push, `410` after a reset |
| `PUT /api/sync/<id>` | `If-Match: "<version>"` (`"0"` creates) → `204` + new `ETag`; `412` when another device wrote first, `413` over 4 MB, `403` wrong token, `426` old client protocol, `428` without a version |
| `DELETE /api/sync/<id>` | `204` removes the snapshot and its row; `426` old client protocol |
| `DELETE /api/sync/<id>/device` | `204` frees this device's slot |
| `GET /api/sync/<id>/devices` | live slots, with `you` on the caller's own |
| `PUT` / `GET /api/link/<id>` | a 10-minute, single-use link code envelope |
| `PUT` / `GET /api/pickup/<id>` | a 5-minute, single-use 16-digit stage for phone pairing |
| `GET /pair/copy`, `GET /pair/paste`, `GET /pair/recover` | static phone pages; secrets stay in URL fragments, `no-store` |

`PUT` with `X-Sync-Revoke: 1` overwrites the snapshot with an opaque reset marker,
drops every device slot and answers `410` for 30 days afterwards.

## Limits and shape

- 4 MB per snapshot, stored in 900 KB chunks (D1 caps a row at 2 MB).
- 10 devices per sync; an eleventh is `403` with `X-Sync-Error: device-limit`. A device
  silent for 30 days loses its slot.
- A device names its own slot. Every sync round carries the name sealed on the
  device (base64url, at most 512 bytes) in `X-Sync-Name`, so a device that never
  opens the Sync screen still publishes it; `PUT /api/sync/<id>/device` does the
  same on its own, for the pencil in the app. The store holds a name like
  "Office TV" as bytes it cannot read, and `GET /api/sync/<id>/devices` returns it
  as `name`. Any device on the sync may name any slot (`X-Sync-Slot` picks the
  row); a name set this way is locked, so the slot's own device cannot overwrite
  it by reporting its own name on the next round. Naming the slot again replaces
  it. Only a device with a slot may name one.
- A sync expires after 90 days with no check-in; a `GET` or `PUT` refreshes it at most
  once a day. A routine GET or `304` writes nothing: only a new device slot, a changed
  name, or that daily check-in updates the row. The five-minute cron also removes expired
  link and pickup codes and orphan chunks.
- Snapshot creation writes the sync row and all of its chunks in one D1 batch, so a
  failed chunk write leaves no half-created sync behind.
- 1,200 requests per hour per IP, counted in memory only. No request log, no stored
  IP addresses.

## Deploy

Needs the owner's Cloudflare account. Nothing above does.

```sh
cd worker
npx wrangler login
npx wrangler d1 create streamsports-sync          # paste the id into wrangler.jsonc
npx wrangler d1 execute streamsports-sync --remote --file=./migrations/0001_init.sql
npx wrangler d1 execute streamsports-sync --remote --file=./migrations/0002_pickup.sql
npx wrangler deploy
```

The Worker URL becomes the app's sync address (Settings → Devices & app → Sync
between TVs). Keep the endpoint's address in the app's settings, not in the build:
a household that later runs its own relay only changes the field.
