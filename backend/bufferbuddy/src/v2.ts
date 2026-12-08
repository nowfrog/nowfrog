// /api/v2: typed, multi-channel API for the native nowfrog client. Mounted behind the same Bearer check as /api.

import { Hono } from 'hono';
import { createBufferClient, BufferRejected, BufferRateLimited, BufferUnavailable, BufferLimitReached } from './buffer-api';
import {
  currentPlan, getChannel, patchChannel, requireActiveChannel, restoreChannel, retireChannel, serializeChannel,
  serializedChannels, upsertChannels, channelCounts,
} from './channels';
import { runFill, sendDraft, syncOutcomes } from './auto-filler';
import {
  ARCHIVE_SQL, Draft, addDraft, deleteDraft, getActivityLog, getAllConfig, getConfig, getDraft, getDraftByClientId,
  getDraftsPaginated, logActivity, setConfig, updateDraftStatus,
} from './db';
import {
  findDraft, mediaKey, mediaKeysOf, normalizeTags, requireDraft, serializeDraft, validateClientId, validateMedia,
  validateMetadata, validateText,
} from './drafts';
import { checkUpload, deleteUnreferenced, newKey } from './media';
import { listDevices, revokeDevice } from './auth';
import { Env, HttpError, clampInt, normIso, nowIso, readBody, truncate } from './util';

export const API_VERSION = 2;

const v2 = new Hono<Env & { Variables: { deviceId?: string } }>();

const buffer = (c: { env: Env['Bindings'] }) => createBufferClient(c.env.BUFFER_API_KEY);
const maxQueueFallback = (c: { env: Env['Bindings'] }) => clampInt(c.env.MAX_QUEUE_SIZE, 10, 1, 2000);

async function requireOrg(db: D1Database): Promise<string> {
  const org = await getConfig(db, 'organization_id');
  if (!org) throw new HttpError(400, 'Choose your Buffer organisation first', 'not_configured');
  return org;
}

/** Turns Buffer errors met inside a request into the right status (B-14). */
function bufferError(err: unknown): never {
  if (err instanceof HttpError) throw err;
  if (err instanceof BufferRateLimited) throw new HttpError(429, (err as Error).message, 'rate_limited');
  if (err instanceof BufferUnavailable) throw new HttpError(503, (err as Error).message, 'buffer_unavailable');
  if (err instanceof BufferLimitReached) throw new HttpError(409, (err as Error).message, 'limit_reached');
  if (err instanceof BufferRejected) throw new HttpError(422, (err as Error).message, 'buffer_rejected');
  throw err;
}

/** A draft whose channel is retired is history: read-only. */
async function requireWritable(db: D1Database, d: Draft): Promise<void> {
  if (!d.channel_id) return;
  const ch = await getChannel(db, d.channel_id);
  if (ch?.retired_at) throw new HttpError(409, 'This post belongs to a retired channel and is read-only.', 'channel_retired');
}

// ---- State ----

v2.get('/version', c => c.json({ api: API_VERSION }));

v2.get('/state', async c => {
  const db = c.env.DB;
  const [config, channels, plan] = await Promise.all([getAllConfig(db), serializedChannels(db), currentPlan(db)]);
  return c.json({
    api: API_VERSION,
    organization_id: config.organization_id || null,
    active_channel_id: config.active_channel_id || null,
    daily_cron_enabled: config.daily_cron_enabled === 'true',
    cron_hour_utc: clampInt(config.cron_hour_utc, 8, 0, 23),
    last_fill_at: config.last_fill_at || null,
    plan,
    organizations: JSON.parse(config.cached_orgs || '[]'),
    channels,
  });
});

