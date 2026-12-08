// Optional live check (network): the bundle in an empty context, native fetch backed by Node's fetch (like URLSession).
// node test/live.mjs (not --jitless: Node's own fetch needs WebAssembly; the bundle context stays empty) [bundle]
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const timers = new Map(); const aborts = new Map(); let n = 1;
const native = {
  log: (s) => console.log('  js:', s.slice(0, 200)),
  setTimeout: (cb, ms) => { const id = n++; timers.set(id, setTimeout(cb, ms)); return id; },
  clearTimeout: (id) => clearTimeout(timers.get(id)),
  randomBytes: (k) => Array.from(crypto.getRandomValues(new Uint8Array(k))),
  fetch: (req, cb) => {
    const id = n++; const r = JSON.parse(req); const ac = new AbortController(); aborts.set(id, ac);
    fetch(r.url, { method: r.method, headers: r.headers, body: r.body ? Buffer.from(r.body, 'base64') : undefined, redirect: r.redirect, signal: ac.signal })
      .then(async (res) => cb(null, JSON.stringify({ status: res.status, statusText: res.statusText, url: res.url, headers: [...res.headers] }),
        Buffer.from(await res.arrayBuffer()).toString('base64')))
      .catch((e) => { console.log("  native fetch error:", r.method, r.url.slice(0, 80), String(e.cause ?? e)); cb(String(e), null, null); });
    return id;
  },
  cancelFetch: (id) => aborts.get(id)?.abort(),
};
const ctx = vm.createContext({ __native: native });
vm.runInContext(readFileSync(process.argv[2] ?? '../../App/Music/YouTubeJS/youtube.bundle.js', 'utf8'), ctx);
const call = (m, a) => new Promise((res, rej) => ctx.yt.call(m, JSON.stringify(a), (e, r) => (e ? rej(new Error(e)) : res(JSON.parse(r)))));
const t0 = Date.now();
await new Promise((res, rej) => ctx.yt.init(JSON.stringify({ clients: ['VISIONOS', 'IOS', 'YTMUSIC'] }), (e) => (e ? rej(new Error(e)) : res())));
console.log(`init ${Date.now() - t0} ms`);
const songs = await call('searchSongs', ['Calcutta Paracetamolo', 3]);
console.log('search:', songs.map((s) => `${s.title} — ${s.artists.join(', ')} (${s.durationSec}s)`));
const s = await call('getStream', [songs[0].id]);
console.log('stream:', s.itag, s.mimeType, s.bitrate, 'expires', s.expiresAt, new URL(s.url).host);
const head = await fetch(s.url, { headers: { Range: 'bytes=0-1' } });
console.log('range probe:', head.status);
