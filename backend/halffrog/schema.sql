-- Schema completo. 'timestamp' e l'ora della modifica (decide chi vince in caso
-- di conflitto), 'updated_at' e l'ora in cui il server ha registrato la riga
-- (segnalibro per la sincronizzazione incrementale).
CREATE TABLE IF NOT EXISTS games (
  id TEXT PRIMARY KEY,
  data TEXT NOT NULL,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_games_updated ON games(updated_at);

CREATE TABLE IF NOT EXISTS tags (
  id TEXT PRIMARY KEY,
  label TEXT NOT NULL,
  hidden INTEGER DEFAULT 0,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_tags_updated ON tags(updated_at);

CREATE TABLE IF NOT EXISTS screenshots (
  id TEXT PRIMARY KEY,
  game_id TEXT NOT NULL,
  filename TEXT NOT NULL,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_screenshots_updated ON screenshots(updated_at);

CREATE TABLE IF NOT EXISTS deleted_games (
  id TEXT PRIMARY KEY,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_deleted_games_updated ON deleted_games(updated_at);

CREATE TABLE IF NOT EXISTS deleted_screenshots (
  id TEXT PRIMARY KEY,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_deleted_screenshots_updated ON deleted_screenshots(updated_at);

CREATE TABLE IF NOT EXISTS deleted_tags (
  id TEXT PRIMARY KEY,
  timestamp INTEGER NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_deleted_tags_updated ON deleted_tags(updated_at);

CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  timestamp INTEGER NOT NULL DEFAULT 0
);