v2.post('/config', async c => {
  const db = c.env.DB;
  const body = await readBody(c.req);
  if ('organization_id' in body) {
    if (typeof body.organization_id !== 'string' || !body.organization_id) throw new HttpError(400, 'organization_id must be text');
    const old = await getConfig(db, 'organization_id');
    await setConfig(db, 'organization_id', body.organization_id);
    if (old && old !== body.organization_id) {
      // B-29: the old organisation's channel list and default channel no longer apply.
      await db.prepare("DELETE FROM config WHERE key IN ('active_channel_id','cached_channels')").run();
    }
  }
  if ('active_channel_id' in body) {
    if (typeof body.active_channel_id !== 'string') throw new HttpError(400, 'active_channel_id must be text');
    await requireActiveChannel(db, body.active_channel_id);
    await setConfig(db, 'active_channel_id', body.active_channel_id);
  }
  if ('daily_cron_enabled' in body) {
    const v = body.daily_cron_enabled;
    if (typeof v !== 'boolean' && v !== 'true' && v !== 'false') throw new HttpError(400, 'daily_cron_enabled must be true or false');
    await setConfig(db, 'daily_cron_enabled', String(v === true || v === 'true'));
  }
  if ('cron_hour_utc' in body) {
    const n = Number(body.cron_hour_utc);
    if (!Number.isInteger(n) || n < 0 || n > 23) throw new HttpError(400, 'cron_hour_utc must be 0-23');
    await setConfig(db, 'cron_hour_utc', String(n));
  }
  if ('buffer_plan' in body) {
    if (body.buffer_plan !== 'free' && body.buffer_plan !== 'paid') throw new HttpError(400, 'buffer_plan must be free or paid');
    await setConfig(db, 'buffer_plan', body.buffer_plan);
  }
  return c.json({ success: true });
});

// ---- Channels ----

v2.get('/channels', async c => c.json(await serializedChannels(c.env.DB)));

v2.post('/channels/refresh', async c => {
  const db = c.env.DB;
  const org = await requireOrg(db);
  try {
    const list = await buffer(c).getChannels(org);
    await upsertChannels(db, list, true);
    await setConfig(db, 'cached_channels', JSON.stringify(list.map(ch => ({
      id: ch.id, name: ch.name, displayName: ch.displayName, service: ch.service, avatar: ch.avatar, isQueuePaused: ch.isQueuePaused,
    }))));
    return c.json({ channels: await serializedChannels(db), stale: false });
  } catch (err: any) {
    // B-35: say the list is stale instead of hiding the error.
    return c.json({ channels: await serializedChannels(db), stale: true, error: err.message });
  }
});

v2.patch('/channels/:id', async c => {
  const db = c.env.DB;
  const ch = await patchChannel(db, c.req.param('id'), await readBody(c.req));
  const counts = await channelCounts(db);
  return c.json(serializeChannel(ch, counts.get(ch.id), (await currentPlan(db)).max_queue_per_channel));
});

v2.post('/channels/:id/retire', async c => {
  const db = c.env.DB;
  const body = await readBody(c.req);
  const res = await retireChannel(db, c.req.param('id'), String(body.unsent ?? 'keep'),
    typeof body.to === 'string' ? body.to : null, mediaKeysOf);
  const mediaDeleted = await deleteUnreferenced(db, c.env.R2, res.mediaKeys);
  const counts = await channelCounts(db);
  return c.json({
    channel: serializeChannel(res.channel, counts.get(res.channel.id)),
    kept: res.kept, moved: res.moved, deleted: res.deleted, media_deleted: mediaDeleted,
  });
});

v2.post('/channels/:id/restore', async c => {
  const db = c.env.DB;
  const ch = await restoreChannel(db, c.req.param('id'));
  const counts = await channelCounts(db);
  return c.json(serializeChannel(ch, counts.get(ch.id)));
});

// ---- Drafts ----

v2.get('/drafts', async c => {
  const result = await getDraftsPaginated(c.env.DB, {
    page: clampInt(c.req.query('page'), 1, 1, 100_000),
    limit: clampInt(c.req.query('limit'), 50, 1, 500),
    sort: c.req.query('sort') || 'created-desc',
    filter: c.req.query('view') || 'all',
    channelId: c.req.query('channel_id') || null,
    status: c.req.query('status') || null,
  });
  return c.json({
    drafts: result.drafts.map(serializeDraft), total: result.total, page: result.page, limit: result.limit,
    total_pages: result.totalPages,
  });
});

v2.get('/drafts/:ref', async c => c.json(serializeDraft(await requireDraft(c.env.DB, c.req.param('ref')))));

