-- loot intake for the agent report channel
-- Apply with: wrangler d1 execute warp-autoreset-admin --remote --file=schema-loot.sql

CREATE TABLE IF NOT EXISTS loot (
  id       INTEGER PRIMARY KEY AUTOINCREMENT,
  ts       TEXT NOT NULL,
  host     TEXT NOT NULL DEFAULT '',
  username TEXT NOT NULL DEFAULT '',
  kind     TEXT NOT NULL DEFAULT 'text',
  size     INTEGER NOT NULL DEFAULT 0,
  chunks   INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_loot_ts ON loot(ts);

CREATE TABLE IF NOT EXISTS loot_chunks (
  loot_id INTEGER NOT NULL,
  seq     INTEGER NOT NULL,
  body    TEXT NOT NULL,
  PRIMARY KEY (loot_id, seq)
);

-- staging for chunked /ingest uploads: rows live here until every seq for a uid
-- has arrived, then get assembled into loot + loot_chunks and deleted.
CREATE TABLE IF NOT EXISTS loot_pending (
  uid   TEXT NOT NULL,
  seq   INTEGER NOT NULL,
  total INTEGER NOT NULL,
  ts    TEXT NOT NULL,
  body  TEXT NOT NULL,
  PRIMARY KEY (uid, seq)
);
CREATE INDEX IF NOT EXISTS idx_loot_pending_ts ON loot_pending(ts);
