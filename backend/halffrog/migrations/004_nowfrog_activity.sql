-- nowfrog (2026-12): additive tables only. Apply with
--   npx wrangler d1 execute halffrog-db --remote --file=migrations/004_nowfrog_activity.sql
-- Safe to run twice (IF NOT EXISTS everywhere).

-- Activity events written by the native client (dossier 9.1): added, started, completed, rated, played...
CREATE TABLE IF NOT EXISTS activity_events (
  id TEXT PRIMARY KEY,
  section TEXT NOT NULL DEFAULT 'games',
  kind TEXT NOT NULL,
  game_id TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '',
  at INTEGER NOT NULL,
  value REAL,
  note TEXT,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_activity_updated ON activity_events(updated_at);
CREATE INDEX IF NOT EXISTS idx_activity_game_at ON activity_events(game_id, at);

CREATE TABLE IF NOT EXISTS deleted_activity (
  id TEXT PRIMARY KEY,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_deleted_activity_updated ON deleted_activity(updated_at);

-- Failed logins, for the login throttle (bug 11). Rows older than a day are pruned by the Worker.
CREATE TABLE IF NOT EXISTS login_failures (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ip TEXT NOT NULL,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_login_failures_at ON login_failures(at);
CREATE INDEX IF NOT EXISTS idx_login_failures_ip_at ON login_failures(ip, at);