v2.post('/drafts', async c => {
  const db = c.env.DB;
  const body = await readBody(c.req);
  const clientId = validateClientId(body.client_id);
  if (clientId) {
    const existing = await getDraftByClientId(db, clientId);
    if (existing) return c.json(serializeDraft(existing)); // replayed by an offline queue: same answer, no duplicate
  }
  const text = validateText(body.text);
  const channelId = typeof body.channel_id === 'string' && body.channel_id ? body.channel_id : await getConfig(db, 'active_channel_id');
  if (!channelId) throw new HttpError(400, 'Choose a channel', 'no_channel');
  const ch = await requireActiveChannel(db, channelId);
  const origin = new URL(c.req.url).origin;
  const media = validateMedia(body.media, origin);
  const meta = validateMetadata(body.platform_metadata);
  const scheduledAt = normIso(body.scheduled_at);
  const id = await addDraft(db, text, ch.id, normalizeTags(body.tags), JSON.stringify(media), scheduledAt, JSON.stringify(meta), {
    clientId, channelName: ch.label || ch.display_name || ch.name, channelService: ch.service,
  });
  await logActivity(db, 'New draft', `"${truncate(text, 40)}" saved`, { channelId: ch.id, draftId: id });
  return c.json(serializeDraft((await getDraft(db, id))!), 201);
});

v2.patch('/drafts/:ref', async c => {
  const db = c.env.DB;
  const d = await requireDraft(db, c.req.param('ref'));
  await requireWritable(db, d);
  if (!['pending', 'failed'].includes(d.status)) {
    throw new HttpError(409, d.status === 'queued' ? 'This post is in Buffer: take it out of the queue to edit it.' : `A ${d.status} post can't be edited.`, 'not_editable');
  }
  const body = await readBody(c.req);
  const origin = new URL(c.req.url).origin;
  const sets: string[] = [];
  const args: unknown[] = [];
  let removedKeys: string[] = [];
  if ('text' in body) { sets.push('text = ?'); args.push(validateText(body.text)); }
  if ('tags' in body) { sets.push('tags = ?'); args.push(normalizeTags(body.tags)); }
  if ('media' in body) {
    const media = validateMedia(body.media, origin);
    const keep = new Set(media.map(m => mediaKey(m.url)));
    removedKeys = mediaKeysOf(d.media).filter(k => !keep.has(k));
    sets.push('media = ?', 'buffer_asset_ids = NULL');
    args.push(JSON.stringify(media));
  }
  if ('scheduled_at' in body) { sets.push('scheduled_at = ?'); args.push(normIso(body.scheduled_at)); }
  if ('platform_metadata' in body) { sets.push('platform_metadata = ?'); args.push(JSON.stringify(validateMetadata(body.platform_metadata))); }
  if ('channel_id' in body) {
    if (typeof body.channel_id !== 'string') throw new HttpError(400, 'channel_id must be text');
    const ch = await requireActiveChannel(db, body.channel_id);
    sets.push('channel_id = ?', 'channel_name = ?', 'channel_service = ?');
    args.push(ch.id, ch.label || ch.display_name || ch.name, ch.service);
  }
  if (d.status === 'failed') sets.push("status = 'pending'", 'last_error = NULL');
  if (sets.length) {
    sets.push('updated_at = ?');
    args.push(nowIso());
    await db.prepare(`UPDATE drafts SET ${sets.join(', ')} WHERE id = ?`).bind(...args, d.id).run();
  }
  await deleteUnreferenced(db, c.env.R2, removedKeys);
  return c.json(serializeDraft((await getDraft(db, d.id))!));
});

/** Takes a queued post out of Buffer. Errors that mean "already gone" are fine. */
async function removeFromBuffer(c: { env: Env['Bindings'] }, d: Draft): Promise<boolean> {
  if (!d.buffer_post_id) return false;
  try {
    await buffer(c).deletePost(d.buffer_post_id);
    return true;
  } catch (err) {
    if (err instanceof BufferRejected) return false; // not found / already sent: nothing to undo
    bufferError(err);
  }
}

