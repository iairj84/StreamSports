/**
 * StreamSports cloud sync store.
 *
 * One row per sync (a household), holding an opaque id, a hashed write token, a
 * version counter, device slots and the ciphertext. The Worker never sees a key:
 * the snapshot is sealed on the device with AES-256-GCM under a key derived from a
 * secret that only the TVs hold, so everything here is noise to us.
 *
 *   GET    /api/sync/<id>          -> 200 + ETag | 304 | 404 | 410
 *   PUT    /api/sync/<id>          -> 204 + ETag | 412 | 413 | 410
 *   DELETE /api/sync/<id>          -> 204 | 404
 *   DELETE /api/sync/<id>/device   -> 204 | 404
 *   PUT    /api/sync/<id>/device   -> 204 | 400 | 403 (a sealed name for the caller's slot)
 *   GET    /api/sync/<id>/devices  -> 200 JSON
 *   PUT    /api/link/<id>          -> 204
 *   GET    /api/link/<id>          -> 200, then gone (single use)
 *
 * Writes are conditional on the version: a stale `If-Match` is 412, exactly like
 * the relay's ETag. The payload is chunked because D1 caps a row at 2 MB and a
 * snapshot may reach 4 MB.
 */

const MAX_BYTES = 4 * 1024 * 1024;
const CHUNK_BYTES = 900 * 1024;
const SYNC_TTL = 90 * 24 * 60 * 60;
const LINK_TTL = 10 * 60;
const PICKUP_TTL = 5 * 60;
const PICKUP_MAX_BYTES = 64;
const MAX_DEVICES = 10;
/** Snapshot writes and deletes require this client protocol or newer. */
const PROTOCOL = 2;
/** A device's own name, sealed on the device: base64url, no padding. */
const NAME_MAX_BYTES = 512;
const NAME_RE = /^[A-Za-z0-9_-]{16,512}$/;
/** A slot prefix as `GET .../devices` shows it: the first 12 hex characters. */
const SLOT_RE = /^[0-9a-f]{12}$/;
const DEVICE_IDLE = 30 * 24 * 60 * 60;
const TOUCH_EVERY = 24 * 60 * 60;
const RATE_PER_HOUR = 1200;

const ID_RE = /^[A-Za-z0-9_-]{16,64}$/;
const TOKEN_RE = /^[A-Za-z0-9_-]{32,128}$/;
const DEVICE_RE = /^[A-Za-z0-9_-]{8,64}$/;

const encoder = new TextEncoder();

/** Fixed-window per-IP counter. Memory only: the store keeps no request log. */
const buckets = new Map();

function rateLimited(request, now) {
  const ip = request.headers.get('cf-connecting-ip') || 'local';
  const entry = buckets.get(ip);
  if (entry == null || entry.reset <= now) {
    buckets.set(ip, { count: 1, reset: now + 3600 });
    return false;
  }
  entry.count += 1;
  return entry.count > RATE_PER_HOUR;
}

function json(status, body, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', ...headers },
  });
}

function fail(status, code, headers = {}) {
  return new Response(null, {
    status,
    headers: code ? { 'x-sync-error': code, ...headers } : headers,
  });
}

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', encoder.encode(text));
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

function etag(version) {
  return `"${version}"`;
}

/** `"3"`, `3`, `W/"3"` or `*` -> the version, or null when absent/unparseable.
 * `If-None-Match` may carry a list; only the first entry is compared. */
function parseVersionTag(raw, { star = false } = {}) {
  if (raw == null) return null;
  const match = raw.split(',')[0].trim().replace(/^W\//, '').replace(/^"|"$/g, '');
  if (star && match === '*') return '*';
  const n = Number(match);
  return Number.isInteger(n) && n >= 0 ? n : null;
}

/** `If-Match: "3"`, `3`, `W/"3"` or `*` -> 3, or null when absent/unparseable. */
function parseIfMatch(request) {
  return parseVersionTag(request.headers.get('if-match'), { star: true });
}

function deviceHeader(request) {
  const raw = (request.headers.get('x-sync-device') || '').trim();
  return DEVICE_RE.test(raw) ? raw : null;
}

function protocolOf(request) {
  const raw = (request.headers.get('x-sync-protocol') || '').trim();
  const value = Number(raw);
  return Number.isInteger(value) ? value : 0;
}

async function readBody(request, max) {
  const declared = Number(request.headers.get('content-length') || 0);
  if (declared > max) return null;
  const buffer = await request.arrayBuffer();
  if (buffer.byteLength > max) return null;
  return new Uint8Array(buffer);
}

function toBytes(value) {
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  }
  if (Array.isArray(value)) return new Uint8Array(value);
  return new Uint8Array(0);
}

