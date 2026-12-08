import { nowIso } from './util';

export interface Draft {
  id: number;
  text: string;
  channel_id: string | null;
  tags: string;
  media: string;
  scheduled_at: string | null;
  platform_metadata: string;
  created_at: string;
  posted_at: string | null;
  buffer_post_id: string | null;
  status: string;
  // Added by migration 0001.
  channel_name?: string | null;
  channel_service?: string | null;
  client_id?: string | null;
  last_error?: string | null;
  attempts?: number;
  updated_at?: string | null;
  claimed_at?: string | null;
  published_at?: string | null;
  buffer_asset_ids?: string | null;
}

export interface ActivityEntry {
  id: number;
  action: string;
  details: string;
  created_at: string;
  channel_id?: string | null;
  draft_id?: number | null;
}

/**
 * The three lists (B-2). "Archive" holds only posts Buffer has: published, or queued with a date in the past.
 * "Overdue" holds unsent drafts whose date passed (they used to be shown as "published" and wiped by Clear Archive).
 * Everything else is "upcoming". Each takes one bound parameter: now.
 */
export const ARCHIVE_SQL = `(status = 'published' OR (status = 'queued' AND scheduled_at IS NOT NULL AND scheduled_at <= ?))`;
export const OVERDUE_SQL = `(status IN ('pending','failed') AND scheduled_at IS NOT NULL AND scheduled_at <= ?)`;

// Drafts

export async function addDraft(
  db: D1Database,
  text: string,
  channelId: string | null,
  tags: string,
  media: string = '[]',
  scheduledAt: string | null = null,
  platformMetadata: string = '{}',
  extra: { clientId?: string | null; channelName?: string | null; channelService?: string | null } = {},
): Promise<number> {
  const now = nowIso();
  const result = await db.prepare(
    `INSERT INTO drafts (text, channel_id, tags, media, scheduled_at, platform_metadata, created_at, status,
                         client_id, channel_name, channel_service, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?)`
  ).bind(text, channelId, tags, media, scheduledAt, platformMetadata, now,
    extra.clientId ?? null, extra.channelName ?? null, extra.channelService ?? null, now).run();
  return result.meta.last_row_id;
}

export async function getDrafts(db: D1Database, status: string): Promise<Draft[]> {
  const { results } = await db.prepare(
    'SELECT * FROM drafts WHERE status = ? ORDER BY CASE WHEN scheduled_at IS NULL THEN 1 ELSE 0 END, scheduled_at ASC, created_at ASC, id ASC'
  ).bind(status).all<Draft>();
  return results;
}

export async function countDrafts(db: D1Database, status: string): Promise<number> {
  const row = await db.prepare('SELECT COUNT(*) AS n FROM drafts WHERE status = ?').bind(status).first<{ n: number }>();
  return row?.n ?? 0;
}

export async function getAllDrafts(db: D1Database): Promise<Draft[]> {
  const { results } = await db.prepare('SELECT * FROM drafts ORDER BY created_at DESC, id DESC').all<Draft>();
  return results;
}

export interface PaginatedResult {
  drafts: Draft[];
  total: number;
  page: number;
  limit: number;
  totalPages: number;
}

export interface DraftQuery {
  page: number;
  limit: number;
  sort: string;
  /** upcoming | archive | overdue | pending (upcoming + overdue: the legacy "upcoming") | anything else = all */
  filter: string;
  channelId?: string | null;
  status?: string | null;
}

/** Paginated list. Every value is a bound parameter (B-1); ORDER BY always ends with id so pages never repeat (B-28). */
export async function getDraftsPaginated(db: D1Database, query: DraftQuery): Promise<PaginatedResult> {
  const now = nowIso();
  const conditions: string[] = [];
  const args: unknown[] = [];
  if (query.filter === 'archive') {
    conditions.push(ARCHIVE_SQL);
    args.push(now);
  } else if (query.filter === 'overdue') {
    conditions.push(OVERDUE_SQL);
    args.push(now);
  } else if (query.filter === 'upcoming') {
    conditions.push(`NOT ${ARCHIVE_SQL}`, `NOT ${OVERDUE_SQL}`);
    args.push(now, now);
  } else if (query.filter === 'pending') {
    conditions.push(`NOT ${ARCHIVE_SQL}`);
    args.push(now);
  }
  if (query.channelId) {
    conditions.push('channel_id = ?');
    args.push(query.channelId);
  }
  if (query.status) {
    conditions.push('status = ?');
    args.push(query.status);
  }
  const whereClause = conditions.length > 0 ? `WHERE ${conditions.join(' AND ')}` : '';

  const countRow = await db.prepare(`SELECT COUNT(*) as cnt FROM drafts ${whereClause}`).bind(...args).first<{ cnt: number }>();
  const total = countRow?.cnt ?? 0;

  let orderBy = 'created_at DESC, id DESC';
  if (query.sort === 'schedule-asc') {
    orderBy = 'CASE WHEN scheduled_at IS NULL THEN 1 ELSE 0 END, scheduled_at ASC, created_at ASC, id ASC';
  } else if (query.sort === 'schedule-desc') {
    orderBy = 'CASE WHEN scheduled_at IS NULL THEN 1 ELSE 0 END, scheduled_at DESC, created_at DESC, id DESC';
  } else if (query.sort === 'oldest') {
    orderBy = 'created_at ASC, id ASC';
  }

  const offset = (query.page - 1) * query.limit;
  const { results } = await db.prepare(
    `SELECT * FROM drafts ${whereClause} ORDER BY ${orderBy} LIMIT ? OFFSET ?`
  ).bind(...args, query.limit, offset).all<Draft>();

  return { drafts: results, total, page: query.page, limit: query.limit, totalPages: Math.max(1, Math.ceil(total / query.limit)) };
}

