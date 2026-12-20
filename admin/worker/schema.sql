-- warp-autoreset-admin schema (Cloudflare D1 / SQLite)
-- Applied with: wrangler d1 execute warp-autoreset-admin --remote --file=schema.sql
-- Existing databases created before the geo columns: run migrate-geo.sql instead.

CREATE TABLE IF NOT EXISTS installs (
  id          TEXT PRIMARY KEY,
  first_seen  TEXT NOT NULL,
  last_seen   TEXT NOT NULL,
  version     TEXT NOT NULL DEFAULT '',
  os          TEXT NOT NULL DEFAULT '',
  country     TEXT NOT NULL DEFAULT '',
  last_event  TEXT NOT NULL DEFAULT '',
  last_result TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_installs_last_seen ON installs(last_seen);
CREATE INDEX IF NOT EXISTS idx_installs_version ON installs(version);

CREATE TABLE IF NOT EXISTS events (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  install_id TEXT NOT NULL,
  ts         TEXT NOT NULL,
  ver        TEXT NOT NULL DEFAULT '',
  event      TEXT NOT NULL DEFAULT '',
  target     TEXT NOT NULL DEFAULT '',
  result     TEXT NOT NULL DEFAULT '',
  country    TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_events_ts ON events(ts);
CREATE INDEX IF NOT EXISTS idx_events_event ON events(event);
CREATE INDEX IF NOT EXISTS idx_events_install ON events(install_id);

CREATE TABLE IF NOT EXISTS downloads (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  ts      TEXT NOT NULL,
  day     TEXT NOT NULL,
  ver     TEXT NOT NULL DEFAULT '',
  asset   TEXT NOT NULL DEFAULT '',
  country TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_downloads_ts ON downloads(ts);

CREATE TABLE IF NOT EXISTS gh_cache (
  k          TEXT PRIMARY KEY,
  fetched_at TEXT NOT NULL,
  body       TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS snapshots (
  day      TEXT PRIMARY KEY,
  taken_at TEXT NOT NULL,
  data     TEXT NOT NULL
);
