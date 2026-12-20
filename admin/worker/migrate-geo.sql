-- One-time migration for databases created before geography tracking.
-- Applied with: wrangler d1 execute warp-autoreset-admin --remote --file=migrate-geo.sql
-- Run once. Existing rows keep country = '' (legacy / unmapped) until their next ping.

ALTER TABLE installs ADD COLUMN country TEXT NOT NULL DEFAULT '';
ALTER TABLE events ADD COLUMN country TEXT NOT NULL DEFAULT '';

CREATE TABLE IF NOT EXISTS downloads (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  ts      TEXT NOT NULL,
  day     TEXT NOT NULL,
  ver     TEXT NOT NULL DEFAULT '',
  asset   TEXT NOT NULL DEFAULT '',
  country TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_downloads_ts ON downloads(ts);
