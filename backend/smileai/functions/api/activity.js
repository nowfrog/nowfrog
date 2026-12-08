// nowfrog patch — activity events (nowfrog design §6b), new; the PWA ignores it.
// POST /api/activity {events: [{id, section, kind, itemId, title, at, value?}, …]} (≤ 500) → { ok, stored }
// GET  /api/activity?since=<ISO date> → { events: [...] } oldest first
// Each POST is one KV value `activity:<at of the first event>:<id of the first event>`: no read-modify-write,
// so two devices never overwrite each other (bug 13 does not apply).
import { json } from '../../lib/token.js';

const PREFIX = 'activity:';

function valid(e) {
  return e && typeof e.id === 'string' && e.id.length <= 64 && typeof e.kind === 'string' && e.kind.length <= 40
    && typeof e.itemId === 'string' && e.itemId.length <= 600 && typeof e.at === 'string' && !isNaN(Date.parse(e.at))
    && (e.title === undefined || typeof e.title === 'string');
}

export async function onRequestPost(context) {
  let body;
  try {
    body = await context.request.json();
  } catch {
    return json({ error: 'Bad request' }, 400);
  }
  const events = body && body.events;
  if (!Array.isArray(events) || events.length === 0 || events.length > 500 || !events.every(valid)) {
    return json({ error: 'Expected {events: [...]} with 1 to 500 valid events' }, 400);
  }
  const clean = events.map(e => ({
    id: e.id, section: 'smileai', kind: e.kind, itemId: e.itemId, title: (e.title || '').slice(0, 600),
    at: new Date(e.at).toISOString(), value: typeof e.value === 'number' ? e.value : (e.value == null ? null : Number(e.value)),
  }));
  const first = clean[0];
  await context.env.KV.put(`${PREFIX}${first.at}:${first.id}`, JSON.stringify(clean));
  return json({ ok: true, stored: clean.length });
}

export async function onRequestGet(context) {
  const url = new URL(context.request.url);
  const since = url.searchParams.get('since');
  const sinceMs = since ? Date.parse(since) : NaN;
  const { KV } = context.env;
  const keys = [];
  let cursor;
  do {
    const page = await KV.list({ prefix: PREFIX, cursor });
    keys.push(...page.keys.map(k => k.name));
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor && keys.length < 5000);
  const events = [];
  for (const k of keys.sort()) {
    const chunk = await KV.get(k, 'json');
    if (Array.isArray(chunk)) events.push(...chunk);
  }
  const out = events.filter(e => isNaN(sinceMs) || Date.parse(e.at) >= sinceMs).sort((a, b) => a.at.localeCompare(b.at));
  return json({ events: out });
}
