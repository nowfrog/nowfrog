// The channels table (migration 0001): one row per Buffer channel ever seen, never deleted.

import { BufferChannel, BufferClient } from './buffer-api';
import { getConfig, logActivity, setConfig, ARCHIVE_SQL, OVERDUE_SQL } from './db';
import { HttpError, nowIso, parseJson } from './util';

export interface ChannelRow {
  id: string;
  service: string;
  name: string;
  display_name: string | null;
  avatar: string | null;
  channel_type: string | null;
  descriptor: string | null;
  label: string | null;
  kind: string | null;
  scheduling_type: string | null;
  filler_enabled: number;
  max_queue: number;
  is_queue_paused: number;
  is_disconnected: number;
  /** Buffer locked the channel (more channels than the plan allows): it can't be posted to. Migration 0002. */
  is_locked?: number | null;
  retired_at: string | null;
  missing_since: string | null;
  last_synced_at: string | null;
  last_fill_json: string | null;
  created_at: string;
}

export interface FillSnapshot {
  at: string;
  filled: number;
  failed: number;
  queue_size: number | null;
  slots: number | null;
  reason?: string;
  error?: string;
}

/** Buffer's free plan (owner's plan): 3 channels, 10 scheduled posts per channel. */
export const PLANS: Record<string, { max_channels: number | null; max_queue_per_channel: number }> = {
  free: { max_channels: 3, max_queue_per_channel: 10 },
  paid: { max_channels: null, max_queue_per_channel: 2000 },
};

export async function currentPlan(db: D1Database): Promise<{ name: string; max_channels: number | null; max_queue_per_channel: number }> {
  const name = (await getConfig(db, 'buffer_plan', 'free')) === 'paid' ? 'paid' : 'free';
  return { name, ...PLANS[name] };
}

/**
 * How Buffer should publish to this channel. Instagram accounts that are not professional accounts linked to a
 * Facebook Page cannot be published automatically: Buffer sends a reminder to its mobile app instead.
 */
export function schedulingTypeFor(ch: Pick<ChannelRow, 'service' | 'channel_type' | 'scheduling_type'>): 'automatic' | 'notification' {
  if (ch.scheduling_type === 'automatic' || ch.scheduling_type === 'notification') return ch.scheduling_type;
  if (ch.service === 'instagram' && ch.channel_type !== 'business') return 'notification';
  return 'automatic';
}

export function channelName(ch: Pick<ChannelRow, 'label' | 'display_name' | 'name' | 'service'> | null, fallbackId?: string | null): string {
  if (!ch) return fallbackId ? fallbackId.slice(0, 8) + '...' : 'default channel';
  return `${ch.label || ch.display_name || ch.name} (${ch.service})`;
}

export async function getChannel(db: D1Database, id: string): Promise<ChannelRow | null> {
  return await db.prepare('SELECT * FROM channels WHERE id = ?').bind(id).first<ChannelRow>();
}

export async function listChannels(db: D1Database): Promise<ChannelRow[]> {
  const { results } = await db.prepare(
    'SELECT * FROM channels ORDER BY CASE WHEN retired_at IS NULL THEN 0 ELSE 1 END, created_at ASC, id ASC'
  ).all<ChannelRow>();
  return results;
}

/** A channel that may receive new posts: known, not retired, not gone from Buffer. */
export async function requireActiveChannel(db: D1Database, id: string): Promise<ChannelRow> {
  const ch = await getChannel(db, id);
  if (!ch) {
    // Before the first refresh the table may be empty: accept ids the PWA's cached list knows.
    const cached = parseJson<BufferChannel[]>(await getConfig(db, 'cached_channels'), []);
    const hit = cached.find(c => c.id === id);
    if (!hit) throw new HttpError(400, 'Unknown channel. Refresh the channel list first.', 'unknown_channel');
    await upsertChannels(db, [hit], false);
    return (await getChannel(db, id))!;
  }
  if (ch.retired_at) throw new HttpError(409, 'This channel is retired: its posts are read-only.', 'channel_retired');
  return ch;
}