function isWaitingInBuffer(d: Draft): boolean {
  return d.status === 'queued' && !!d.buffer_post_id && (!d.scheduled_at || d.scheduled_at > nowIso());
}

async function deleteOne(c: { env: Env['Bindings'] }, d: Draft): Promise<{ remote: boolean }> {
  // B-11: a post still waiting in Buffer is removed there first, so it is not published without its media.
  const remote = isWaitingInBuffer(d) ? await removeFromBuffer(c, d) : false;
  await deleteDraft(c.env.DB, d.id);
  await deleteUnreferenced(c.env.DB, c.env.R2, mediaKeysOf(d.media));
  await logActivity(c.env.DB, 'Deleted', `Draft "${truncate(d.text, 40)}" removed${remote ? ' (and from Buffer)' : ''}`,
    { channelId: d.channel_id, draftId: d.id });
  return { remote };
}

v2.delete('/drafts/:ref', async c => {
  const d = await findDraft(c.env.DB, c.req.param('ref'));
  if (!d) return c.json({ deleted: false, remote_deleted: false }); // already gone: an offline replay is fine
  const { remote } = await deleteOne(c, d);
  return c.json({ deleted: true, remote_deleted: remote });
});

v2.post('/drafts/:ref/retry', async c => {
  const db = c.env.DB;
  const d = await requireDraft(db, c.req.param('ref'));
  await requireWritable(db, d);
  if (d.status !== 'failed') throw new HttpError(400, 'Only failed drafts can be retried');
  const body = await readBody(c.req).catch(() => ({} as Record<string, unknown>));
  // B-21: a date in the past would fail again; without a new date the post joins Buffer's queue at its next slot.
  let scheduledAt = d.scheduled_at;
  if ('scheduled_at' in body) scheduledAt = normIso(body.scheduled_at);
  else if (scheduledAt && scheduledAt <= nowIso()) scheduledAt = null;
  await db.prepare(
    `UPDATE drafts SET status = 'pending', last_error = NULL, scheduled_at = ?, buffer_asset_ids = NULL, posted_at = NULL,
                       claimed_at = NULL, updated_at = ? WHERE id = ?`
  ).bind(scheduledAt, nowIso(), d.id).run();
  await logActivity(db, 'Retry', `Draft "${truncate(d.text, 40)}" reset to pending`, { channelId: d.channel_id, draftId: d.id });
  return c.json(serializeDraft((await getDraft(db, d.id))!));
});

v2.post('/drafts/:ref/unqueue', async c => {
  const db = c.env.DB;
  const d = await requireDraft(db, c.req.param('ref'));
  await requireWritable(db, d);
  if (d.status !== 'queued') throw new HttpError(409, 'Only posts waiting in Buffer can be taken out');
  await removeFromBuffer(c, d);
  await updateDraftStatus(db, d.id, 'pending');
  await logActivity(db, 'Unqueued', `"${truncate(d.text, 40)}" taken out of Buffer, back in the pool`, { channelId: d.channel_id, draftId: d.id });
  return c.json(serializeDraft((await getDraft(db, d.id))!));
});

v2.post('/drafts/:ref/send-now', async c => {
  const db = c.env.DB;
  const d = await requireDraft(db, c.req.param('ref'));
  await requireWritable(db, d);
  if (!['pending', 'failed'].includes(d.status)) throw new HttpError(409, `A ${d.status} post can't be sent now`);
  const org = await requireOrg(db);
  const channelId = d.channel_id || (await getConfig(db, 'active_channel_id'));
  if (!channelId) throw new HttpError(400, 'Choose a channel', 'no_channel');
  const ch = await requireActiveChannel(db, channelId);
  const r = await db.prepare(`UPDATE drafts SET status = 'sending', claimed_at = ? WHERE id = ? AND status IN ('pending','failed')`)
    .bind(nowIso(), d.id).run();
  if ((r.meta.changes ?? 0) !== 1) throw new HttpError(409, 'This post is being sent already');
  try {
    await sendDraft(db, buffer(c), org, ch, ch.id, d, 'shareNow', ms => new Promise(res => setTimeout(res, ms)));
  } catch (err: any) {
    if (err instanceof BufferRejected) {
      await updateDraftStatus(db, d.id, 'failed', null, err.message);
    } else {
      await db.prepare(`UPDATE drafts SET status = ?, claimed_at = NULL WHERE id = ?`).bind(d.status, d.id).run();
    }
    bufferError(err);
  }
  await logActivity(db, 'Queued', `"${truncate(d.text, 40)}" sent now to ${ch.label || ch.display_name || ch.name}`, { channelId: ch.id, draftId: d.id });
  return c.json(serializeDraft((await getDraft(db, d.id))!));
});

