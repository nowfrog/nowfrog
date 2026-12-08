// BufferBuddy Worker. The first version's routes keep their paths and answer shapes (the PWA keeps working);
// their bugs are fixed in place. The native client uses /api/v2 (src/v2.ts).

import { Hono } from 'hono';
import { createBufferClient } from './buffer-api';
import {
  getDrafts, getAllDrafts, getDraft, updateDraft, deleteDraft, updateDraftStatus, getConfig, setConfig, getAllConfig,
  logActivity, getActivityLog, getDraftsPaginated, getRecentMedia, countDrafts, addDraft, ARCHIVE_SQL,
} from './db';
import { legacyResult, runFill } from './auto-filler';
import {
  checkPassword, createSession, issueDeviceToken, legacyToken, sessionCookie, verifyBearer, verifySession, wantsJson,
} from './auth';
import { getChannel, requireActiveChannel, upsertChannels, FillSnapshot } from './channels';
import { mediaKeysOf, normalizeTags, validateMedia, validateMetadata, validateText } from './drafts';
import { checkUpload, deleteUnreferenced, newKey, serveMedia } from './media';
import v2 from './v2';
import { Bindings, Env, HttpError, clampInt, normIso, parseJson, readBody, truncate } from './util';

const app = new Hono<Env & { Variables: { deviceId?: string } }>();

// B-14: every error is JSON with the right status (no plain-text 500).
app.onError((err, c) => {
  if (err instanceof HttpError) return c.json({ error: err.message, code: err.code }, err.status as any);
  console.error('[BufferBuddy]', err);
  return c.json({ error: err.message || 'Internal error', code: 'internal' }, 500);
});

// ---- In-memory caches (per isolate) ----
let orgsCache: { data: any[] | null; fetchedAt: number } = { data: null, fetchedAt: 0 };
let channelsCache: { data: any[] | null; orgId: string | null; fetchedAt: number } = { data: null, orgId: null, fetchedAt: 0 };
const CACHE_MS = 10 * 60_000;

function getCookieValue(header: string, name: string): string | null {
  const match = header.match(new RegExp(`(?:^|;\\s*)${name}=([^;]*)`));
  return match ? match[1] : null;
}

function gateLoginPage(): Response {
  return new Response(`<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>BufferBuddy</title>
<link rel="manifest" href="/manifest.json">
<link rel="icon" href="/icon-192.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/icon-192.svg">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="BufferBuddy">
<meta name="theme-color" content="#0f172a">
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{min-height:100dvh;display:flex;align-items:center;justify-content:center;
background:#0f172a;color:#e2e8f0;font-family:-apple-system,system-ui,sans-serif}
.c{background:#1e293b;padding:2rem;border-radius:1rem;width:90%;max-width:360px;text-align:center}
h1{font-size:1.5rem;margin-bottom:1.5rem}
input{width:100%;padding:.75rem 1rem;border:1px solid #334155;border-radius:.5rem;
background:#0f172a;color:#e2e8f0;font-size:1rem;margin-bottom:1rem;outline:none}
input:focus{border-color:#3b82f6}
button{width:100%;padding:.75rem;border:none;border-radius:.5rem;
background:#3b82f6;color:#fff;font-size:1rem;cursor:pointer;font-weight:600}
button:hover{background:#2563eb}
.e{color:#f87171;margin-top:.75rem;font-size:.875rem;min-height:1.25rem}
</style></head><body>
<div class="c">
<h1>BufferBuddy</h1>
<form id="f"><input type="password" id="p" placeholder="Password" autofocus autocomplete="current-password">
<button type="submit">Enter</button></form>
<p class="e" id="e"></p>
</div>
<script>
document.getElementById('f').onsubmit=async e=>{
e.preventDefault();const p=document.getElementById('p').value;
const r=await fetch('/_auth/login',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({password:p})});
if(r.ok){const d=await r.json();if(d.token)localStorage.setItem('bb_token',d.token);location.reload()}
else{document.getElementById('e').textContent=r.status===429?'Too many tries, wait 15 minutes':'Wrong password';document.getElementById('p').value='';document.getElementById('p').focus()}
};
</script></body></html>`, { headers: { 'Content-Type': 'text/html;charset=utf-8' } });
}

// ---- Login ----

