-- Cloud sync store. One row per sync (household); the ciphertext is chunked so a
-- 4 MB snapshot fits under D1's 2 MB per-row limit.
CREATE TABLE IF NOT EXISTS sync (
  id          TEXT PRIMARY KEY,
  token_hash  TEXT NOT NULL,
  version     INTEGER NOT NULL,
  size        INTEGER NOT NULL DEFAULT 0,
  devices     TEXT NOT NULL DEFAULT '[]',
  expires_at  INTEGER NOT NULL,
  touched_at  INTEGER NOT NULL DEFAULT 0,
  revoked     INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS chunk (
  id      TEXT NOT NULL,
  version INTEGER NOT NULL,
  idx     INTEGER NOT NULL,
  data    BLOB NOT NULL,
  PRIMARY KEY (id, version, idx)
) WITHOUT ROWID;

-- Link codes: a 16-digit code's envelope, uploaded by a linked device and
-- downloaded exactly once by the device being added. Ten minutes at most.
CREATE TABLE IF NOT EXISTS link (
  id         TEXT PRIMARY KEY,
  blob       BLOB NOT NULL,
  expires_at INTEGER NOT NULL
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS idx_sync_expires ON sync(expires_at);
CREATE INDEX IF NOT EXISTS idx_link_expires ON link(expires_at);
