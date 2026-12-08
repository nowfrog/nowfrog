// node --test backend/smileai/test   (Node 20+, no dependencies)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { FakeKV, FakeR2, FakeRateLimiter, ctx } from './fakes.mjs';
import * as middleware from '../functions/_middleware.js';
import * as login from '../functions/api/login.js';
import * as ai from '../functions/api/ai.js';
import * as categorize from '../functions/api/categorize.js';
import * as del from '../functions/api/delete.js';
import * as upload from '../functions/api/upload.js';
import * as favorites from '../functions/api/favorites.js';
import * as activity from '../functions/api/activity.js';
import * as sync from '../functions/api/sync.js';
import * as media from '../functions/media/[[path]].js';
import { makeToken, sha256Hex } from '../lib/token.js';

const BASE = 'https://smile-ai.pages.dev';
const PW = 'test-password'; // secrets-ok
const env = (extra = {}) => ({ PASSWORD: PW, KV: new FakeKV(), R2: new FakeR2(), LOGIN_DELAY_MS: 0, ...extra });
const post = (path, body, headers = {}) => new Request(BASE + path, {
  method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body),
});

test('token is unchanged without TOKEN_SALT (existing devices stay logged in)', async () => {
  assert.equal(await makeToken('pw', {}), await sha256Hex('pw:smile-ai-secret'));
  assert.notEqual(await makeToken('pw', { TOKEN_SALT: 'rotated' }), await makeToken('pw', {}));
});

test('login: right password gives the token; attempts are reserved first and limited per IP (KV fallback)', async () => {
  const e = env();
  const attempt = (password, ip) => login.onRequestPost(ctx(post('/api/login', { password }, ip ? { 'CF-Connecting-IP': ip } : {}), e));
  let r = await attempt(PW);
  assert.equal(r.status, 200);
  assert.equal((await r.json()).token, await makeToken(PW, e));
  for (let i = 0; i < login.IP_LIMIT - 1; i++) assert.equal((await attempt('nope', '1.2.3.4')).status, 401);
  r = await attempt(PW, '1.2.3.4');
  assert.equal(r.status, 200, 'the 10th attempt still counts and passes');
  r = await attempt(PW, '1.2.3.4');
  assert.equal(r.status, 429, 'over the limit: refused before the password is looked at');
  assert.equal(r.headers.get('Retry-After'), '900');
  assert.equal((await attempt(PW, '5.6.7.8')).status, 200, 'other addresses are not affected');
  r = await login.onRequestPost(ctx(new Request(BASE + '/api/login', { method: 'POST', body: 'not json' }), e));
  assert.equal(r.status, 400);
});

test('login: a global limit across all IPs locks out a distributed guess (KV fallback)', async () => {
  const e = env();
  for (let i = 0; i < login.GLOBAL_LIMIT; i++) {
    const r = await login.onRequestPost(ctx(post('/api/login', { password: 'nope' }, { 'CF-Connecting-IP': '10.0.0.' + i }), e));
    assert.equal(r.status, 401);
  }
  const r = await login.onRequestPost(ctx(post('/api/login', { password: PW }, { 'CF-Connecting-IP': '10.9.9.9' }), e));
  assert.equal(r.status, 429, 'temporary lock for everyone');
});

test('login: with the rate-limit bindings a parallel burst cannot exceed the limit', async () => {
  const e = env({ LOGIN_LIMITER: new FakeRateLimiter(login.IP_LIMIT), LOGIN_LIMITER_GLOBAL: new FakeRateLimiter(login.GLOBAL_LIMIT) });
  const burst = await Promise.all(Array.from({ length: 25 }, () =>
    login.onRequestPost(ctx(post('/api/login', { password: 'nope' }, { 'CF-Connecting-IP': '1.2.3.4' }), e))));
  const statuses = burst.map(r => r.status);
  assert.equal(statuses.filter(s => s === 401).length, login.IP_LIMIT, 'exactly the limit got a password check');
  assert.equal(statuses.filter(s => s === 429).length, 25 - login.IP_LIMIT);
  // Global: 30 different IPs, one attempt each, then everybody waits.
  const e2 = env({ LOGIN_LIMITER: new FakeRateLimiter(login.IP_LIMIT), LOGIN_LIMITER_GLOBAL: new FakeRateLimiter(login.GLOBAL_LIMIT) });
  const spread = await Promise.all(Array.from({ length: 40 }, (_, i) =>
    login.onRequestPost(ctx(post('/api/login', { password: 'nope' }, { 'CF-Connecting-IP': '10.1.0.' + i }), e2))));
  assert.equal(spread.filter(r => r.status === 401).length, login.GLOBAL_LIMIT);
  assert.equal(e2.KV.puts.length, 0, 'KV is not used when the bindings exist');
});