function blobStatements(env, id, version, bytes) {
  const statements = [];
  for (let idx = 0; ; idx += 1) {
    const start = idx * CHUNK_BYTES;
    const part = bytes.slice(start, start + CHUNK_BYTES);
    statements.push(
      env.DB.prepare(
        'INSERT OR REPLACE INTO chunk (id, version, idx, data) VALUES (?, ?, ?, ?)',
      ).bind(id, version, idx, part.buffer),
    );
    if (start + CHUNK_BYTES >= bytes.length) break;
  }
  return statements;
}

async function putBlob(env, id, version, bytes) {
  await env.DB.batch(blobStatements(env, id, version, bytes));
}

async function readBlob(env, id, version) {
  const { results } = await env.DB.prepare(
    'SELECT data FROM chunk WHERE id = ? AND version = ? ORDER BY idx',
  )
    .bind(id, version)
    .all();
  if (!results || results.length === 0) return null;
  const parts = results.map((row) => toBytes(row.data));
  const total = parts.reduce((n, part) => n + part.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function slotsOf(row) {
  try {
    const parsed = JSON.parse(row.devices || '[]');
    return Array.isArray(parsed) ? parsed.filter((s) => s && s.h) : [];
  } catch {
    return [];
  }
}

/**
 * Enroll (or re-see) this device. Returns the slot list and whether the stored
 * slots actually changed, or null when the sync is full of other devices — an
 * eleventh TV gets refused rather than evicting someone silently.
 *
 * Known devices keep their old `seen` stamp unless [touchAlways] is set or a
 * day has passed, so routine GETs do not rewrite the row just to say `seen`
 * moved by a few seconds. PUTs already write the row and use [touchAlways].
 */
function enroll(slots, hashed, now, { touchAlways = false } = {}) {
  const live = slots.filter((s) => now - (s.seen || 0) < DEVICE_IDLE);
  const pruned = live.length !== slots.length;
  const seen = live.find((s) => s.h === hashed);
  if (seen) {
    const due = touchAlways || now - (seen.seen || 0) >= TOUCH_EVERY;
    const changed = due && seen.seen !== now;
    if (changed) seen.seen = now;
    return { slots: live, changed: changed || pruned };
  }
  if (live.length >= MAX_DEVICES) return null;
  live.push({ h: hashed, seen: now });
  return { slots: live, changed: true };
}

async function loadRow(env, id) {
  return env.DB.prepare('SELECT * FROM sync WHERE id = ?').bind(id).first();
}

async function dropSync(env, id) {
  await env.DB.batch([
    env.DB.prepare('DELETE FROM chunk WHERE id = ?').bind(id),
    env.DB.prepare('DELETE FROM sync WHERE id = ?').bind(id),
  ]);
}

async function handleSync(request, env, id, now) {
  const token = (request.headers.get('x-sync-token') || '').trim();
  if (!TOKEN_RE.test(token)) return fail(403, 'token');
  // Old app builds still have merge and restore bugs that can overwrite newer
  // household settings. Let them read, but refuse snapshot writes and deletes
  // until they update. Device slot cleanup stays allowed.
  if ((request.method === 'PUT' || request.method === 'DELETE') &&
      protocolOf(request) < PROTOCOL) {
    return fail(426, 'upgrade');
  }
  const hashedToken = await sha256Hex(token);
  const row = await loadRow(env, id);

  if (request.method === 'GET') {
    if (!row) return fail(404, 'missing');
    if (row.revoked) return fail(410, 'revoked');
    if (row.expires_at <= now) {
      await dropSync(env, id);
      return fail(404, 'missing');
    }
    if (row.token_hash !== hashedToken) return fail(403, 'token');

    const sealedName = (request.headers.get('x-sync-name') || '').trim();
    if (sealedName && !NAME_RE.test(sealedName)) return fail(400, 'name');

    const device = deviceHeader(request);
    const hashedDevice = device ? await sha256Hex(device) : null;
    let slots = slotsOf(row);
    let dirty = false;
    if (hashedDevice) {
      const next = enroll(slots, hashedDevice, now);
      if (next == null) return fail(403, 'device-limit', { 'x-sync-max-devices': `${MAX_DEVICES}` });
      slots = next.slots;
      if (next.changed) dirty = true;
    }
    // The name rides every round, so a device that never opens the Sync screen
    // still shows a name on the others. Unchanged names cost no write.
    if (sealedName && hashedDevice) {
      const own = slots.find((s) => s.h === hashedDevice);
      // A name someone typed on another device is locked: the device it belongs
      // to reports its own name every round, and that must not undo the choice.
      if (own && !own.l && own.n !== sealedName) {
        own.n = sealedName;
        dirty = true;
      }
    }
    if (now - (row.touched_at || 0) >= TOUCH_EVERY) dirty = true;
    if (dirty) {
      await env.DB.prepare(
        'UPDATE sync SET devices = ?, expires_at = ?, touched_at = ? WHERE id = ?',
      )
        .bind(JSON.stringify(slots), now + SYNC_TTL, now, id)
        .run();
    }

    const ifNoneMatch = request.headers.get('if-none-match');
    if (ifNoneMatch != null && parseIfMatchLike(ifNoneMatch) === row.version) {
      return new Response(null, { status: 304, headers: { etag: etag(row.version) } });
    }
    const body = await readBlob(env, id, row.version);
    if (body == null) return fail(404, 'missing');
    return new Response(body, {
      status: 200,
      headers: {
        etag: etag(row.version),
        'content-type': 'application/octet-stream',
        'cache-control': 'no-store',
      },
    });
  }

  if (request.method === 'PUT') {
    const ifMatch = parseIfMatch(request);
    if (ifMatch == null) return fail(428, 'precondition');
    const body = await readBody(request, MAX_BYTES);
    if (body == null) return fail(413, 'too-large');

    if (!row) {
      if (ifMatch !== 0) return fail(404, 'missing');
      const device = deviceHeader(request);
      const hashedDevice = device ? await sha256Hex(device) : null;
      const firstName = (request.headers.get('x-sync-name') || '').trim();
      if (firstName && !NAME_RE.test(firstName)) return fail(400, 'name');
      try {
        // One D1 batch is one transaction: a failed chunk write cannot leave a
        // version-1 row that has no readable snapshot and blocks a retry.
        await env.DB.batch([
          env.DB.prepare(
            `INSERT INTO sync (id, token_hash, version, size, devices, expires_at, touched_at, revoked)
             VALUES (?, ?, 1, ?, ?, ?, ?, 0)`,
          ).bind(
            id,
            hashedToken,
            body.length,
            JSON.stringify(
              hashedDevice
                ? [{ h: hashedDevice, seen: now, ...(firstName ? { n: firstName } : {}) }]
                : [],
            ),
            now + SYNC_TTL,
            now,
          ),
          ...blobStatements(env, id, 1, body),
        ]);
      } catch {
        // Lost a create race or the batch failed: D1 rolled back both the row
        // and its chunks, so a later retry with If-Match "0" can try again.
        return fail(412, 'conflict');
      }
      return new Response(null, { status: 204, headers: { etag: etag(1) } });
    }

    if (row.revoked) return fail(410, 'revoked');
    if (row.token_hash !== hashedToken) return fail(403, 'token');
    if (ifMatch !== row.version) return fail(412, 'conflict');

    const revoke = request.headers.get('x-sync-revoke') === '1';
    if (revoke) {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM chunk WHERE id = ?').bind(id),
        env.DB.prepare(
          `UPDATE sync SET version = version + 1, size = 0, devices = '[]',
             expires_at = ?, touched_at = ?, revoked = 1 WHERE id = ?`,
        ).bind(now + 30 * 24 * 60 * 60, now, id),
      ]);
      return new Response(null, { status: 204, headers: { etag: etag(row.version + 1) } });
    }

    const device = deviceHeader(request);
    const hashedDevice = device ? await sha256Hex(device) : null;
    let slots = slotsOf(row);
    if (hashedDevice) {
      const next = enroll(slots, hashedDevice, now, { touchAlways: true });
      if (next == null) return fail(403, 'device-limit', { 'x-sync-max-devices': `${MAX_DEVICES}` });
      slots = next.slots;
    }
    const sealedName = (request.headers.get('x-sync-name') || '').trim();
    if (sealedName && !NAME_RE.test(sealedName)) return fail(400, 'name');
    if (sealedName && hashedDevice) {
      const own = slots.find((s) => s.h === hashedDevice);
      if (own && !own.l) own.n = sealedName;
    }

    const version = row.version + 1;
    await putBlob(env, id, version, body);
    const result = await env.DB.prepare(
      `UPDATE sync SET version = ?, size = ?, devices = ?, expires_at = ?, touched_at = ?
       WHERE id = ? AND version = ? AND revoked = 0`,
    )
      .bind(version, body.length, JSON.stringify(slots), now + SYNC_TTL, now, id, row.version)
      .run();
    if ((result.meta?.changes ?? 0) === 0) {
      // Another device committed between our read and our write; the chunks we
      // just wrote belong to a version nobody will read.
      await env.DB.prepare('DELETE FROM chunk WHERE id = ? AND version = ?').bind(id, version).run();
      return fail(412, 'conflict');
    }
    await env.DB.prepare('DELETE FROM chunk WHERE id = ? AND version < ?').bind(id, version).run();
    return new Response(null, { status: 204, headers: { etag: etag(version) } });
  }

  if (request.method === 'DELETE') {
    if (!row) return fail(404, 'missing');
    if (row.token_hash !== hashedToken) return fail(403, 'token');
    await dropSync(env, id);
    return new Response(null, { status: 204 });
  }

  return fail(405, null, { allow: 'GET, PUT, DELETE' });
}

