CREATE TABLE IF NOT EXISTS drafts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  text TEXT NOT NULL,
  channel_id TEXT,
  tags TEXT DEFAULT '',
  media TEXT DEFAULT '[]',
  scheduled_at TEXT,
  platform_metadata TEXT DEFAULT '{}',
  created_at TEXT NOT NULL,
  posted_at TEXT,
  buffer_post_id TEXT,
  status TEXT DEFAULT 'pending'
);

CREATE TABLE IF NOT EXISTS config (
  key TEXT PRIMARY KEY,
  value TEXT
);

CREATE TABLE IF NOT EXISTS activity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  action TEXT NOT NULL,
  details TEXT DEFAULT '',
  created_at TEXT NOT NULL
);