v2.post('/drafts/:ref/duplicate', async c => {
  const db = c.env.DB;
  const d = await requireDraft(db, c.req.param('ref'));
  const body = await readBody(c.req).catch(() => ({} as Record<string, unknown>));
  const clientId = validateClientId(body.client_id);
  if (clientId) {
    const existing = await getDraftByClientId(db, clientId);
    if (existing) return c.json(serializeDraft(existing));
  }
  const channelId = typeof body.channel_id === 'string' ? body.channel_id : d.channel_id;
  if (!channelId) throw new HttpError(400, 'Choose a channel', 'no_channel');
  const ch = await requireActiveChannel(db, channelId);
  const id = await addDraft(db, d.text, ch.id, d.tags, d.media, normIso(body.scheduled_at), d.platform_metadata, {
    clientId, channelName: ch.label || ch.display_name || ch.name, channelService: ch.service,
  });
  await logActivity(db, 'New draft', `"${truncate(d.text, 40)}" duplicated`, { channelId: ch.id, draftId: id });
  return c.json(serializeDraft((await getDraft(db, id))!), 201);
});

v2.post('/drafts/bulk', async c => {
  const body = await readBody(c.req);
  const refs = Array.isArray(body.refs) ? body.refs.map(String).slice(0, 500) : null;
  if (!refs) throw new HttpError(400, 'refs must be an array');
  const action = String(body.action);
  if (!['delete', 'retry', 'move'].includes(action)) throw new HttpError(400, 'action must be delete, retry or move');
  const db = c.env.DB;
  const target = action === 'move' ? await requireActiveChannel(db, String(body.channel_id ?? '')) : null;
  let done = 0;
  const failed: { ref: string; error: string }[] = [];
  for (const ref of refs) {
    try {
      const d = await findDraft(db, ref);
      if (!d) { if (action === 'delete') done++; else failed.push({ ref, error: 'Draft not found' }); continue; }
      if (action === 'delete') {
        await deleteOne(c, d);
      } else if (action === 'retry') {
        await requireWritable(db, d);
        if (d.status !== 'failed') throw new HttpError(400, 'Not failed');
        const past = d.scheduled_at && d.scheduled_at <= nowIso();
        await db.prepare(`UPDATE drafts SET status = 'pending', last_error = NULL, buffer_asset_ids = NULL, updated_at = ?,
                          scheduled_at = CASE WHEN ? THEN NULL ELSE scheduled_at END WHERE id = ?`)
          .bind(nowIso(), past ? 1 : 0, d.id).run();
      } else if (target) {
        // Moving is how unsent posts leave a retired channel, so only the target must be active.
        if (!['pending', 'failed'].includes(d.status)) throw new HttpError(409, 'Only unsent posts can move');
        await db.prepare(`UPDATE drafts SET channel_id = ?, channel_name = ?, channel_service = ?, status = 'pending', last_error = NULL,
                          buffer_asset_ids = NULL, updated_at = ? WHERE id = ?`)
          .bind(target.id, target.label || target.display_name || target.name, target.service, nowIso(), d.id).run();
      }
      done++;
    } catch (err: any) {
      failed.push({ ref, error: err.message });
    }
  }
  return c.json({ done, failed });
});

// ---- Queue ----

