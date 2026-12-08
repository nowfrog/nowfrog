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
import * as mediaUrls from '../functions/api/media-urls.js';
import { MAX_TTL_SECONDS } from '../lib/media-url.js';
import { makeToken, sha256Hex } from '../lib/token.js';

const BASE = 'https://smile-ai.pages.dev';
const PW = 'test-password'; // secrets-ok
const SALT = 'test-salt'; // secrets-ok
const env = (extra = {}) => ({ PASSWORD: PW, TOKEN_SALT: SALT, KV: new FakeKV(), R2: new FakeR2(), LOGIN_DELAY_MS: 0, ...extra });
const post = (path, body, headers = {}) => new Request(BASE + path, {
  method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body),
});

test('TOKEN_SALT is required: without it nothing protected is served and login refuses', async () => {
  assert.equal(await makeToken('pw', { TOKEN_SALT: 's' }), await sha256Hex('pw:s'));
  assert.notEqual(await makeToken('pw', { TOKEN_SALT: 'rotated' }), await makeToken('pw', { TOKEN_SALT: 's' }));
  await assert.rejects(makeToken('pw', {}));
  const e = env({ TOKEN_SALT: undefined });
  const oldToken = await sha256Hex(PW + ':smile-ai-secret'); // the pre-patch default salt
  for (const path of ['/api/ai', '/media/ai/a.jpg']) {
    const r = await middleware.onRequest(ctx(new Request(BASE + path, { headers: { Authorization: 'Bearer ' + oldToken } }), e));
    assert.equal(r.status, 500, path);
    assert.equal((await r.json()).error, 'Server not configured');
  }
  assert.equal((await login.onRequestPost(ctx(post('/api/login', { password: PW }), e))).status, 500);
  assert.equal((await middleware.onRequest(ctx(new Request(BASE + '/index.html'), e))).status, 200, 'static files still served');
});

const loginReq = (password, ip, headers = {}) =>
  post('/api/login', { password }, { ...(ip ? { 'CF-Connecting-IP': ip } : {}), ...headers });

test('login: right password gives the token; wrong ones lock the IP after 10 failures', async () => {
  const e = env();
  let r = await login.onRequestPost(ctx(loginReq(PW), e));
  assert.equal(r.status, 200);
  assert.equal((await r.json()).token, await makeToken(PW, e));
  for (let i = 0; i < login.IP_FAILURES; i++) assert.equal((await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e))).status, 401);
  r = await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4'), e));
  assert.equal(r.status, 429, 'refused before the password is looked at');
  assert.equal(r.headers.get('Retry-After'), '900');
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '5.6.7.8'), e))).status, 200, 'other addresses are not affected');
  r = await login.onRequestPost(ctx(new Request(BASE + '/api/login', { method: 'POST', body: 'not json' }), e));
  assert.equal(r.status, 400);
});

test('login: refused attempts change no counter and do not use the global budget', async () => {
  const e = env();
  for (let i = 0; i < login.IP_FAILURES; i++) await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e));
  const putsBefore = e.KV.puts.length;
  for (let i = 0; i < 5; i++) assert.equal((await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e))).status, 429);
  assert.equal(e.KV.puts.length, putsBefore, 'nothing written for refused requests');
  const bucket = login.bucketOf(Date.now());
  assert.equal(await e.KV.get(`login_fail:global:${bucket}`), String(login.IP_FAILURES));
});

test('login: the global counter never blocks a correct password, it only slows failures', async () => {
  const e = env({ GLOBAL_DELAY_MS: 0 });
  for (let i = 0; i < login.GLOBAL_FAILURES + 5; i++) {
    assert.equal((await login.onRequestPost(ctx(loginReq('nope', '10.0.0.' + i), e))).status, 401);
  }
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '10.9.9.9'), e))).status, 200);
});

test('login: a known device (valid token) bypasses the IP lock', async () => {
  const e = env();
  for (let i = 0; i < login.IP_FAILURES; i++) await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e));
  const token = await makeToken(PW, e);
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4', { Cookie: 'smile_token=' + token }), e))).status, 200);
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4', { Authorization: 'Bearer ' + token }), e))).status, 200);
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4', { Cookie: 'smile_token=forged' }), e))).status, 429);
});

test('login: fixed 15-minute windows (writes never extend them)', async () => {
  let t = 1_800_000_000_000 - (1_800_000_000_000 % (login.WINDOW_SECONDS * 1000)); // start of a bucket
  const e = env({ NOW: () => t });
  const bucket = login.bucketOf(t);
  for (let i = 0; i < login.IP_FAILURES - 1; i++) await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e));
  t += (login.WINDOW_SECONDS - 1) * 1000; // last second of the same bucket
  await login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e));
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4'), e))).status, 429);
  const expiries = new Set(e.KV.puts.filter(p => p.key === `login_fail:ip:1.2.3.4:${bucket}`).map(p => p.opts.expiration));
  assert.deepEqual([...expiries], [(bucket + 1) * login.WINDOW_SECONDS + 60], 'one absolute expiry for the whole bucket');
  t += 1000; // next bucket
  assert.equal((await login.onRequestPost(ctx(loginReq(PW, '1.2.3.4'), e))).status, 200);
});