test('middleware: bearer, query and cookie tokens; exact CORS origins', async () => {
  const e = env();
  const token = await makeToken(PW, e);
  const ok = async (headers, path = '/api/ai') => (await middleware.onRequest(ctx(new Request(BASE + path, { headers }), e))).status;
  assert.equal(await ok({ Authorization: 'Bearer ' + token }), 200);
  assert.equal(await ok({}, '/media/ai/a.jpg?token=' + token), 200);
  assert.equal(await ok({ Cookie: 'smile_token=' + token }), 200);
  assert.equal(await ok({ Authorization: 'Bearer wrong' }), 401);
  assert.equal(await ok({}), 401);
  assert.equal(await ok({}, '/index.html'), 200, 'static files stay public');
  assert.ok(middleware.isAllowedOrigin('https://smile-ai.pages.dev'));
  assert.ok(middleware.isAllowedOrigin('https://abc123.smile-ai.pages.dev'));
  assert.ok(middleware.isAllowedOrigin('http://localhost:3000'));
  assert.ok(!middleware.isAllowedOrigin('https://evil-smile-ai.pages.dev'), 'bug 28');
  assert.ok(!middleware.isAllowedOrigin('https://smile-ai.pages.dev.evil.com'));
  assert.ok(!middleware.isAllowedOrigin('http://localhost.evil.com'));
});

test('categorize keeps the prompt unless the key is sent; /api/ai returns it', async () => {
  const e = env();
  await e.R2.put('ai/a.jpg', new Uint8Array([1, 2]), { httpMetadata: { contentType: 'image/jpeg' } });
  let r = await categorize.onRequestPost(ctx(post('/api/categorize', { name: 'a.jpg', tag: 'landscape', model: 'Flux', prompt: ' calm lake ' }), e));
  assert.equal(r.status, 200);
  r = await categorize.onRequestPost(ctx(post('/api/categorize', { name: 'a.jpg', tag: 'portrait', model: null }), e)); // the PWA
  const list = await (await ai.onRequestGet(ctx(new Request(BASE + '/api/ai'), e))).json();
  assert.equal(list.items[0].prompt, 'calm lake');
  assert.equal(list.items[0].tag, 'portrait');
  await categorize.onRequestPost(ctx(post('/api/categorize', { name: 'a.jpg', tag: 'portrait', model: null, prompt: null }), e));
  const again = await (await ai.onRequestGet(ctx(new Request(BASE + '/api/ai'), e))).json();
  assert.equal(again.items[0].prompt, null);
  assert.equal(again.items[0].categorized, true);
});

test('favourites: set, list, cleared by deletes (AI delete and Shorts sync delete)', async () => {
  const e = env();
  await e.R2.put('ai/a.jpg', new Uint8Array([1]));
  await e.R2.put('tiky/s.mp4', new Uint8Array([1, 2]));
  const set = (key, favorite) => favorites.onRequestPost(ctx(post('/api/favorites', { key, favorite }), e));
  assert.equal((await set('ai/a.jpg', true)).status, 200);
  assert.equal((await set('tiky/s.mp4', true)).status, 200);
  assert.equal((await set('../x', true)).status, 400);
  assert.equal((await set('ai/a.jpg', 'yes')).status, 400);
  let keys = (await (await favorites.onRequestGet(ctx(new Request(BASE + '/api/favorites'), e))).json()).keys;
  assert.deepEqual(keys, ['ai/a.jpg', 'tiky/s.mp4']);
  assert.equal((await del.onRequestPost(ctx(post('/api/delete', { name: 'a.jpg' }), e))).status, 200);
  assert.equal((await sync.onRequestPost(ctx(post('/api/sync', { action: 'tiky-delete-files', names: ['s.mp4'] }), e))).status, 200);
  keys = (await (await favorites.onRequestGet(ctx(new Request(BASE + '/api/favorites'), e))).json()).keys;
  assert.deepEqual(keys, []);
  assert.deepEqual(await e.KV.get('tiky_deleted', 'json'), ['s.mp4'], 'the PC sync still hears about it');
  assert.deepEqual(await e.KV.get('ai_deleted', 'json'), ['a.jpg']);
});

