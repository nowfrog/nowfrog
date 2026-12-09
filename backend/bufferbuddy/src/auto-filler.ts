// The auto-filler, per channel (B-13). Each channel's Buffer queue is counted on its own and filled only with that
// channel's drafts. Drafts are claimed atomically before Buffer is called (B-5); a rate limit, an outage or a full
// queue leaves drafts pending instead of failing them (B-4); paused, disconnected and retired channels are skipped (B-26).

import {
  BufferClient, BufferLimitReached, BufferNoAccess, BufferRateLimited, BufferRejected, BufferUnavailable,
} from './buffer-api';
import {
  ChannelRow, channelName, getChannel, listChannels, refreshFromBuffer, saveFillSnapshot, schedulingTypeFor, FillSnapshot,
} from './channels';
import { Draft, getConfig, logActivity, updateDraftStatus } from './db';
import { nowIso, parseJson, truncate } from './util';

export interface FillResult {
  filled: number;
  reason?: string;
  queueSize?: number;
  slotsAvailable?: number;
  error?: string;
}

export interface ChannelFill {
  channel_id: string;
  channel_name: string;
  filled: number;
  failed: number;
  queue_size: number | null;
  slots: number | null;
  reason?: 'queue_full' | 'no_drafts' | 'paused' | 'disconnected' | 'locked' | 'no_access' | 'filler_off' | 'error' | 'rate_limited'
    | 'limit_reached' | 'unavailable';
  error?: string;
}

export interface FillRun {
  channels: ChannelFill[];
  stopped?: 'rate_limited' | 'unavailable';
  locked?: boolean;
  not_configured?: boolean;
}

export interface FillOptions {
  /** Only this channel (manual "Fill now" on one channel). */
  channelId?: string | null;
  /** Fill even when the channel's auto-fill is off (a manual tap on that channel). */
  includeDisabled?: boolean;
  maxQueueFallback: number;
  wait?: (ms: number) => Promise<void>;
}

const LOCK_KEY = 'fill_lock';
const LOCK_STALE_MS = 5 * 60_000;
const CLAIM_STALE_MS = 10 * 60_000;

/** One fill at a time across isolates, cron and devices (B-5). A lock older than 5 minutes is taken over. */
export async function acquireFillLock(db: D1Database): Promise<boolean> {
  const now = nowIso();
  const stale = new Date(Date.now() - LOCK_STALE_MS).toISOString();
  const r = await db.prepare(
    `INSERT INTO config (key, value) VALUES (?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value WHERE config.value < ?`
  ).bind(LOCK_KEY, now, stale).run();
  return (r.meta.changes ?? 0) > 0;
}

export async function releaseFillLock(db: D1Database): Promise<void> {
  await db.prepare('DELETE FROM config WHERE key = ?').bind(LOCK_KEY).run();
}

/** Drafts left "sending" by a run that died are given back (B-5). */
export async function recoverStaleClaims(db: D1Database): Promise<void> {
  const stale = new Date(Date.now() - CLAIM_STALE_MS).toISOString();
  await db.prepare(
    `UPDATE drafts SET status = 'pending', claimed_at = NULL WHERE status = 'sending' AND (claimed_at IS NULL OR claimed_at < ?)`
  ).bind(stale).run();
}

async function claim(db: D1Database, id: number): Promise<boolean> {
  const r = await db.prepare(
    `UPDATE drafts SET status = 'sending', claimed_at = ? WHERE id = ? AND status = 'pending'`
  ).bind(nowIso(), id).run();
  return (r.meta.changes ?? 0) === 1;
}

async function release(db: D1Database, id: number): Promise<void> {
  await db.prepare(`UPDATE drafts SET status = 'pending', claimed_at = NULL WHERE id = ? AND status = 'sending'`).bind(id).run();
}

