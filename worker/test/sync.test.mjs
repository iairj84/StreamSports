// Runs against a local `wrangler dev` (npm run dev). No network, no account:
// the Worker runs in workerd with a local D1.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readdirSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath } from 'node:url';

const BASE = process.env.SYNC_BASE || 'http://127.0.0.1:8799';
const D1_STATE_DIR = fileURLToPath(
  new URL('../.wrangler/state/v3/d1/miniflare-D1DatabaseObject', import.meta.url),
);

function d1Files() {
  try {
    return readdirSync(D1_STATE_DIR)
      .filter((name) => name.endsWith('.sqlite') && name !== 'metadata.sqlite')
      .map((name) => join(D1_STATE_DIR, name));
  } catch {
    return [];
  }
}

/** Find the local D1 database that stores [id], so tests can inspect writes. */
function liveDbFile(id) {
  for (const file of d1Files()) {
    let db;
    try {
      db = new DatabaseSync(file);
      const found = db.prepare('SELECT id FROM sync WHERE id = ?').get(id);
      db.close();
      if (found) return file;
    } catch {
      try {
        db?.close();
      } catch {
        // Not the live database.
      }
    }
  }
  throw new Error(`no local D1 database holds sync ${id}`);
}

function withLiveDb(id, fn) {
  const db = new DatabaseSync(liveDbFile(id));
  db.exec('PRAGMA busy_timeout = 5000');
  try {
    return fn(db);
  } finally {
    db.close();
  }
}

function syncRow(id) {
  return withLiveDb(id, (db) =>
    db.prepare(
      'SELECT version, size, devices, expires_at, touched_at, revoked FROM sync WHERE id = ?',
    ).get(id));
}

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function rand(n) {
  const alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  let out = '';
  for (let i = 0; i < n; i += 1) out += alphabet[Math.floor(Math.random() * alphabet.length)];
  return out;
}

const newId = () => rand(24);
const newToken = () => rand(40);
const newDevice = () => rand(16);

function headers(token, extra = {}) {
  return { 'x-sync-token': token, 'x-sync-protocol': '2', ...extra };
}

async function create(id, token, body, device) {
  return fetch(`${BASE}/api/sync/${id}`, {
    method: 'PUT',
    headers: headers(token, {
      'if-match': '"0"',
      'content-type': 'application/octet-stream',
      ...(device ? { 'x-sync-device': device } : {}),
    }),
    body,
  });
}

async function put(id, token, version, body, extra = {}) {
  return fetch(`${BASE}/api/sync/${id}`, {
    method: 'PUT',
    headers: headers(token, {
      'if-match': `"${version}"`,
      'content-type': 'application/octet-stream',
      ...extra,
    }),
    body,
  });
}

async function get(id, token, extra = {}) {
  return fetch(`${BASE}/api/sync/${id}`, { headers: headers(token, extra) });
}

test('create, read back, and the version advances', async () => {
  const id = newId();
  const token = newToken();
  const payload = new TextEncoder().encode('sealed bytes');

  const created = await create(id, token, payload);
  assert.equal(created.status, 204);
  assert.equal(created.headers.get('etag'), '"1"');

  const read = await get(id, token);
  assert.equal(read.status, 200);
  assert.equal(read.headers.get('etag'), '"1"');
  assert.deepEqual(new Uint8Array(await read.arrayBuffer()), payload);

  const updated = await put(id, token, 1, new TextEncoder().encode('second'));
  assert.equal(updated.status, 204);
  assert.equal(updated.headers.get('etag'), '"2"');
  assert.equal(await (await get(id, token)).text(), 'second');
});

test('an old client can read but cannot write or delete the snapshot', async () => {
  const id = newId();
  const token = newToken();
  await create(id, token, new TextEncoder().encode('current'));

  const oldPut = await fetch(`${BASE}/api/sync/${id}`, {
    method: 'PUT',
    headers: {
      'x-sync-token': token,
      'if-match': '"1"',
      'content-type': 'application/octet-stream',
    },
    body: new TextEncoder().encode('old'),
  });
  assert.equal(oldPut.status, 426);
  assert.equal(oldPut.headers.get('x-sync-error'), 'upgrade');
  assert.equal(await (await get(id, token)).text(), 'current');

  const oldReset = await fetch(`${BASE}/api/sync/${id}`, {
    method: 'PUT',
    headers: {
      'x-sync-token': token,
      'if-match': '"1"',
      'x-sync-revoke': '1',
    },
    body: new Uint8Array(0),
  });
  assert.equal(oldReset.status, 426);
  assert.equal((await get(id, token)).status, 200);

  const oldDelete = await fetch(`${BASE}/api/sync/${id}`, {
    method: 'DELETE',
    headers: { 'x-sync-token': token },
  });
  assert.equal(oldDelete.status, 426);
  assert.equal((await get(id, token)).status, 200);
});

