-- The D1 schema as the code uses it (bug B11: the old schema.sql had no settings table and rating >= 1).
-- For a fresh database only; the live one gets migrations/0001_created_at.sql.
CREATE TABLE IF NOT EXISTS photos (
  id TEXT PRIMARY KEY,
  filename TEXT NOT NULL,
  hashtags TEXT,
  rating INTEGER CHECK(rating >= 0 AND rating <= 5),
  timestamp INTEGER NOT NULL,
  created_at INTEGER
);
CREATE TABLE IF NOT EXISTS deleted_photos (
  id TEXT PRIMARY KEY,
  timestamp INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  timestamp INTEGER NOT NULL DEFAULT 0
);