/** Instagram needs a post type; a draft written before the native app (or by the PWA without one) gets a sensible one. */
export function metadataFor(ch: ChannelRow | null, draft: Draft, media: { type: string }[]): Record<string, unknown> | undefined {
  let meta = parseJson<unknown>(draft.platform_metadata, {});
  if (typeof meta === 'string') meta = parseJson<unknown>(meta, {});
  const out: Record<string, any> = meta && typeof meta === 'object' && !Array.isArray(meta) ? { ...(meta as object) } : {};
  const service = ch?.service ?? draft.channel_service ?? '';
  // Only the selected network's settings travel: a draft moved from LinkedIn to TikTok must not carry LinkedIn fields.
  for (const key of Object.keys(out)) {
    if (service && key !== service) delete out[key];
  }
  if (service === 'instagram') {
    const ig = { ...(out.instagram ?? {}) };
    if (!ig.type) ig.type = media.some(m => m.type === 'video') ? 'reel' : 'post';
    if (ig.shouldShareToFeed === undefined) ig.shouldShareToFeed = true;
    out.instagram = ig;
  }
  return Object.keys(out).length ? out : undefined;
}

/** Turns stored media into Buffer assets: uploaded to Buffer by URL (current API), or plain URLs (older API). */
async function assetsFor(
  db: D1Database, client: BufferClient, orgId: string, draft: Draft, media: { url: string; type: string; altText?: string }[],
  wait: (ms: number) => Promise<void>,
): Promise<{ assets?: any[]; media?: any[] }> {
  if (media.length === 0) return {};
  const cached = parseJson<Record<string, string>>(draft.buffer_asset_ids ?? null, {});
  const assets: any[] = [];
  for (const m of media) {
    let id: string | null | undefined = cached[m.url];
    if (!id) {
      const name = m.url.split('/').pop() || 'media';
      id = await client.uploadFromUrl(orgId, m.url, name, wait);
      if (id === null) return { media }; // uploads not available to this key: the older URL form
      cached[m.url] = id;
      await db.prepare('UPDATE drafts SET buffer_asset_ids = ? WHERE id = ?').bind(JSON.stringify(cached), draft.id).run();
    }
    assets.push(m.type === 'video' ? { video: { id } } : { image: { id } });
  }
  return { assets };
}

/** Sends one draft to Buffer. Throws the classified Buffer errors; marks the draft queued on success. */
export async function sendDraft(
  db: D1Database, client: BufferClient, orgId: string, ch: ChannelRow | null, channelId: string, draft: Draft,
  mode: 'auto' | 'shareNow', wait: (ms: number) => Promise<void>,
): Promise<string> {
  let media = parseJson<unknown>(draft.media, []);
  if (typeof media === 'string') media = parseJson<unknown>(media, []);
  const list = Array.isArray(media) ? (media as any[]).filter(m => m && typeof m.url === 'string') : [];
  const { assets, media: urlMedia } = await assetsFor(db, client, orgId, draft, list, wait);
  // A date that has passed would be refused ("Scheduled time must be in the future"): the post takes the queue's next slot.
  const future = !!draft.scheduled_at && draft.scheduled_at > nowIso();
  const post = await client.createPost(channelId, draft.text, {
    assets,
    media: urlMedia,
    scheduledAt: mode === 'auto' && future ? draft.scheduled_at! : undefined,
    mode: mode === 'shareNow' ? 'shareNow' : undefined,
    schedulingType: ch ? schedulingTypeFor(ch) : 'automatic',
    metadata: metadataFor(ch, draft, list),
  });
  await updateDraftStatus(db, draft.id, 'queued', post.id);
  return post.id;
}

/** Marks queued drafts published or failed from what Buffer reports (B-27). Best effort: errors are swallowed. */
export async function syncOutcomes(db: D1Database, client: BufferClient, orgId: string, channelId: string): Promise<number> {
  let changed = 0;
  try {
    const outcomes = await client.getOutcomes(orgId, channelId);
    for (const o of outcomes) {
      if (o.status === 'sent') {
        const r = await db.prepare(
          `UPDATE drafts SET status = 'published', published_at = ?, updated_at = ? WHERE buffer_post_id = ? AND status = 'queued'`
        ).bind(o.sentAt ?? o.dueAt ?? nowIso(), nowIso(), o.id).run();
        changed += r.meta.changes ?? 0;
      } else if (o.status === 'error') {
        const r = await db.prepare(
          `UPDATE drafts SET status = 'failed', last_error = ?, updated_at = ? WHERE buffer_post_id = ? AND status = 'queued'`
        ).bind(`Buffer could not publish: ${o.error ?? 'unknown error'}`, nowIso(), o.id).run();
        changed += r.meta.changes ?? 0;
      }
    }
  } catch (err) {
    if (err instanceof BufferRateLimited) throw err;
  }
  return changed;
}