async function login(c: any, withOk: boolean) {
  const body = await readBody(c.req);
  await checkPassword(c.env, c.req.raw.headers, body.password);
  const session = await createSession(c.env);
  const token = await legacyToken(c.env);
  c.header('Set-Cookie', sessionCookie(session.value, session.maxAge));
  return c.json(withOk ? { ok: true, token } : { token });
}

app.post('/_auth/login', c => login(c, true));
app.post('/api/login', c => login(c, false));

/** Native login: a token for this device (revocable) when TOKEN_SECRET is set, otherwise the legacy token. */
app.post('/api/v2/auth/device', async c => {
  const body = await readBody(c.req);
  await checkPassword(c.env, c.req.raw.headers, body.password);
  const name = typeof body.device_name === 'string' ? body.device_name : 'device';
  const issued = await issueDeviceToken(c.env, name);
  return c.json({ token: issued.token, device_id: issued.device_id, api: 2 });
});

// ---- Gate: protect everything else ----
app.use('*', async (c, next) => {
  const path = c.req.path;
  if (path === '/_auth/login' || path === '/api/login' || path === '/api/v2/auth/device') return next();
  if (/^\/(manifest\.json|sw\.js|icon-.*\.svg|favicon\.ico)$/.test(path)) return next();
  // Media must stay public: Buffer fetches these URLs.
  if (path.startsWith('/media/uploads/')) return next();

  const session = getCookieValue(c.req.header('Cookie') || '', 'bb_session');
  if (session && await verifySession(c.env, session)) return next();
  if (path.startsWith('/api/') && c.req.header('Authorization')?.startsWith('Bearer ')) return next();
  // Native clients get a real 401 instead of the HTML page.
  if (path.startsWith('/api/') && wantsJson(c.req.raw.headers)) return c.json({ error: 'Unauthorized' }, 401);
  return gateLoginPage();
});

// ---- Bearer check for /api/* ----
app.use('/api/*', async (c, next) => {
  if (c.req.path === '/api/login' || c.req.path === '/api/v2/auth/device') return next();
  const auth = c.req.header('Authorization');
  if (!auth || !auth.startsWith('Bearer ')) return c.json({ error: 'Unauthorized' }, 401);
  const check = await verifyBearer(c.env, auth.slice(7));
  if (!check.ok) return c.json({ error: check.reason ?? 'Invalid token' }, 401);
  if (check.deviceId) c.set('deviceId', check.deviceId);
  return next();
});

app.route('/api/v2', v2);

// ---- First-version routes (shapes unchanged) ----

app.get('/api/saved-channels', async c => {
  return c.json({
    organizations: parseJson(await getConfig(c.env.DB, 'cached_orgs'), []),
    channels: parseJson(await getConfig(c.env.DB, 'cached_channels'), []),
  });
});

app.get('/api/buffer/organizations', async c => {
  const now = Date.now();
  if (orgsCache.data && now - orgsCache.fetchedAt < CACHE_MS) return c.json(orgsCache.data);
  try {
    const orgs = await createBufferClient(c.env.BUFFER_API_KEY).getOrganizations();
    orgsCache = { data: orgs, fetchedAt: now };
    await setConfig(c.env.DB, 'cached_orgs', JSON.stringify(orgs));
    return c.json(orgs);
  } catch (err: any) {
    if (orgsCache.data) {
      c.header('X-Stale', '1'); // B-35
      return c.json(orgsCache.data);
    }
    return c.json({ error: err.message }, 502);
  }
});

app.get('/api/buffer/channels', async c => {
  const orgId = await getConfig(c.env.DB, 'organization_id');
  if (!orgId) return c.json({ error: 'No organization configured' }, 400);
  const now = Date.now();
  if (channelsCache.data && channelsCache.orgId === orgId && now - channelsCache.fetchedAt < CACHE_MS) {
    return c.json(channelsCache.data);
  }
  try {
    const full = await createBufferClient(c.env.BUFFER_API_KEY).getChannels(orgId);
    const channels = full.map(ch => ({
      id: ch.id, name: ch.name, displayName: ch.displayName, service: ch.service, avatar: ch.avatar, isQueuePaused: ch.isQueuePaused,
    }));
    channelsCache = { data: channels, orgId, fetchedAt: now };
    await setConfig(c.env.DB, 'cached_channels', JSON.stringify(channels));
    await upsertChannels(c.env.DB, full, true).catch(() => {}); // channels table (needs migration 0001)
    return c.json(channels);
  } catch (err: any) {
    if (channelsCache.data && channelsCache.orgId === orgId) {
      c.header('X-Stale', '1');
      return c.json(channelsCache.data);
    }
    return c.json({ error: err.message }, 502);
  }
});

