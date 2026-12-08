-- BufferBuddy 2: several channels, safer filler, per-device logins. Additive only: no column or table is dropped,
-- every existing route keeps its shape. Apply with `wrangler d1 migrations apply <db> --remote` AFTER a backup.

-- Channels known to the app, kept forever (a channel removed in Buffer gets missing_since, never deleted).
CREATE TABLE IF NOT EXISTS channels (
  id TEXT PRIMARY KEY,
  service TEXT NOT NULL DEFAULT '',
  name TEXT NOT NULL DEFAULT '',
  display_name TEXT,
  avatar TEXT,
  channel_type TEXT,            -- Buffer Channel.type: profile, page, business, account…
  descriptor TEXT,              -- Buffer Channel.descriptor, e.g. "LinkedIn Profile"
  label TEXT,                   -- the owner's own name for it
  kind TEXT,                    -- 'personal' | 'page' | 'business' | NULL (owner's choice, shown in the app)
  scheduling_type TEXT,         -- 'automatic' | 'notification' | NULL = decided from service and type
  filler_enabled INTEGER NOT NULL DEFAULT 1,
  max_queue INTEGER NOT NULL DEFAULT 10,
  is_queue_paused INTEGER NOT NULL DEFAULT 0,
  is_disconnected INTEGER NOT NULL DEFAULT 0,
  retired_at TEXT,              -- hidden by the owner: no new posts, no filling, history kept
  missing_since TEXT,           -- no longer listed by Buffer
  last_synced_at TEXT,
  last_fill_json TEXT,          -- {"at","filled","failed","queue_size","slots","reason","error"}
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

-- Seed from the cached Buffer list the PWA already loaded.
INSERT OR IGNORE INTO channels (id, service, name, display_name, avatar, is_queue_paused)
SELECT json_extract(value, '$.id'), COALESCE(json_extract(value, '$.service'), ''), COALESCE(json_extract(value, '$.name'), ''),
       json_extract(value, '$.displayName'), json_extract(value, '$.avatar'),
       CASE WHEN json_extract(value, '$.isQueuePaused') THEN 1 ELSE 0 END
FROM json_each((SELECT value FROM config WHERE key = 'cached_channels' AND json_valid(value)))
WHERE json_extract(value, '$.id') IS NOT NULL;

-- Drafts: history that survives a channel's removal, error detail, idempotent creation, atomic claiming.
ALTER TABLE drafts ADD COLUMN channel_name TEXT;
ALTER TABLE drafts ADD COLUMN channel_service TEXT;
ALTER TABLE drafts ADD COLUMN client_id TEXT;
ALTER TABLE drafts ADD COLUMN last_error TEXT;
ALTER TABLE drafts ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;
ALTER TABLE drafts ADD COLUMN updated_at TEXT;
ALTER TABLE drafts ADD COLUMN claimed_at TEXT;
ALTER TABLE drafts ADD COLUMN published_at TEXT;
ALTER TABLE drafts ADD COLUMN buffer_asset_ids TEXT;

UPDATE drafts SET
  channel_name = (SELECT COALESCE(c.display_name, c.name) FROM channels c WHERE c.id = drafts.channel_id),
  channel_service = (SELECT c.service FROM channels c WHERE c.id = drafts.channel_id)
WHERE channel_id IS NOT NULL;

-- B-9: one timestamp format everywhere (same instant, '...:00Z' becomes '...:00.000Z'). Unparsable values are left alone.
UPDATE drafts SET scheduled_at = strftime('%Y-%m-%dT%H:%M:%fZ', scheduled_at)
WHERE scheduled_at IS NOT NULL AND strftime('%Y-%m-%dT%H:%M:%fZ', scheduled_at) IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS drafts_client_id ON drafts(client_id) WHERE client_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS drafts_status ON drafts(status);
CREATE INDEX IF NOT EXISTS drafts_channel ON drafts(channel_id);
CREATE INDEX IF NOT EXISTS drafts_scheduled ON drafts(scheduled_at);

ALTER TABLE activity ADD COLUMN channel_id TEXT;
ALTER TABLE activity ADD COLUMN draft_id INTEGER;

-- Per-device logins (revocable) and login throttling.
CREATE TABLE IF NOT EXISTS devices (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  last_seen_at TEXT,
  revoked_at TEXT
);

CREATE TABLE IF NOT EXISTS login_attempts (
  ip TEXT PRIMARY KEY,
  failures INTEGER NOT NULL DEFAULT 0,
  window_start TEXT NOT NULL
);