async function fillChannel(
  db: D1Database, client: BufferClient, orgId: string, ch: ChannelRow, activeId: string | null, maxQueue: number,
  wait: (ms: number) => Promise<void>,
): Promise<ChannelFill> {
  const name = channelName(ch);
  const base: ChannelFill = { channel_id: ch.id, channel_name: name, filled: 0, failed: 0, queue_size: null, slots: null };
  if (ch.is_queue_paused) return { ...base, reason: 'paused' };
  if (ch.is_disconnected) return { ...base, reason: 'disconnected' };
  if (ch.is_locked) return { ...base, reason: 'locked' };

  await syncOutcomes(db, client, orgId, ch.id);
  const { totalCount } = await client.getPendingPosts(orgId, ch.id);
  const slots = maxQueue - totalCount;
  const result: ChannelFill = { ...base, queue_size: totalCount, slots: Math.max(0, slots) };
  if (slots <= 0) {
    await logActivity(db, 'Queue check', `${name} is full (${totalCount}/${maxQueue}). No action needed.`, { channelId: ch.id });
    return { ...result, reason: 'queue_full' };
  }

  // This channel's drafts only; drafts saved without a channel belong to the default channel.
  const { results: eligible } = await db.prepare(
    `SELECT * FROM drafts WHERE status = 'pending' AND (channel_id = ? OR (channel_id IS NULL AND ? = ?))
     ORDER BY CASE WHEN scheduled_at IS NULL THEN 1 ELSE 0 END, scheduled_at ASC, created_at ASC, id ASC LIMIT ?`
  ).bind(ch.id, activeId ?? '', ch.id, slots).all<Draft>();
  if (eligible.length === 0) {
    await logActivity(db, 'Queue check', `${slots} slots free on ${name}, but no drafts to send.`, { channelId: ch.id });
    return { ...result, reason: 'no_drafts' };
  }

  for (const draft of eligible) {
    if (!(await claim(db, draft.id))) continue; // another run took it
    const preview = truncate(draft.text, 40);
    try {
      await sendDraft(db, client, orgId, ch, ch.id, draft, 'auto', wait);
      result.filled++;
      await logActivity(db, 'Queued', `"${preview}" sent to ${name}${draft.scheduled_at ? ' @ ' + draft.scheduled_at : ''}`,
        { channelId: ch.id, draftId: draft.id });
    } catch (err: any) {
      if (err instanceof BufferRejected) {
        await updateDraftStatus(db, draft.id, 'failed', null, err.message);
        result.failed++;
        await logActivity(db, 'Failed', `Could not queue "${truncate(draft.text, 30)}": ${err.message}`, { channelId: ch.id, draftId: draft.id });
        continue;
      }
      await release(db, draft.id);
      if (err instanceof BufferLimitReached) {
        await logActivity(db, 'Queue check', `${name}: ${err.message}. Remaining drafts stay pending.`, { channelId: ch.id });
        return { ...result, reason: 'limit_reached', error: err.message };
      }
      throw err; // rate limit / outage: the caller stops the whole run
    }
  }
  await logActivity(db, 'Fill complete',
    `Added ${result.filled} post${result.filled !== 1 ? 's' : ''} to ${name} (${totalCount + result.filled}/${maxQueue} slots used).`,
    { channelId: ch.id });
  return result;
}