app.post('/api/buffer/delete-post', async c => {
  const { postId } = await readBody(c.req);
  if (!postId || typeof postId !== 'string') return c.json({ error: 'postId required' }, 400);
  await createBufferClient(c.env.BUFFER_API_KEY).deletePost(postId);
  // B-24: the draft goes back to the pool instead of staying "queued" forever.
  await c.env.DB.prepare("UPDATE drafts SET status = 'pending' WHERE buffer_post_id = ? AND status = 'queued'").bind(postId).run();
  return c.json({ success: true });
});

// B-12: queue numbers come from the stored last fill of the active channel, always numbers.
app.get('/api/stats', async c => {
  const db = c.env.DB;
  const maxQueue = clampInt(c.env.MAX_QUEUE_SIZE, 10, 1, 2000);
  const pendingDrafts = await countDrafts(db, 'pending');
  const dailyCronEnabled = (await getConfig(db, 'daily_cron_enabled', 'false')) === 'true';
  const orgId = await getConfig(db, 'organization_id');
  const channelId = await getConfig(db, 'active_channel_id');
  const ch = channelId ? await getChannel(db, channelId).catch(() => null) : null;
  const snap = parseJson<FillSnapshot | null>(ch?.last_fill_json ?? null, null);
  const max = ch?.max_queue ?? maxQueue;
  return c.json({
    queueSize: snap?.queue_size ?? '-',
    maxQueue: max,
    slotsAvailable: snap?.queue_size !== undefined && snap?.queue_size !== null ? Math.max(0, max - snap.queue_size) : '-',
    pendingDrafts,
    dailyCronEnabled,
    configured: !!(orgId && channelId),
  });
});

app.get('/api/recent-media', async c => {
  const channelId = (await getConfig(c.env.DB, 'active_channel_id')) || null;
  const rows = await getRecentMedia(c.env.DB, channelId, 3);
  const media: any[] = [];
  for (const row of rows) {
    const parsed = parseJson<any>(row.media, []);
    const list = typeof parsed === 'string' ? parseJson<any[]>(parsed, []) : parsed;
    if (Array.isArray(list) && list[0]?.url) media.push(list[0]);
  }
  return c.json(media);
});

app.get('/api/drafts/page', async c => {
  // B-1 (bound parameters) and B-10 (clamped numbers). "upcoming" now also shows overdue unsent drafts (B-2).
  const filter = c.req.query('filter') || 'upcoming';
  const result = await getDraftsPaginated(c.env.DB, {
    page: clampInt(c.req.query('page'), 1, 1, 100_000),
    limit: clampInt(c.req.query('limit'), 15, 1, 50),
    sort: c.req.query('sort') || 'schedule-asc',
    filter: filter === 'upcoming' ? 'pending' : filter,
    channelId: c.req.query('channel_id') || null,
  });
  return c.json(result);
});

app.get('/api/drafts', async c => {
  const status = c.req.query('status');
  return c.json(status ? await getDrafts(c.env.DB, status) : await getAllDrafts(c.env.DB));
});

app.post('/api/drafts', async c => {
  const db = c.env.DB;
  const body = await readBody(c.req);
  const text = validateText(body.text);
  const origin = new URL(c.req.url).origin;
  const channelId = (typeof body.channel_id === 'string' && body.channel_id) || (await getConfig(db, 'active_channel_id'));
  const ch = channelId ? await requireActiveChannel(db, channelId).catch(err => {
    if (err instanceof HttpError && err.code === 'channel_retired') throw err;
    return null; // before migration 0001 the table does not exist: accept as before
  }) : null;
  const id = await addDraft(db, text, channelId, normalizeTags(body.tags), JSON.stringify(validateMedia(body.media, origin)),
    normIso(body.scheduled_at), JSON.stringify(validateMetadata(body.platform_metadata)),
    { channelName: ch ? ch.label || ch.display_name || ch.name : null, channelService: ch?.service ?? null });
  await logActivity(db, 'New draft', `"${truncate(text, 40)}" saved`, { channelId, draftId: id });
  return c.json({ id, text: body.text });
});