export async function getRecentMedia(db: D1Database, channelId: string | null, count: number): Promise<Draft[]> {
  if (channelId) {
    const { results } = await db.prepare(
      "SELECT media FROM drafts WHERE media != '[]' AND media IS NOT NULL AND channel_id = ? ORDER BY created_at DESC, id DESC LIMIT ?"
    ).bind(channelId, count).all<Draft>();
    return results;
  }
  const { results } = await db.prepare(
    "SELECT media FROM drafts WHERE media != '[]' AND media IS NOT NULL ORDER BY created_at DESC, id DESC LIMIT ?"
  ).bind(count).all<Draft>();
  return results;
}

export async function getDraft(db: D1Database, id: number): Promise<Draft | null> {
  return await db.prepare('SELECT * FROM drafts WHERE id = ?').bind(id).first<Draft>();
}

export async function getDraftByClientId(db: D1Database, clientId: string): Promise<Draft | null> {
  return await db.prepare('SELECT * FROM drafts WHERE client_id = ?').bind(clientId).first<Draft>();
}

export async function updateDraft(
  db: D1Database,
  id: number,
  text: string,
  tags: string,
  media: string = '[]',
  scheduledAt: string | null = null,
  platformMetadata: string = '{}',
  channelId: string | null = null
): Promise<void> {
  await db.prepare(
    `UPDATE drafts SET text = ?, tags = ?, media = ?, scheduled_at = ?, platform_metadata = ?, channel_id = ?,
            buffer_asset_ids = NULL, updated_at = ?
     WHERE id = ?`
  ).bind(text, tags, media, scheduledAt, platformMetadata, channelId, nowIso(), id).run();
}

/** Status change. `buffer_post_id` is kept unless a new one is given (B-27: the last id stays for audit). */
export async function updateDraftStatus(
  db: D1Database,
  id: number,
  status: string,
  bufferPostId: string | null = null,
  lastError: string | null = null,
): Promise<void> {
  const now = nowIso();
  if (status === 'queued') {
    await db.prepare(
      `UPDATE drafts SET status = 'queued', buffer_post_id = ?, posted_at = ?, last_error = NULL, claimed_at = NULL, updated_at = ?
       WHERE id = ?`
    ).bind(bufferPostId, now, now, id).run();
  } else if (status === 'failed') {
    await db.prepare(
      `UPDATE drafts SET status = 'failed', last_error = ?, attempts = COALESCE(attempts, 0) + 1, claimed_at = NULL, updated_at = ?
       WHERE id = ?`
    ).bind(lastError, now, id).run();
  } else {
    await db.prepare(
      `UPDATE drafts SET status = ?, posted_at = NULL, claimed_at = NULL, updated_at = ? WHERE id = ?`
    ).bind(status, now, id).run();
  }
}

export async function deleteDraft(db: D1Database, id: number): Promise<boolean> {
  const r = await db.prepare('DELETE FROM drafts WHERE id = ?').bind(id).run();
  return (r.meta.changes ?? 0) > 0;
}

// Config

export async function getConfig(db: D1Database, key: string, defaultValue: string | null = null): Promise<string | null> {
  const row = await db.prepare('SELECT value FROM config WHERE key = ?').bind(key).first<{ value: string }>();
  return row?.value ?? defaultValue;
}

export async function setConfig(db: D1Database, key: string, value: string): Promise<void> {
  await db.prepare(
    'INSERT INTO config (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value'
  ).bind(key, value).run();
}

export async function deleteConfig(db: D1Database, key: string): Promise<void> {
  await db.prepare('DELETE FROM config WHERE key = ?').bind(key).run();
}

export async function getAllConfig(db: D1Database): Promise<Record<string, string>> {
  const { results } = await db.prepare('SELECT key, value FROM config').all<{ key: string; value: string }>();
  const config: Record<string, string> = {};
  for (const row of results) config[row.key] = row.value;
  return config;
}

// Activity

export async function logActivity(
  db: D1Database,
  action: string,
  details: string = '',
  refs: { channelId?: string | null; draftId?: number | null } = {},
): Promise<void> {
  await db.batch([
    db.prepare('INSERT INTO activity (action, details, created_at, channel_id, draft_id) VALUES (?, ?, ?, ?, ?)')
      .bind(action, details, nowIso(), refs.channelId ?? null, refs.draftId ?? null),
    // Keep the newest 500 rows (was 200: three channels share the log now).
    db.prepare('DELETE FROM activity WHERE id NOT IN (SELECT id FROM activity ORDER BY id DESC LIMIT 500)'),
  ]);
}

export async function getActivityLog(
  db: D1Database,
  limit: number = 50,
  opts: { channelId?: string | null; afterId?: number | null } = {},
): Promise<ActivityEntry[]> {
  const conditions: string[] = [];
  const args: unknown[] = [];
  if (opts.channelId) {
    conditions.push('channel_id = ?');
    args.push(opts.channelId);
  }
  if (opts.afterId) {
    conditions.push('id > ?');
    args.push(opts.afterId);
  }
  const where = conditions.length ? `WHERE ${conditions.join(' AND ')}` : '';
  const { results } = await db.prepare(`SELECT * FROM activity ${where} ORDER BY id DESC LIMIT ?`).bind(...args, limit).all<ActivityEntry>();
  return results;
}