test('login: with the rate-limit binding a parallel burst gets at most 2 password checks per minute', async () => {
  const e = env({ LOGIN_LIMITER: new FakeRateLimiter(login.IP_PER_MINUTE) });
  const burst = await Promise.all(Array.from({ length: 25 }, () => login.onRequestPost(ctx(loginReq('nope', '1.2.3.4'), e))));
  assert.equal(burst.filter(r => r.status === 401).length, login.IP_PER_MINUTE);
  assert.equal(burst.filter(r => r.status === 429).length, 25 - login.IP_PER_MINUTE);
  const bucket = login.bucketOf(Date.now());
  assert.ok(Number(await e.KV.get(`login_fail:ip:1.2.3.4:${bucket}`)) >= 1, 'the 15-minute KV window is kept alongside');
});

test('middleware: header or cookie token only; a token in the URL is refused; exact CORS origins', async () => {
  const e = env();
  const token = await makeToken(PW, e);
  const ok = async (headers, path = '/api/ai') => (await middleware.onRequest(ctx(new Request(BASE + path, { headers }), e))).status;
  assert.equal(await ok({ Authorization: 'Bearer ' + token }), 200);
  assert.equal(await ok({ Cookie: 'smile_token=' + token }), 200);
  assert.equal(await ok({ Authorization: 'Bearer ' + token }, '/media/ai/a.jpg'), 200);
  assert.equal(await ok({}, '/api/ai?token=' + token), 401, 'query token refused on /api'); // secrets-ok
  assert.equal(await ok({}, '/media/ai/a.jpg?token=' + token), 401, 'and on /media'); // secrets-ok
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

test('signed media URLs: accepted until they expire, only for GET of their own path', async () => {
  let t = 1_800_000_000_000;
  const e = env({ NOW: () => t });
  const token = await makeToken(PW, e);
  const r = await mediaUrls.onRequestPost(ctx(post('/api/media-urls', { keys: ['ai/a b#1.jpg', 'tiky/v.mp4', 'ai/../x', 'other/k', 42] }), e));
  assert.equal(r.status, 200);
  const { urls, exp } = await r.json();
  assert.deepEqual(Object.keys(urls).sort(), ['ai/a b#1.jpg', 'tiky/v.mp4'], 'only ai/ and tiky/ keys are signed');
  assert.ok(exp * 1000 - t <= MAX_TTL_SECONDS * 1000 && exp * 1000 - t >= 300_000, 'between 5 and 10 minutes');
  assert.ok(!urls['ai/a b#1.jpg'].includes(token), 'the token is never in the URL');
  assert.match(urls['ai/a b#1.jpg'], /^\/media\/ai\/a%20b%231\.jpg\?exp=\d+&sig=[0-9a-f]{64}$/);
  const status = async (u, method = 'GET') => (await middleware.onRequest(ctx(new Request(BASE + u, { method }), e))).status;
  const signed = urls['ai/a b#1.jpg'];
  assert.equal(await status(signed), 200);
  assert.equal(await status(signed + '&e=etag1'), 200, 'cache-busting parameters are fine');
  assert.equal(await status(signed.replace('a%20b%231.jpg', 'other.jpg')), 401, 'only for its own path');
  assert.equal(await status(urls['tiky/v.mp4'].replace('/media/tiky/v.mp4', '/media/ai/a%20b%231.jpg')), 401);
  assert.equal(await status(signed.replace('/media/', '/api/')), 401, 'never for /api');
  assert.equal(await status(signed, 'POST'), 401, 'GET only');
  const far = Math.floor(t / 1000) + 3600;
  assert.equal(await status(signed.replace(/exp=\d+/, 'exp=' + far)), 401, 'the expiry is signed');
  t = exp * 1000;
  assert.equal(await status(signed), 200, 'valid up to its expiry');
  t = exp * 1000 + 1000;
  assert.equal(await status(signed), 401, 'expired');
  assert.equal((await mediaUrls.onRequestPost(ctx(post('/api/media-urls', { keys: 'ai/a.jpg' }), e))).status, 400);
  const noAuth = await middleware.onRequest(ctx(post('/api/media-urls', { keys: ['ai/a.jpg'] }), e));
  assert.equal(noAuth.status, 401, 'signing needs the token');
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