app.put('/api/drafts/:id', async c => {
  const db = c.env.DB;
  const id = clampInt(c.req.param('id'), 0, 0, Number.MAX_SAFE_INTEGER);
  const draft = await getDraft(db, id);
  if (!draft) return c.json({ error: 'Draft not found' }, 404); // B-22
  if (draft.status === 'queued' || draft.status === 'sending') {
    return c.json({ error: 'This post is already in Buffer and cannot be edited here' }, 409);
  }
  const body = await readBody(c.req);
  const text = validateText(body.text);
  const origin = new URL(c.req.url).origin;
  const media = validateMedia(body.media, origin);
  const keep = new Set(media.map(m => m.url));
  const removed = mediaKeysOf(draft.media).filter(k => ![...keep].some(u => u.endsWith('/media/' + k)));
  // B-22: an omitted channel_id keeps the current channel instead of clearing it.
  const channelId = typeof body.channel_id === 'string' && body.channel_id ? body.channel_id : draft.channel_id;
  await updateDraft(db, id, text, normalizeTags(body.tags), JSON.stringify(media), normIso(body.scheduled_at),
    JSON.stringify(validateMetadata(body.platform_metadata)), channelId);
  await deleteUnreferenced(db, c.env.R2, removed);
  return c.json({ success: true });
});

app.post('/api/drafts/:id/retry', async c => {
  const db = c.env.DB;
  const id = clampInt(c.req.param('id'), 0, 0, Number.MAX_SAFE_INTEGER);
  const draft = await getDraft(db, id);
  if (!draft) return c.json({ error: 'Draft not found' }, 404);
  if (draft.status !== 'failed') return c.json({ error: 'Only failed drafts can be retried' }, 400);
  await updateDraftStatus(db, id, 'pending');
  // B-21: a past date would fail again; the post joins Buffer's queue instead.
  if (draft.scheduled_at && draft.scheduled_at <= new Date().toISOString()) {
    await db.prepare('UPDATE drafts SET scheduled_at = NULL WHERE id = ?').bind(id).run();
  }
  await logActivity(db, 'Retry', `Draft "${truncate(draft.text, 40)}" reset to pending`, { channelId: draft.channel_id, draftId: id });
  return c.json({ success: true });
});

app.delete('/api/drafts/:id', async c => {
  const db = c.env.DB;
  const id = clampInt(c.req.param('id'), 0, 0, Number.MAX_SAFE_INTEGER);
  const draft = await getDraft(db, id);
  if (!draft) return c.json({ success: true }); // B-33: nothing to delete, nothing logged
  // B-11: a post still waiting in Buffer is removed there first.
  if (draft.status === 'queued' && draft.buffer_post_id && (!draft.scheduled_at || draft.scheduled_at > new Date().toISOString())) {
    try {
      await createBufferClient(c.env.BUFFER_API_KEY).deletePost(draft.buffer_post_id);
    } catch { /* already sent or gone */ }
  }
  await deleteDraft(db, id);
  await deleteUnreferenced(db, c.env.R2, mediaKeysOf(draft.media)); // after the row is gone (B-11, B-3d)
  await logActivity(db, 'Deleted', `Draft "${truncate(draft.text, 40)}" removed`, { channelId: draft.channel_id, draftId: id });
  return c.json({ success: true });
});

// B-2: Clear Archive deletes only posts Buffer already has (published, or queued with a past date), never unsent drafts.
app.post('/api/drafts/clear-archive', async c => {
  const db = c.env.DB;
  const channelId = c.req.query('channel_id') || null;
  const cutoff = new Date(Date.now() - 3600_000).toISOString();
  const where = `${ARCHIVE_SQL}${channelId ? ' AND channel_id = ?' : ''}`;
  const args = channelId ? [cutoff, channelId] : [cutoff];
  const { results: archived } = await db.prepare(`SELECT id, media FROM drafts WHERE ${where}`).bind(...args).all<{ id: number; media: string }>();
  if (archived.length > 0) await db.prepare(`DELETE FROM drafts WHERE ${where}`).bind(...args).run();
  await deleteUnreferenced(db, c.env.R2, archived.flatMap(d => mediaKeysOf(d.media)));
  await logActivity(db, 'Archive cleared', `Deleted ${archived.length} sent post(s) and their media`, { channelId });
  return c.json({ deleted: archived.length });
});

