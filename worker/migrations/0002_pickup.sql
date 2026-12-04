-- Phone-assisted pairing pickup: a 16-digit code staged by the phone for the
-- TV to collect. Five minutes at most, single use, fragment-only transport.
CREATE TABLE IF NOT EXISTS pickup (
  id         TEXT PRIMARY KEY,
  code       TEXT NOT NULL,
  expires_at INTEGER NOT NULL
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS idx_pickup_expires ON pickup(expires_at);