/** `If-None-Match` may carry a list; only an exact version match is a 304. */
function parseIfMatchLike(raw) {
  return parseVersionTag(raw);
}

/**
 * One slot. `DELETE` frees the caller's own slot (this device is leaving). `PUT`
 * stores a name, sealed on the device, so a name like "Office TV" is as
 * unreadable here as the snapshot. The caller names its own slot, or another
 * slot it names with `X-Sync-Slot`; a typed name is locked, so the device it
 * belongs to cannot undo it by reporting its own name on the next round.
 */
async function handleDevice(request, env, id, now) {
  if (request.method !== 'DELETE' && request.method !== 'PUT') {
    return fail(405, null, { allow: 'DELETE, PUT' });
  }
  const token = (request.headers.get('x-sync-token') || '').trim();
  if (!TOKEN_RE.test(token)) return fail(403, 'token');
  const device = deviceHeader(request);
  if (!device) return fail(400, 'device');
  const row = await loadRow(env, id);
  if (!row) return fail(404, 'missing');
  if (row.token_hash !== (await sha256Hex(token))) return fail(403, 'token');
  const hashed = await sha256Hex(device);
  const slots = slotsOf(row);

  if (request.method === 'PUT') {
    // Only a device on the sync names a slot; a valid token alone is not a seat.
    if (!slots.some((s) => s.h === hashed)) return fail(403, 'device');
    const target = (request.headers.get('x-sync-slot') || '').trim();
    if (target && !SLOT_RE.test(target)) return fail(400, 'slot');
    const named = target
      ? slots.find((s) => s.h.startsWith(target))
      : slots.find((s) => s.h === hashed);
    if (!named) return fail(404, 'missing');
    const body = await readBody(request, NAME_MAX_BYTES);
    if (body == null) return fail(413, 'too-large');
    const sealed = new TextDecoder().decode(body).trim();
    if (!NAME_RE.test(sealed)) return fail(400, 'name');
    named.n = sealed;
    named.l = 1;
    await env.DB.prepare('UPDATE sync SET devices = ? WHERE id = ?')
      .bind(JSON.stringify(slots), id)
      .run();
    return new Response(null, { status: 204 });
  }

  await env.DB.prepare('UPDATE sync SET devices = ? WHERE id = ?')
    .bind(JSON.stringify(slots.filter((s) => s.h !== hashed)), id)
    .run();
  return new Response(null, { status: 204 });
}