test('upload: small raw bodies as before, large ones streamed after the checks', async () => {
  const e = env({ FASTSTART_MAX_BYTES: '8' });
  const raw = (name, bytes, folder = 'tiky') => new Request(`${BASE}/api/upload?folder=${folder}&name=${encodeURIComponent(name)}`, {
    method: 'POST', headers: { 'Content-Type': 'video/mp4', 'Content-Length': String(bytes.length) }, body: bytes, duplex: 'half',
  });
  let r = await upload.onRequestPost(ctx(raw('small.mp4', new Uint8Array([1, 2, 3])), e));
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { ok: true, key: 'tiky/small.mp4', name: 'small.mp4', size: 3 });
  assert.equal(e.R2.objects.get('tiky/small.mp4').streamed, false);
  const big = new Uint8Array(20).fill(7);
  r = await upload.onRequestPost(ctx(raw('big & bold+.mp4', big), e));
  assert.equal(r.status, 200);
  assert.equal(e.R2.objects.get('tiky/big & bold+.mp4').streamed, true);
  assert.equal(e.R2.objects.get('tiky/big & bold+.mp4').bytes.length, 20);
  assert.equal(await e.KV.get('storage_bytes'), '23');
  r = await upload.onRequestPost(ctx(raw('big & bold+.mp4', big), e));
  assert.equal(r.status, 409);
  const full = env({ FASTSTART_MAX_BYTES: '8', MAX_STORAGE_BYTES: '10' });
  r = await upload.onRequestPost(ctx(raw('huge.mp4', big), full));
  assert.equal(r.status, 413);
  assert.equal(full.R2.objects.size, 0);
  r = await upload.onRequestPost(ctx(raw('a<b>.jpg', new Uint8Array([1]), 'ai'), e));
  assert.equal((await r.json()).key, 'ai/a_b_.jpg');
});

test('activity: stored per POST, read back in order', async () => {
  const e = env();
  const ev = (id, at) => ({ id, section: 'smileai', kind: 'watched', itemId: 'tiky/s.mp4', title: 's.mp4', at, value: 12 });
  let r = await activity.onRequestPost(ctx(post('/api/activity', { events: [ev('b', '2026-12-02T10:00:00Z')] }), e));
  assert.equal(r.status, 200);
  r = await activity.onRequestPost(ctx(post('/api/activity', { events: [ev('a', '2026-12-01T10:00:00Z')] }), e));
  assert.equal(r.status, 200);
  assert.equal((await activity.onRequestPost(ctx(post('/api/activity', { events: [{ id: 1 }] }), e))).status, 400);
  const all = (await (await activity.onRequestGet(ctx(new Request(BASE + '/api/activity'), e))).json()).events;
  assert.deepEqual(all.map(x => x.id), ['a', 'b']);
  const since = (await (await activity.onRequestGet(ctx(new Request(BASE + '/api/activity?since=2026-12-02T00:00:00Z'), e))).json()).events;
  assert.deepEqual(since.map(x => x.id), ['b']);
});

test('media: private caching, bad escapes are 400, names with # work', async () => {
  const e = env();
  await e.R2.put('ai/my #1.jpg', new Uint8Array([1, 2, 3]), { httpMetadata: { contentType: 'image/jpeg' } });
  let r = await media.onRequestGet(ctx(new Request(BASE + '/media/ai/my%20%231.jpg'), e));
  assert.equal(r.status, 200);
  assert.equal(r.headers.get('Cache-Control'), 'private, max-age=86400, immutable');
  r = await media.onRequestGet(ctx(new Request(BASE + '/media/ai/50%.jpg'), e));
  assert.equal(r.status, 400);
});