test('a stale If-Match is 412 and changes nothing', async () => {
  const id = newId();
  const token = newToken();
  await create(id, token, new TextEncoder().encode('one'));

  assert.equal((await put(id, token, 1, new TextEncoder().encode('two'))).status, 204);
  const stale = await put(id, token, 1, new TextEncoder().encode('stale'));
  assert.equal(stale.status, 412);
  assert.equal(stale.headers.get('x-sync-error'), 'conflict');
  assert.equal(await (await get(id, token)).text(), 'two');
});

test('unknown id is 404, wrong token is 403, moving without a version is 428', async () => {
  const id = newId();
  assert.equal((await get(id, newToken())).status, 404);

  const token = newToken();
  await create(id, token, new TextEncoder().encode('x'));
  assert.equal((await get(id, newToken())).status, 403);
  assert.equal((await put(id, newToken(), 1, new TextEncoder().encode('y'))).status, 403);

  const unconditional = await fetch(`${BASE}/api/sync/${id}`, {
    method: 'PUT',
    headers: headers(token),
    body: new TextEncoder().encode('y'),
  });
  assert.equal(unconditional.status, 428);
});

test('If-None-Match answers 304 without resending the snapshot', async () => {
  const id = newId();
  const token = newToken();
  await create(id, token, new TextEncoder().encode('snapshot'));

  const notModified = await get(id, token, { 'if-none-match': '"1"' });
  assert.equal(notModified.status, 304);

  const moved = await get(id, token, { 'if-none-match': '"7"' });
  assert.equal(moved.status, 200);
});

test('routine GET and 304 polls do not write D1', async () => {
  const id = newId();
  const token = newToken();
  const device = newDevice();
  await create(id, token, new TextEncoder().encode('snapshot'), device);
  const before = syncRow(id);

  await wait(1100);
  const read = await get(id, token, { 'x-sync-device': device });
  assert.equal(read.status, 200);
  assert.deepEqual(syncRow(id), before, 'a routine GET must not rewrite the row');

  const notModified = await get(id, token, {
    'x-sync-device': device,
    'if-none-match': '"1"',
  });
  assert.equal(notModified.status, 304);
  assert.deepEqual(syncRow(id), before, 'a routine 304 must not rewrite the row');
});

test('a new device enrolls once, then its conditional GETs are read-only', async () => {
  const id = newId();
  const token = newToken();
  const first = newDevice();
  const second = newDevice();
  await create(id, token, new TextEncoder().encode('snapshot'), first);
  const before = syncRow(id);

  const enrolled = await get(id, token, { 'x-sync-device': second });
  assert.equal(enrolled.status, 200);
  const afterEnroll = syncRow(id);
  assert.notEqual(afterEnroll.devices, before.devices,
    'the first GET from a new device saves its slot');

  await wait(1100);
  const notModified = await get(id, token, {
    'x-sync-device': second,
    'if-none-match': '"1"',
  });
  assert.equal(notModified.status, 304);
  assert.deepEqual(syncRow(id), afterEnroll,
    'later 304 polls do not rewrite the enrolled row');
});

test('a failed snapshot create leaves no row and can be retried', async () => {
  const probe = newId();
  const token = newToken();
  await create(probe, token, new TextEncoder().encode('probe'));

  const id = newId();
  const db = new DatabaseSync(liveDbFile(probe));
  db.exec('PRAGMA busy_timeout = 5000');
  db.exec("CREATE TRIGGER fail_chunk BEFORE INSERT ON chunk BEGIN SELECT RAISE(ABORT, 'fault'); END");
  let failed;
  try {
    failed = await create(id, token, new TextEncoder().encode('first'));
  } finally {
    db.exec('DROP TRIGGER IF EXISTS fail_chunk');
    db.close();
  }
  assert.notEqual(failed.status, 204, 'the failed batch is reported as a conflict');
  assert.equal((await get(id, token)).status, 404,
    'no version-1 sync row survives without its chunks');

  const retry = await create(id, token, new TextEncoder().encode('first'));
  assert.equal(retry.status, 204, 'the retry with If-Match 0 can create');
  assert.equal(await (await get(id, token)).text(), 'first');
});

test('a 1.5 MB snapshot survives the chunked store intact', async () => {
  const id = newId();
  const token = newToken();
  const payload = new Uint8Array(1_500_000);
  for (let i = 0; i < payload.length; i += 1) payload[i] = (i * 31) % 251;

  assert.equal((await create(id, token, payload)).status, 204);
  const read = new Uint8Array(await (await get(id, token)).arrayBuffer());
  assert.equal(read.length, payload.length);
  assert.deepEqual(read.subarray(0, 4096), payload.subarray(0, 4096));
  assert.deepEqual(
    read.subarray(read.length - 4096),
    payload.subarray(payload.length - 4096),
  );
  // The seam between chunks must line up, not just the ends.
  assert.deepEqual(
    read.subarray(895_000, 905_000),
    payload.subarray(895_000, 905_000),
  );
});