async function handleDevices(request, env, id) {
  if (request.method !== 'GET') return fail(405, null, { allow: 'GET' });
  const token = (request.headers.get('x-sync-token') || '').trim();
  if (!TOKEN_RE.test(token)) return fail(403, 'token');
  const row = await loadRow(env, id);
  if (!row) return fail(404, 'missing');
  if (row.token_hash !== (await sha256Hex(token))) return fail(403, 'token');
  const own = deviceHeader(request);
  const hashed = own ? await sha256Hex(own) : null;
  return json(200, {
    version: row.version,
    max: MAX_DEVICES,
    devices: slotsOf(row).map((s) => ({
      slot: s.h.slice(0, 12),
      seen: s.seen,
      name: typeof s.n === 'string' ? s.n : null,
      locked: s.l === 1,
      you: hashed != null && s.h === hashed,
    })),
  });
}

import copyPage from './pages/copy.html';
import pastePage from './pages/paste.html';
import recoverPage from './pages/recover.html';

function pageResponse(html) {
  return new Response(html, {
    status: 200,
    headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' },
  });
}

async function handleLink(request, env, id, now) {
  if (request.method === 'PUT') {
    const body = await readBody(request, 64 * 1024);
    if (body == null) return fail(413, 'too-large');
    await env.DB.prepare(
      'INSERT OR REPLACE INTO link (id, blob, expires_at) VALUES (?, ?, ?)',
    )
      .bind(id, body.slice().buffer, now + LINK_TTL)
      .run();
    return new Response(null, { status: 204 });
  }
  if (request.method === 'GET') {
    const row = await env.DB.prepare('SELECT blob, expires_at FROM link WHERE id = ?')
      .bind(id)
      .first();
    if (!row || row.expires_at <= now) {
      if (row) await env.DB.prepare('DELETE FROM link WHERE id = ?').bind(id).run();
      return fail(404, 'missing');
    }
    // Single use: the code works once, for one device.
    await env.DB.prepare('DELETE FROM link WHERE id = ?').bind(id).run();
    return new Response(toBytes(row.blob), {
      status: 200,
      headers: { 'content-type': 'application/octet-stream', 'cache-control': 'no-store' },
    });
  }
  return fail(405, null, { allow: 'GET, PUT' });
}