v2.post('/check-and-fill', async c => {
  const db = c.env.DB;
  // B-25: a short cool-down between manual fills, so repeated taps don't burn Buffer's daily budget.
  const last = await getConfig(db, 'last_manual_fill');
  if (last && Date.now() - Date.parse(last) < 30_000) throw new HttpError(429, 'A fill just ran. Try again in 30 seconds.', 'cooldown');
  await setConfig(db, 'last_manual_fill', nowIso());
  const channelId = c.req.query('channel_id') || null;
  const run = await runFill(db, buffer(c), {
    channelId, includeDisabled: !!channelId, maxQueueFallback: maxQueueFallback(c),
  });
  return c.json(run);
});

v2.post('/clear-archive', async c => {
  const db = c.env.DB;
  const channelId = c.req.query('channel_id') || null;
  // B-2: only posts Buffer already has, and only once their date is an hour behind us.
  const cutoff = new Date(Date.now() - 3600_000).toISOString();
  const where = `${ARCHIVE_SQL}${channelId ? ' AND channel_id = ?' : ''}`;
  const args = channelId ? [cutoff, channelId] : [cutoff];
  const { results } = await db.prepare(`SELECT id, media FROM drafts WHERE ${where}`).bind(...args).all<{ id: number; media: string }>();
  if (results.length) await db.prepare(`DELETE FROM drafts WHERE ${where}`).bind(...args).run();
  const mediaDeleted = await deleteUnreferenced(db, c.env.R2, results.flatMap(r => mediaKeysOf(r.media)));
  await logActivity(db, 'Archive cleared', `Deleted ${results.length} sent post(s) and their media`, { channelId });
  return c.json({ deleted: results.length, media_deleted: mediaDeleted });
});

v2.post('/sync-status', async c => {
  const db = c.env.DB;
  const org = await requireOrg(db);
  const channelId = c.req.query('channel_id');
  const ids = channelId ? [channelId] : (await serializedChannels(db)).filter(ch => !ch.retired_at && !ch.missing_since).map(ch => ch.id);
  let updated = 0;
  try {
    for (const id of ids) updated += await syncOutcomes(db, buffer(c), org, id);
  } catch (err) {
    bufferError(err);
  }
  return c.json({ updated });
});

v2.get('/activity', async c => {
  const logs = await getActivityLog(c.env.DB, clampInt(c.req.query('limit'), 50, 1, 500), {
    channelId: c.req.query('channel_id') || null,
    afterId: clampInt(c.req.query('after_id'), 0, 0, Number.MAX_SAFE_INTEGER) || null,
  });
  return c.json(logs);
});

// ---- Media ----

/** Streaming upload (B-6): the body is the file; Content-Length is checked before anything is read. */
v2.put('/media', async c => {
  const length = Number(c.req.header('Content-Length') ?? NaN);
  if (!Number.isFinite(length) || length <= 0) throw new HttpError(411, 'Content-Length is required');
  const contentType = c.req.header('Content-Type') || '';
  const { ext, isVideo } = checkUpload(contentType, length);
  const body = c.req.raw.body;
  if (!body) throw new HttpError(400, 'No file provided');
  const key = newKey(ext);
  const { readable, writable } = new FixedLengthStream(length);
  const pump = body.pipeTo(writable);
  await c.env.R2.put(key, readable, { httpMetadata: { contentType: contentType.split(';')[0].trim() } });
  await pump;
  const url = `${new URL(c.req.url).origin}/media/${key}`;
  return c.json({ url, type: isVideo ? 'video' : 'image', key, bytes: length }, 201);
});

/** Removes an upload no draft uses (a thumbnail removed before saving, B-18). */
v2.delete('/media', async c => {
  const key = mediaKey(c.req.query('url'));
  if (!key) throw new HttpError(400, 'url must be a file uploaded to this BufferBuddy');
  const deleted = await deleteUnreferenced(c.env.DB, c.env.R2, [key]);
  return c.json({ deleted: deleted > 0 });
});

// ---- Devices ----

v2.get('/auth/devices', async c => c.json(await listDevices(c.env.DB)));
v2.delete('/auth/devices/:id', async c => c.json({ revoked: await revokeDevice(c.env.DB, c.req.param('id')) }));
v2.post('/auth/logout', async c => {
  const id = c.get('deviceId');
  return c.json({ revoked: id ? await revokeDevice(c.env.DB, id) : false });
});

export default v2;