/** Writes Buffer's list into the table. With `complete`, channels Buffer no longer lists get `missing_since`. */
export async function upsertChannels(db: D1Database, channels: BufferChannel[], complete: boolean): Promise<void> {
  const now = nowIso();
  const stmts = channels.map(c =>
    db.prepare(
      `INSERT INTO channels (id, service, name, display_name, avatar, channel_type, descriptor, is_queue_paused, is_disconnected,
                             is_locked, last_synced_at, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET service = excluded.service, name = excluded.name, display_name = excluded.display_name,
         avatar = excluded.avatar, channel_type = COALESCE(excluded.channel_type, channels.channel_type),
         descriptor = COALESCE(excluded.descriptor, channels.descriptor), is_queue_paused = excluded.is_queue_paused,
         is_disconnected = excluded.is_disconnected, is_locked = excluded.is_locked, last_synced_at = excluded.last_synced_at,
         missing_since = NULL`
    ).bind(c.id, c.service ?? '', c.name ?? '', c.displayName ?? null, c.avatar ?? null, c.type ?? null, c.descriptor ?? null,
      c.isQueuePaused ? 1 : 0, c.isDisconnected ? 1 : 0, c.isLocked ? 1 : 0, now, now),
  );
  if (complete) {
    const ids = channels.map(c => c.id);
    const placeholders = ids.map(() => '?').join(',');
    stmts.push(
      db.prepare(`UPDATE channels SET missing_since = COALESCE(missing_since, ?) WHERE ${ids.length ? `id NOT IN (${placeholders})` : '1 = 1'}`)
        .bind(now, ...ids),
    );
  }
  // History keeps the channel's name even after it disappears from Buffer.
  stmts.push(db.prepare(
    `UPDATE drafts SET channel_name = (SELECT COALESCE(c.label, c.display_name, c.name) FROM channels c WHERE c.id = drafts.channel_id),
                       channel_service = (SELECT c.service FROM channels c WHERE c.id = drafts.channel_id)
     WHERE channel_id IS NOT NULL AND channel_name IS NULL AND channel_id IN (SELECT id FROM channels)`
  ));
  if (stmts.length) await db.batch(stmts);
}

/**
 * Asks Buffer for the organisation's channels and stores them: channels Buffer no longer lists get `missing_since`,
 * locked and disconnected flags are updated. Throws Buffer's errors; an empty answer never marks every channel missing.
 */
export async function refreshFromBuffer(db: D1Database, client: BufferClient, orgId: string): Promise<BufferChannel[]> {
  const list = await client.getChannels(orgId);
  await upsertChannels(db, list, list.length > 0);
  await setConfig(db, 'cached_channels', JSON.stringify(list.map(ch => ({
    id: ch.id, name: ch.name, displayName: ch.displayName, service: ch.service, avatar: ch.avatar, isQueuePaused: ch.isQueuePaused,
  }))));
  return list;
}

export interface ChannelCounts {
  pending: number;
  failed: number;
  queued: number;
  sending: number;
  published: number;
  overdue: number;
  archive: number;
  total: number;
}

/** Per-channel counts in one query; drafts without a channel count for the default (active) channel. */
export async function channelCounts(db: D1Database): Promise<Map<string, ChannelCounts>> {
  const now = nowIso();
  const active = await getConfig(db, 'active_channel_id');
  const { results } = await db.prepare(
    `SELECT COALESCE(channel_id, ?) AS ch,
            SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END) AS pending,
            SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END) AS failed,
            SUM(CASE WHEN status = 'queued' THEN 1 ELSE 0 END) AS queued,
            SUM(CASE WHEN status = 'sending' THEN 1 ELSE 0 END) AS sending,
            SUM(CASE WHEN status = 'published' THEN 1 ELSE 0 END) AS published,
            SUM(CASE WHEN ${OVERDUE_SQL} THEN 1 ELSE 0 END) AS overdue,
            SUM(CASE WHEN ${ARCHIVE_SQL} THEN 1 ELSE 0 END) AS archive,
            COUNT(*) AS total
     FROM drafts GROUP BY COALESCE(channel_id, ?)`
  ).bind(active ?? '', now, now, active ?? '').all<any>();
  const map = new Map<string, ChannelCounts>();
  for (const r of results) {
    map.set(r.ch, {
      pending: r.pending ?? 0, failed: r.failed ?? 0, queued: r.queued ?? 0, sending: r.sending ?? 0,
      published: r.published ?? 0, overdue: r.overdue ?? 0, archive: r.archive ?? 0, total: r.total ?? 0,
    });
  }
  return map;
}

const EMPTY_COUNTS: ChannelCounts = { pending: 0, failed: 0, queued: 0, sending: 0, published: 0, overdue: 0, archive: 0, total: 0 };