async function handlePickup(request, env, id, now) {
  if (request.method === 'PUT') {
    const body = await readBody(request, PICKUP_MAX_BYTES);
    if (body == null) return fail(413, 'too-large');
    let code = '';
    try {
      code = new TextDecoder().decode(body).trim();
    } catch {
      return fail(400, 'code');
    }
    if (!/^[0-9]{16}$/.test(code)) return fail(400, 'code');
    await env.DB.prepare(
      'INSERT OR REPLACE INTO pickup (id, code, expires_at) VALUES (?, ?, ?)',
    )
      .bind(id, code, now + PICKUP_TTL)
      .run();
    return new Response(null, { status: 204, headers: { 'cache-control': 'no-store' } });
  }
  if (request.method === 'GET') {
    const row = await env.DB.prepare('SELECT code, expires_at FROM pickup WHERE id = ?')
      .bind(id)
      .first();
    if (!row || row.expires_at <= now) {
      if (row) await env.DB.prepare('DELETE FROM pickup WHERE id = ?').bind(id).run();
      return fail(404, 'missing');
    }
    // Single use: the TV collects the digits once.
    await env.DB.prepare('DELETE FROM pickup WHERE id = ?').bind(id).run();
    return new Response(row.code, {
      status: 200,
      headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' },
    });
  }
  return fail(405, null, { allow: 'GET, PUT' });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const now = Math.floor(Date.now() / 1000);
    if (url.pathname === '/health') return json(200, { ok: true });
    if (request.method === 'GET' && url.pathname === '/pair/copy') return pageResponse(copyPage);
    if (request.method === 'GET' && url.pathname === '/pair/paste') return pageResponse(pastePage);
    if (request.method === 'GET' && url.pathname === '/pair/recover') return pageResponse(recoverPage);
    if (rateLimited(request, now)) return fail(429, 'rate');

    const parts = url.pathname.split('/').filter(Boolean);
    if (parts[0] !== 'api' || parts.length < 3) return fail(404, 'missing');
    const kind = parts[1];
    const id = parts[2];
    if (!ID_RE.test(id)) return fail(400, 'id');

    try {
      if (kind === 'sync') {
        if (parts.length === 3) return await handleSync(request, env, id, now);
        if (parts.length === 4 && parts[3] === 'device') {
          return await handleDevice(request, env, id, now);
        }
        if (parts.length === 4 && parts[3] === 'devices') {
          return await handleDevices(request, env, id);
        }
        return fail(404, 'missing');
      }
      if (kind === 'link' && parts.length === 3) {
        return await handleLink(request, env, id, now);
      }
      if (kind === 'pickup' && parts.length === 3) {
        return await handlePickup(request, env, id, now);
      }
      return fail(404, 'missing');
    } catch (error) {
      console.error('sync store failed', error?.message ?? error);
      return fail(500, 'failed');
    }
  },

  /** Expiry sweep: syncs 90 days cold, link codes after ten minutes, orphan chunks. */
  async scheduled(_event, env) {
    const now = Math.floor(Date.now() / 1000);
    const dead = await env.DB.prepare('SELECT id FROM sync WHERE expires_at <= ? AND revoked = 0')
      .bind(now)
      .all();
    for (const row of dead.results ?? []) await dropSync(env, row.id);
    await env.DB.batch([
      env.DB.prepare('DELETE FROM link WHERE expires_at <= ?').bind(now),
      env.DB.prepare('DELETE FROM pickup WHERE expires_at <= ?').bind(now),
      env.DB.prepare('DELETE FROM chunk WHERE id NOT IN (SELECT id FROM sync)'),
      env.DB.prepare(
        'DELETE FROM chunk WHERE version <> (SELECT s.version FROM sync s WHERE s.id = chunk.id)',
      ),
    ]);
  },
};