test('over 4 MB is 413', async () => {
  const id = newId();
  const token = newToken();
  const tooBig = new Uint8Array(4 * 1024 * 1024 + 1);
  const response = await create(id, token, tooBig);
  assert.equal(response.status, 413);
  assert.equal((await get(id, token)).status, 404);
});

test('ten devices fit and an eleventh is refused with the limit header', async () => {
  const id = newId();
  const token = newToken();
  const devices = Array.from({ length: 10 }, newDevice);
  await create(id, token, new TextEncoder().encode('1'), devices[0]);

  for (const device of devices.slice(1)) {
    assert.equal(
      (await get(id, token, { 'x-sync-device': device })).status,
      200,
      'a device within the limit is admitted',
    );
  }

  const eleventh = await get(id, token, { 'x-sync-device': newDevice() });
  assert.equal(eleventh.status, 403);
  assert.equal(eleventh.headers.get('x-sync-error'), 'device-limit');
  assert.equal(eleventh.headers.get('x-sync-max-devices'), '10');

  const list = await fetch(`${BASE}/api/sync/${id}/devices`, {
    headers: headers(token, { 'x-sync-device': devices[1] }),
  });
  assert.equal(list.status, 200);
  const body = await list.json();
  assert.equal(body.devices.length, 10);
  assert.equal(body.devices.filter((d) => d.you).length, 1);

  const freed = await fetch(`${BASE}/api/sync/${id}/device`, {
    method: 'DELETE',
    headers: headers(token, { 'x-sync-device': devices[2] }),
  });
  assert.equal(freed.status, 204);
  assert.equal(
    (await get(id, token, { 'x-sync-device': newDevice() })).status,
    200,
    'the freed slot is usable',
  );
});

test('a reset leaves a marker and the old id answers 410 afterwards', async () => {
  const id = newId();
  const token = newToken();
  await create(id, token, new TextEncoder().encode('before'));

  const reset = await put(id, token, 1, new Uint8Array(0), { 'x-sync-revoke': '1' });
  assert.equal(reset.status, 204);

  const after = await get(id, token);
  assert.equal(after.status, 410);
  assert.equal(after.headers.get('x-sync-error'), 'revoked');
  assert.equal((await put(id, token, 2, new TextEncoder().encode('x'))).status, 410);
});

test('link codes are single use', async () => {
  const id = newId();
  const blob = new TextEncoder().encode('secret envelope');
  const put_ = await fetch(`${BASE}/api/link/${id}`, { method: 'PUT', body: blob });
  assert.equal(put_.status, 204);

  const first = await fetch(`${BASE}/api/link/${id}`);
  assert.equal(first.status, 200);
  assert.deepEqual(new Uint8Array(await first.arrayBuffer()), blob);

  assert.equal((await fetch(`${BASE}/api/link/${id}`)).status, 404);
});

test('deleting the sync removes the snapshot as well', async () => {
  const id = newId();
  const token = newToken();
  await create(id, token, new TextEncoder().encode('gone'));
  assert.equal((await fetch(`${BASE}/api/sync/${id}`, { method: 'DELETE', headers: headers(token) })).status, 204);
  assert.equal((await get(id, token)).status, 404);
});

test('pickup put/get round-trips once, then the second read is 404', async () => {
  const id = newId();
  const code = '1234567890123456';
  const stored = await fetch(`${BASE}/api/pickup/${id}`, { method: 'PUT', body: code });
  assert.equal(stored.status, 204);
  assert.equal(stored.headers.get('cache-control'), 'no-store');

  const first = await fetch(`${BASE}/api/pickup/${id}`);
  assert.equal(first.status, 200);
  assert.equal(first.headers.get('content-type'), 'text/plain; charset=utf-8');
  assert.equal(first.headers.get('cache-control'), 'no-store');
  assert.equal(await first.text(), code);

  const second = await fetch(`${BASE}/api/pickup/${id}`);
  assert.equal(second.status, 404);
  assert.equal(second.headers.get('x-sync-error'), 'missing');
});

test('pickup rejects non-digit, short, and long bodies with 400', async () => {
  for (const bad of ['1234abcd90123456', '12345678', '12345678901234567890', '', '  1234-5678-9012-3456  ']) {
    const id = newId();
    const response = await fetch(`${BASE}/api/pickup/${id}`, { method: 'PUT', body: bad });
    assert.equal(response.status, 400, `body ${JSON.stringify(bad)} is rejected`);
    assert.equal(response.headers.get('x-sync-error'), 'code');
    assert.equal((await fetch(`${BASE}/api/pickup/${id}`)).status, 404);
  }
});