export function serializeChannel(ch: ChannelRow, counts?: ChannelCounts, planMax?: number) {
  const lastFill = parseJson<FillSnapshot | null>(ch.last_fill_json, null);
  return {
    id: ch.id,
    service: ch.service,
    name: ch.name,
    display_name: ch.display_name,
    avatar: ch.avatar,
    channel_type: ch.channel_type,
    descriptor: ch.descriptor,
    label: ch.label,
    kind: ch.kind,
    scheduling_type: schedulingTypeFor(ch),
    scheduling_type_override: ch.scheduling_type,
    filler_enabled: ch.filler_enabled === 1,
    max_queue: planMax !== undefined ? Math.min(ch.max_queue, planMax) : ch.max_queue,
    is_queue_paused: ch.is_queue_paused === 1,
    is_disconnected: ch.is_disconnected === 1,
    is_locked: ch.is_locked === 1,
    retired_at: ch.retired_at,
    missing_since: ch.missing_since,
    last_synced_at: ch.last_synced_at,
    last_fill: lastFill,
    counts: counts ?? EMPTY_COUNTS,
  };
}

export type SerializedChannel = ReturnType<typeof serializeChannel>;

export async function serializedChannels(db: D1Database): Promise<SerializedChannel[]> {
  const [rows, counts, plan] = await Promise.all([listChannels(db), channelCounts(db), currentPlan(db)]);
  return rows.map(r => serializeChannel(r, counts.get(r.id), plan.max_queue_per_channel));
}

const KINDS = new Set(['personal', 'page', 'business', 'creator']);

/** PATCH /api/v2/channels/:id — the owner's settings for one channel. */
export async function patchChannel(db: D1Database, id: string, body: Record<string, unknown>): Promise<ChannelRow> {
  const ch = await getChannel(db, id);
  if (!ch) throw new HttpError(404, 'Channel not found');
  const sets: string[] = [];
  const args: unknown[] = [];
  if ('label' in body) {
    if (body.label !== null && typeof body.label !== 'string') throw new HttpError(400, 'label must be a string');
    sets.push('label = ?');
    args.push(body.label ? String(body.label).trim().slice(0, 80) || null : null);
  }
  if ('kind' in body) {
    if (body.kind !== null && !KINDS.has(String(body.kind))) throw new HttpError(400, 'kind must be personal, page, business or creator');
    sets.push('kind = ?');
    args.push(body.kind ?? null);
  }
  if ('scheduling_type' in body) {
    const v = body.scheduling_type;
    if (v !== null && v !== 'automatic' && v !== 'notification') throw new HttpError(400, 'scheduling_type must be automatic or notification');
    sets.push('scheduling_type = ?');
    args.push(v ?? null);
  }
  if ('filler_enabled' in body) {
    if (typeof body.filler_enabled !== 'boolean') throw new HttpError(400, 'filler_enabled must be true or false');
    sets.push('filler_enabled = ?');
    args.push(body.filler_enabled ? 1 : 0);
  }
  if ('max_queue' in body) {
    const plan = await currentPlan(db);
    const n = Number(body.max_queue);
    if (!Number.isInteger(n) || n < 1) throw new HttpError(400, 'max_queue must be a whole number from 1');
    if (n > plan.max_queue_per_channel) {
      throw new HttpError(400, `Buffer's ${plan.name} plan allows at most ${plan.max_queue_per_channel} scheduled posts per channel`);
    }
    sets.push('max_queue = ?');
    args.push(n);
  }
  if (sets.length === 0) return ch;
  await db.prepare(`UPDATE channels SET ${sets.join(', ')} WHERE id = ?`).bind(...args, id).run();
  if ('label' in body) {
    await db.prepare('UPDATE drafts SET channel_name = ? WHERE channel_id = ?')
      .bind((body.label as string | null) || ch.display_name || ch.name, id).run();
  }
  return (await getChannel(db, id))!;
}

export interface RetireResult {
  channel: ChannelRow;
  kept: number;
  moved: number;
  deleted: number;
  mediaKeys: string[];
}

/**
 * Retires a channel without losing history: it stops receiving posts and fills, its sent posts stay, read-only.
 * Unsent drafts (pending/failed) are kept, moved to another channel, or deleted (their media keys are returned so
 * the caller deletes R2 objects only after the database commit).
 */
