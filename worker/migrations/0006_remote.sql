-- Run once on existing databases (remote code mode relay):
--   npx wrangler d1 execute kokochat --remote --file=./migrations/0006_remote.sql
CREATE TABLE IF NOT EXISTS remote_hosts (
  user_id TEXT NOT NULL,
  host_id TEXT NOT NULL,
  name    TEXT NOT NULL,
  seen    INTEGER NOT NULL,
  PRIMARY KEY (user_id, host_id)
);
CREATE TABLE IF NOT EXISTS remote_cmds (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id TEXT NOT NULL,
  host_id TEXT NOT NULL,
  data    TEXT NOT NULL,
  created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS remote_cmds_host ON remote_cmds (user_id, host_id, id);
CREATE TABLE IF NOT EXISTS remote_state (
  user_id TEXT NOT NULL,
  host_id TEXT NOT NULL,
  key     TEXT NOT NULL,
  rev     INTEGER NOT NULL,
  data    TEXT NOT NULL,
  updated INTEGER NOT NULL,
  PRIMARY KEY (user_id, host_id, key)
);