test('pickup rejects an oversized body with 413', async () => {
  const id = newId();
  const response = await fetch(`${BASE}/api/pickup/${id}`, {
    method: 'PUT',
    body: '1'.repeat(65),
  });
  assert.equal(response.status, 413);
  assert.equal((await fetch(`${BASE}/api/pickup/${id}`)).status, 404);
});

test('unknown pickup ids are 404', async () => {
  const response = await fetch(`${BASE}/api/pickup/${newId()}`);
  assert.equal(response.status, 404);
  assert.equal(response.headers.get('x-sync-error'), 'missing');
});

test('pair pages serve HTML with no-store', async () => {
  for (const path of ['/pair/copy', '/pair/paste', '/pair/recover']) {
    const response = await fetch(`${BASE}${path}`);
    assert.equal(response.status, 200, path);
    assert.match(response.headers.get('content-type') || '', /text\/html/);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    const html = await response.text();
    assert.match(html, /<html/i);
  }
});

test('a device names its own slot and another device reads the sealed name', async () => {
  const id = newId();
  const token = newToken();
  const one = newDevice();
  const two = newDevice();
  const sealed = 'abcdefghijklmnopqrstuvwxyz012345';
  const list = async (device) => {
    const response = await fetch(`${BASE}/api/sync/${id}/devices`, {
      headers: headers(token, { 'x-sync-device': device }),
    });
    assert.equal(response.status, 200);
    return response.json();
  };
  const name = (device, body) =>
    fetch(`${BASE}/api/sync/${id}/device`, {
      method: 'PUT',
      headers: headers(token, { 'x-sync-device': device, 'content-type': 'text/plain' }),
      body,
    });

  await create(id, token, new TextEncoder().encode('sealed'), one);
  // A sync read enrolls the second device; listing the slots alone does not.
  assert.equal((await get(id, token, { 'x-sync-device': two })).status, 200);
  const before = await list(two);
  assert.equal(before.devices.length, 2);
  assert.equal(before.devices.every((d) => d.name === null), true, 'no names yet');

  assert.equal((await name(one, sealed)).status, 204);
  const after = await list(two);
  const named = after.devices.filter((d) => d.name === sealed);
  assert.equal(named.length, 1, 'the name lands on the slot that set it');
  assert.equal(named[0].you, false, 'and reads as another device');
  assert.equal(after.devices.find((d) => d.you).name, null,
    'a device that never named itself stays unnamed');

  assert.equal((await name(newDevice(), sealed)).status, 403,
    'a device with no slot cannot name one');

  // A normal sync round carries the name in a header: no device route call.
  const three = newDevice();
  const roundName = 'fedcba9876543210fedcba';
  const round = await get(id, token, { 'x-sync-device': three, 'x-sync-name': roundName });
  assert.equal(round.status, 200);
  const withHeader = await list(one);
  assert.equal(withHeader.devices.filter((d) => d.name === roundName).length, 1,
    'the round put the name on the slot that synced');
  assert.equal(withHeader.devices.filter((d) => d.name === sealed).length, 1,
    'and left the other name alone');

  // Any device on the sync names any slot, and a typed name is locked.
  const locked = 'zyxwvutsrqponmlkjihgfedcba987654';
  const row = withHeader.devices.find((d) => d.name === roundName);
  const rename = (from, slot, body) =>
    fetch(`${BASE}/api/sync/${id}/device`, {
      method: 'PUT',
      headers: headers(token, {
        'x-sync-device': from,
        'x-sync-slot': slot,
        'content-type': 'text/plain',
      }),
      body,
    });
  assert.equal((await rename(one, row.slot, locked)).status, 204);

  // The device that owns the slot reports its own name on its next round.
  await get(id, token, { 'x-sync-device': three, 'x-sync-name': roundName });
  const afterLock = await list(one);
  assert.equal(afterLock.devices.find((d) => d.slot === row.slot).name, locked,
    'a typed name survives the owner reporting its own name');

  // And it can be renamed again, by anyone on the sync.
  assert.equal((await rename(two, row.slot, sealed)).status, 204);
  const again = await list(one);
  assert.equal(again.devices.find((d) => d.slot === row.slot).name, sealed);

  assert.equal((await rename(newDevice(), row.slot, sealed)).status, 403,
    'a token without a seat on the sync cannot rename a slot');
  assert.equal((await name(one, 'not base64url!')).status, 400);
  assert.equal((await name(one, 'sh455rt')).status, 400, 'too short to be sealed');
});