/** Fills every enabled channel (or one), one run at a time. */
export async function runFill(db: D1Database, client: BufferClient, opts: FillOptions): Promise<FillRun> {
  const orgId = await getConfig(db, 'organization_id');
  if (!orgId) return { channels: [], not_configured: true };
  if (!(await acquireFillLock(db))) return { channels: [], locked: true };
  const wait = opts.wait ?? ((ms: number) => new Promise<void>(r => setTimeout(r, ms)));
  const run: FillRun = { channels: [] };
  try {
    await recoverStaleClaims(db);
    // Buffer's current list first: a channel removed or locked in Buffer is skipped instead of failing the run.
    // Best effort: if Buffer can't be asked, the stored list is used.
    await refreshFromBuffer(db, client, orgId).catch(() => {});
    const activeId = await getConfig(db, 'active_channel_id');
    let channels = await listChannels(db);
    if (channels.length === 0 && activeId) {
      // Not migrated to the channels table yet (no refresh done): behave like the first version, active channel only.
      channels = [{
        id: activeId, service: '', name: activeId.slice(0, 8) + '...', display_name: null, avatar: null, channel_type: null,
        descriptor: null, label: null, kind: null, scheduling_type: null, filler_enabled: 1, max_queue: opts.maxQueueFallback,
        is_queue_paused: 0, is_disconnected: 0, retired_at: null, missing_since: null, last_synced_at: null, last_fill_json: null,
        created_at: nowIso(),
      }];
    }
    const targets = channels.filter(c =>
      (!opts.channelId || c.id === opts.channelId) && !c.retired_at && !c.missing_since);

    for (const ch of targets) {
      if (!ch.filler_enabled && !opts.includeDisabled) {
        run.channels.push({ channel_id: ch.id, channel_name: channelName(ch), filled: 0, failed: 0, queue_size: null, slots: null, reason: 'filler_off' });
        continue;
      }
      const maxQueue = Math.min(ch.max_queue || opts.maxQueueFallback, 10_000);
      let res: ChannelFill;
      try {
        res = await fillChannel(db, client, orgId, ch, activeId, maxQueue, wait);
      } catch (err: any) {
        const reason = err instanceof BufferRateLimited ? 'rate_limited' : err instanceof BufferUnavailable ? 'unavailable'
          : err instanceof BufferNoAccess ? 'no_access' : 'error';
        res = { channel_id: ch.id, channel_name: channelName(ch), filled: 0, failed: 0, queue_size: null, slots: null, reason, error: err.message };
        if (reason === 'no_access') {
          // This channel only: Buffer refuses the key access to it (locked by the plan, removed, other organisation).
          await logActivity(db, 'Channel unavailable',
            `${channelName(ch)} skipped: Buffer refuses access to it (${err.message}). Check it in Buffer › Channels.`, { channelId: ch.id });
        } else {
          await logActivity(db, 'Error', `Queue check on ${channelName(ch)} failed: ${err.message}`, { channelId: ch.id });
        }
        if (reason === 'rate_limited' || reason === 'unavailable') run.stopped = reason;
      }
      run.channels.push(res);
      const snap: FillSnapshot = {
        at: nowIso(), filled: res.filled, failed: res.failed,
        queue_size: res.queue_size === null ? null : res.queue_size + res.filled,
        slots: res.slots === null ? null : Math.max(0, res.slots - res.filled),
        reason: res.reason, error: res.error,
      };
      if (await getChannel(db, ch.id)) await saveFillSnapshot(db, ch.id, snap);
      if (run.stopped) break;
    }
  } finally {
    await releaseFillLock(db);
  }
  return run;
}

/** The first version's answer shape for `/api/check-and-fill`, built from the default channel's result. */
export function legacyResult(run: FillRun, activeId: string | null): FillResult {
  if (run.not_configured) return { filled: 0, reason: 'not_configured' };
  if (run.locked) return { filled: 0, reason: 'error', error: 'A fill is already running. Try again in a minute.' };
  const filled = run.channels.reduce((n, c) => n + c.filled, 0);
  const mine = run.channels.find(c => c.channel_id === activeId) ?? run.channels[0];
  if (!mine) return { filled: 0, reason: 'not_configured' };
  const out: FillResult = { filled };
  if (mine.queue_size !== null) out.queueSize = mine.queue_size;
  if (mine.slots !== null) out.slotsAvailable = mine.slots;
  if (filled === 0 && mine.reason) {
    out.reason = mine.reason === 'queue_full' || mine.reason === 'no_drafts' ? mine.reason : 'error';
    if (mine.error) out.error = mine.error;
  }
  return out;
}
