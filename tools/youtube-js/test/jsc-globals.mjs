// Loads the bundle in an empty V8 context (only ECMAScript built-ins, like a bare JSContext) with a fake __native,
// then exercises every polyfill youtubei.js relies on. Run with: node --jitless test/jsc-globals.mjs <bundle>
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const bundlePath = process.argv[2] ?? '../../App/Music/YouTubeJS/youtube.bundle.js';
const logs = [];
const fetches = new Map();
let nextId = 1;
const native = {
  log: (s) => logs.push(s),
  setTimeout: (cb, ms) => { const id = nextId++; const t = setTimeout(cb, ms); fetches.set(`t${id}`, t); return id; },
  clearTimeout: (id) => clearTimeout(fetches.get(`t${id}`)),
  randomBytes: (n) => Array.from({ length: n }, () => Math.floor(Math.random() * 256)),
  fetch: (req, cb) => {
    const id = nextId++;
    const r = JSON.parse(req);
    if (r.url.includes('/hang')) { fetches.set(id, cb); return id; }
    const body = Buffer.from(JSON.stringify({ echo: r.method, h: r.headers, b: r.body && Buffer.from(r.body, 'base64').toString() })).toString('base64');
    setTimeout(() => cb(null, JSON.stringify({ status: 206, statusText: 'Partial', url: r.url, headers: [['content-type', 'application/json']] }), body), 1);
    return id;
  },
  cancelFetch: (id) => fetches.delete(id),
};
const ctx = vm.createContext({ __native: native });
vm.runInContext(readFileSync(bundlePath, 'utf8'), ctx, { filename: 'youtube.bundle.js' });

const run = (code) => vm.runInContext(`(async () => { ${code} })()`, ctx);
assert.equal(await run(`return typeof yt.init + typeof yt.call`), 'functionfunction');
for (const name of ['URL', 'URLSearchParams', 'TextEncoder', 'TextDecoder', 'atob', 'btoa', 'structuredClone', 'fetch', 'Headers',
  'Request', 'Response', 'ReadableStream', 'EventTarget', 'Event', 'CustomEvent', 'AbortController', 'setTimeout', 'clearTimeout', 'console']) {
  assert.notEqual(await run(`return typeof ${name}`), 'undefined', `${name} missing`);
}
assert.equal(await run(`const u = new URL('https://music.youtube.com/youtubei/v1/search?a=1'); u.searchParams.set('alt','json'); return u.toString()`),
  'https://music.youtube.com/youtubei/v1/search?a=1&alt=json');
assert.equal(await run(`return new TextDecoder().decode(new TextEncoder().encode('città 🎵 ok'))`), 'città 🎵 ok');
assert.match(await run(`return crypto.randomUUID()`), /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
assert.equal(await run(`return btoa(atob('aGk='))`), 'aGk=');
assert.deepEqual(JSON.parse(await run(`return JSON.stringify(structuredClone({a:[1,{b:2}]}))`)), { a: [1, { b: 2 }] });
assert.equal(await run(`return await new Promise(r => { const out = []; setTimeout(() => { out.push(2); r(out.join()) }, 5); out.push(1); })`), '1,2');
const echo = JSON.parse(await run(`
  const req = new Request(new URL('https://x/y'), { method: 'post', headers: { 'Content-Type': 'application/json' }, body: '{"q":"è"}' });
  const res = await fetch(req, { headers: new Headers([['Range', 'bytes=0-1']]) });
  if (!res.ok || res.status !== 206 || res.headers.get('Content-Type') !== 'application/json') throw new Error('meta');
  const reader = res.clone().body.getReader(); const first = await reader.read(); if (!first.value || first.value.length === 0) throw new Error('stream');
  return JSON.stringify(await res.json());`));
assert.deepEqual(echo, { echo: 'POST', h: [['range', 'bytes=0-1']], b: '{"q":"è"}' });
assert.equal(await run(`
  const c = new AbortController(); const p = fetch('https://x/hang', { signal: c.signal });
  setTimeout(() => c.abort(), 2);
  try { await p; return 'resolved'; } catch (e) { return e.name; }`), 'AbortError');
assert.equal(await run(`const e = new CustomEvent('x', { detail: 5 }); const t = new EventTarget(); let got; t.addEventListener('x', (ev) => got = ev.detail); t.dispatchEvent(e); return got`), 5);
console.log(`jsc-globals: ok (${logs.length} log lines)`);