app.post('/api/upload', async c => {
  // B-6: refuse oversized bodies before reading them.
  const declared = Number(c.req.header('Content-Length') ?? NaN);
  if (Number.isFinite(declared) && declared > 101 * 1024 * 1024) return c.json({ error: 'File too large. Max: 100MB' }, 413);
  const formData = await c.req.formData();
  const file = formData.get('file') as File | null;
  if (!file || typeof file === 'string') return c.json({ error: 'No file provided' }, 400);
  const { ext, isVideo } = checkUpload(file.type, file.size);
  const key = newKey(ext);
  await c.env.R2.put(key, file.stream(), { httpMetadata: { contentType: file.type } });
  return c.json({ url: `${new URL(c.req.url).origin}/media/${key}`, type: isVideo ? 'video' : 'image', key });
});

app.get('/api/config', async c => {
  const config = await getAllConfig(c.env.DB);
  return c.json({
    organization_id: config.organization_id || null,
    active_channel_id: config.active_channel_id || null,
    daily_cron_enabled: config.daily_cron_enabled || 'false',
    max_queue_size: c.env.MAX_QUEUE_SIZE || '10',
  });
});

app.post('/api/config', async c => {
  const body = await readBody(c.req);
  const db = c.env.DB;
  // B-29: strings only; a new organisation drops the old one's channel list and default channel.
  for (const key of ['organization_id', 'active_channel_id', 'daily_cron_enabled']) {
    if (key in body && typeof body[key] !== 'string') return c.json({ error: `${key} must be text` }, 400);
  }
  if (typeof body.organization_id === 'string') {
    const old = await getConfig(db, 'organization_id');
    await setConfig(db, 'organization_id', body.organization_id);
    if (old && old !== body.organization_id && !('active_channel_id' in body)) {
      await db.prepare("DELETE FROM config WHERE key IN ('active_channel_id','cached_channels')").run();
    }
    channelsCache = { data: null, orgId: null, fetchedAt: 0 };
  }
  if (typeof body.active_channel_id === 'string') await setConfig(db, 'active_channel_id', body.active_channel_id);
  if (typeof body.daily_cron_enabled === 'string') {
    await setConfig(db, 'daily_cron_enabled', body.daily_cron_enabled === 'true' ? 'true' : 'false');
  }
  return c.json({ success: true });
});

app.post('/api/check-and-fill', async c => {
  const db = c.env.DB;
  const run = await runFill(db, createBufferClient(c.env.BUFFER_API_KEY), {
    maxQueueFallback: clampInt(c.env.MAX_QUEUE_SIZE, 10, 1, 2000),
  });
  return c.json(legacyResult(run, await getConfig(db, 'active_channel_id')));
});

app.get('/api/activity', async c => {
  return c.json(await getActivityLog(c.env.DB, clampInt(c.req.query('limit'), 50, 1, 500)));
});

// ---- Media (public; Range for iOS players, B-16) ----
app.on(['GET', 'HEAD'], '/media/uploads/:filename', c => serveMedia(c.env.R2, c.req.param('filename'), c.req.raw));

// ---- Cron ----
export async function scheduled(event: { cron: string; scheduledTime: number }, env: Bindings): Promise<void> {
  const cronEnabled = await getConfig(env.DB, 'daily_cron_enabled', 'false');
  if (cronEnabled !== 'true') return;
  // With an hourly trigger ("0 * * * *") the fill runs at the hour chosen in the app; a daily trigger runs as configured.
  if (event.cron === '0 * * * *') {
    const hour = clampInt(await getConfig(env.DB, 'cron_hour_utc'), 8, 0, 23);
    if (new Date(event.scheduledTime).getUTCHours() !== hour) return;
  }
  await runFill(env.DB, createBufferClient(env.BUFFER_API_KEY), { maxQueueFallback: clampInt(env.MAX_QUEUE_SIZE, 10, 1, 2000) });
}

export default {
  fetch: app.fetch,
  async scheduled(event: ScheduledController, env: Bindings, ctx: ExecutionContext) {
    ctx.waitUntil(scheduled({ cron: event.cron, scheduledTime: event.scheduledTime }, env));
  },
};