export async function retireChannel(
  db: D1Database,
  id: string,
  mode: string,
  to: string | null,
  mediaKeysOf: (mediaJson: string) => string[],
): Promise<RetireResult> {
  const ch = await getChannel(db, id);
  if (!ch) throw new HttpError(404, 'Channel not found');
  if (!['keep', 'move', 'delete'].includes(mode)) throw new HttpError(400, 'unsent must be keep, move or delete');
  const now = nowIso();
  const active = await getConfig(db, 'active_channel_id');
  // Drafts without a channel belong to the default channel: they move with it.
  const owned = `(channel_id = ? OR (channel_id IS NULL AND ? = ?))`;
  const ownedArgs = [id, active ?? '', id];

  let target: ChannelRow | null = null;
  if (mode === 'move') {
    if (!to || to === id) throw new HttpError(400, 'Choose the channel that receives the unsent posts');
    target = await requireActiveChannel(db, to);
  }
  const { results: unsent } = await db.prepare(
    `SELECT id, media FROM drafts WHERE ${owned} AND status IN ('pending','failed')`
  ).bind(...ownedArgs).all<{ id: number; media: string }>();

  const stmts: D1PreparedStatement[] = [
    db.prepare('UPDATE channels SET retired_at = ?, filler_enabled = 0 WHERE id = ?').bind(now, id),
    // Freeze the name on every row so history renders without the channel list.
    db.prepare(`UPDATE drafts SET channel_id = COALESCE(channel_id, ?), channel_name = COALESCE(channel_name, ?),
                                  channel_service = COALESCE(channel_service, ?) WHERE ${owned}`)
      .bind(id, ch.label || ch.display_name || ch.name, ch.service, ...ownedArgs),
  ];
  let mediaKeys: string[] = [];
  if (mode === 'move' && target) {
    stmts.push(db.prepare(
      `UPDATE drafts SET channel_id = ?, channel_name = ?, channel_service = ?, status = 'pending', last_error = NULL,
                         buffer_asset_ids = NULL, updated_at = ?
       WHERE channel_id = ? AND status IN ('pending','failed')`
    ).bind(target.id, target.label || target.display_name || target.name, target.service, now, id));
  } else if (mode === 'delete') {
    stmts.push(db.prepare(`DELETE FROM drafts WHERE channel_id = ? AND status IN ('pending','failed')`).bind(id));
    mediaKeys = unsent.flatMap(d => mediaKeysOf(d.media));
  }
  if (active === id) {
    const next = target?.id ?? (await db.prepare(
      'SELECT id FROM channels WHERE id != ? AND retired_at IS NULL AND missing_since IS NULL ORDER BY created_at ASC LIMIT 1'
    ).bind(id).first<{ id: string }>())?.id;
    if (next) stmts.push(db.prepare(
      'INSERT INTO config (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value'
    ).bind('active_channel_id', next));
  }
  await db.batch(stmts);
  const verb = mode === 'move' ? `${unsent.length} unsent post(s) moved to ${channelName(target)}`
    : mode === 'delete' ? `${unsent.length} unsent post(s) deleted` : `${unsent.length} unsent post(s) kept`;
  await logActivity(db, 'Channel retired', `${channelName(ch)} retired; history kept; ${verb}`, { channelId: id });
  return {
    channel: (await getChannel(db, id))!,
    kept: mode === 'keep' ? unsent.length : 0,
    moved: mode === 'move' ? unsent.length : 0,
    deleted: mode === 'delete' ? unsent.length : 0,
    mediaKeys,
  };
}

export async function restoreChannel(db: D1Database, id: string): Promise<ChannelRow> {
  const ch = await getChannel(db, id);
  if (!ch) throw new HttpError(404, 'Channel not found');
  await db.prepare('UPDATE channels SET retired_at = NULL WHERE id = ?').bind(id).run();
  await logActivity(db, 'Channel restored', `${channelName(ch)} is active again (auto-fill stays off until you turn it on)`, { channelId: id });
  return (await getChannel(db, id))!;
}

export async function saveFillSnapshot(db: D1Database, id: string, snap: FillSnapshot): Promise<void> {
  await db.prepare('UPDATE channels SET last_fill_json = ? WHERE id = ?').bind(JSON.stringify(snap), id).run();
  await setConfig(db, 'last_fill_at', snap.at);
}
