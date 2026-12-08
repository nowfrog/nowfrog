/*
 * Web globals youtubei.js (react-native build) and Spotifrog's youtube.ts need, for a bare JavaScriptCore context.
 * Each is installed only if missing (in Node/vitest nothing changes). Native pieces come from `__native`, set up by
 * App/Music/YouTubeJS/JSHost.swift:
 *   log(text) · setTimeout(cb, ms) → id · clearTimeout(id) · randomBytes(n) → number[]
 *   fetch(requestJSON, cb(errorOrNull, metaJSON, bodyBase64)) → id · cancelFetch(id)
 */
import 'core-js/actual/url';
import 'core-js/actual/url-search-params';
import 'core-js/actual/structured-clone';
import 'core-js/actual/atob';
import 'core-js/actual/btoa';
import { ReadableStream } from 'web-streams-polyfill';
import { Event, EventTarget } from 'event-target-shim';

interface Native {
  log(s: string): void;
  setTimeout(cb: () => void, ms: number): number;
  clearTimeout(id: number): void;
  randomBytes(n: number): number[];
  fetch(req: string, cb: (err: string | null, meta: string | null, body: string | null) => void): number;
  cancelFetch(id: number): void;
}

const g = globalThis as Record<string, any>;
const native = g.__native as Native | undefined;
const def = (name: string, value: unknown) => {
  if (g[name] === undefined) g[name] = value;
};

// ---------- console, timers, microtasks ----------
if (native) {
  const out = (level: string) => (...a: unknown[]) =>
    native.log(`[${level}] ${a.map((x) => (typeof x === 'string' ? x : x instanceof Error ? `${x.name}: ${x.message}` : safeJSON(x))).join(' ')}`);
  def('console', { log: out('log'), info: out('info'), warn: out('warn'), error: out('error'), debug: out('debug') });
  def('setTimeout', (cb: (...a: unknown[]) => void, ms = 0, ...args: unknown[]) => native.setTimeout(() => cb(...args), Number(ms) || 0));
  def('clearTimeout', (id: number) => id !== undefined && native.clearTimeout(id));
  def('setInterval', (cb: () => void, ms = 0) => {
    const state = { id: 0 };
    const tick = () => { state.id = native.setTimeout(tick, ms); cb(); };
    state.id = native.setTimeout(tick, ms);
    return state;
  });
  def('clearInterval', (s: { id: number } | undefined) => s && native.clearTimeout(s.id));
}
def('queueMicrotask', (cb: () => void) => void Promise.resolve().then(cb));

function safeJSON(x: unknown): string {
  try { return JSON.stringify(x); } catch { return String(x); }
}

// ---------- crypto ----------
if (!g.crypto) g.crypto = {};
if (typeof g.crypto.getRandomValues !== 'function' && native) {
  g.crypto.getRandomValues = <T extends ArrayBufferView>(arr: T): T => {
    const bytes = new Uint8Array(arr.buffer, arr.byteOffset, arr.byteLength);
    const r = native.randomBytes(bytes.length);
    for (let i = 0; i < bytes.length; i++) bytes[i] = r[i] & 255;
    return arr;
  };
}
if (typeof g.crypto.randomUUID !== 'function' && typeof g.crypto.getRandomValues === 'function') {
  g.crypto.randomUUID = () => {
    const b: Uint8Array = g.crypto.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const h = Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
    return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
  };
}

// ---------- text ----------
export function utf8Encode(s: string): Uint8Array {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    let c = s.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1);
      if (d >= 0xdc00 && d <= 0xdfff) { c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00); i++; } else c = 0xfffd;
    } else if (c >= 0xd800 && c <= 0xdfff) c = 0xfffd;
    if (c < 0x80) out.push(c);
    else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
    else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
  }
  return new Uint8Array(out);
}

export function utf8Decode(b: Uint8Array): string {
  let s = '';
  const chunk: number[] = [];
  const flush = () => { s += String.fromCharCode(...chunk); chunk.length = 0; };
  for (let i = 0; i < b.length; ) {
    const c = b[i];
    let cp = 0xfffd, n = 1;
    if (c < 0x80) cp = c;
    else if (c >= 0xc2 && c < 0xe0 && (b[i + 1] & 0xc0) === 0x80) { cp = ((c & 31) << 6) | (b[i + 1] & 63); n = 2; }
    else if (c >= 0xe0 && c < 0xf0 && (b[i + 1] & 0xc0) === 0x80 && (b[i + 2] & 0xc0) === 0x80) {
      cp = ((c & 15) << 12) | ((b[i + 1] & 63) << 6) | (b[i + 2] & 63); n = 3;
      if (cp < 0x800 || (cp >= 0xd800 && cp <= 0xdfff)) cp = 0xfffd;
    } else if (c >= 0xf0 && c < 0xf5 && (b[i + 1] & 0xc0) === 0x80 && (b[i + 2] & 0xc0) === 0x80 && (b[i + 3] & 0xc0) === 0x80) {
      cp = ((c & 7) << 18) | ((b[i + 1] & 63) << 12) | ((b[i + 2] & 63) << 6) | (b[i + 3] & 63); n = 4;
      if (cp < 0x10000 || cp > 0x10ffff) cp = 0xfffd;
    }
    if (cp > 0xffff) { cp -= 0x10000; chunk.push(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023)); } else chunk.push(cp);
    if (chunk.length > 8000) flush();
    i += n;
  }
  flush();
  return s;
}

def('TextEncoder', class { readonly encoding = 'utf-8'; encode(s = '') { return utf8Encode(String(s)); } });
def('TextDecoder', class {
  readonly encoding = 'utf-8';
  decode(v?: ArrayBuffer | ArrayBufferView) {
    if (!v) return '';
    const b = v instanceof ArrayBuffer ? new Uint8Array(v) : new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
    return utf8Decode(b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf ? b.subarray(3) : b);
  }
});

// ---------- base64 for bytes ----------
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
export function bytesToBase64(b: Uint8Array): string {
  let s = '';
  for (let i = 0; i < b.length; i += 3) {
    const n = (b[i] << 16) | ((b[i + 1] ?? 0) << 8) | (b[i + 2] ?? 0);
    s += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + (i + 1 < b.length ? B64[(n >> 6) & 63] : '=') + (i + 2 < b.length ? B64[n & 63] : '=');
  }
  return s;
}
export function base64ToBytes(s: string): Uint8Array {
  const clean = s.replace(/[^A-Za-z0-9+/]/g, '');
  const out = new Uint8Array(Math.floor((clean.length * 3) / 4));
  let o = 0;
  for (let i = 0; i < clean.length; i += 4) {
    const n = (B64.indexOf(clean[i]) << 18) | (B64.indexOf(clean[i + 1]) << 12) | ((B64.indexOf(clean[i + 2]) & 63) << 6) | (B64.indexOf(clean[i + 3]) & 63);
    out[o++] = (n >> 16) & 255;
    if (i + 2 < clean.length) out[o++] = (n >> 8) & 255;
    if (i + 3 < clean.length) out[o++] = n & 255;
  }
  return out.subarray(0, o);
}

// ---------- events, streams, abort ----------
def('EventTarget', EventTarget);
def('Event', Event);
def('CustomEvent', class CustomEvent<T> extends (g.Event as typeof Event) {
  readonly detail: T | null;
  constructor(type: string, init?: { detail?: T }) { super(type); this.detail = init?.detail ?? null; }
});
def('ReadableStream', ReadableStream);

class AbortSignalShim extends (g.EventTarget as typeof EventTarget) {
  aborted = false;
  reason: unknown = undefined;
  onabort: ((e: Event) => void) | null = null;
  throwIfAborted() { if (this.aborted) throw this.reason; }
}
def('AbortSignal', AbortSignalShim);
def('AbortController', class {
  readonly signal = new AbortSignalShim();
  abort(reason?: unknown) {
    if (this.signal.aborted) return;
    const err = reason ?? Object.assign(new Error('This operation was aborted'), { name: 'AbortError' });
    this.signal.aborted = true;
    this.signal.reason = err;
    const e = new (g.Event as typeof Event)('abort');
    this.signal.onabort?.(e);
    this.signal.dispatchEvent(e);
  }
});

// ---------- fetch ----------
type HeaderInit = Headers | Record<string, string> | [string, string][] | undefined;

class HeadersShim {
  private map = new Map<string, [string, string[]]>();
  constructor(init?: HeaderInit | HeadersShim) {
    if (!init) return;
    if (init instanceof HeadersShim || (typeof (init as Headers).forEach === 'function' && !Array.isArray(init))) {
      (init as Headers).forEach((v, k) => this.append(k, v));
    } else if (Array.isArray(init)) init.forEach(([k, v]) => this.append(k, v));
    else Object.entries(init).forEach(([k, v]) => this.append(k, v));
  }
  append(k: string, v: string) {
    const key = k.toLowerCase();
    const e = this.map.get(key);
    if (e) e[1].push(String(v)); else this.map.set(key, [k, [String(v)]]);
  }
  set(k: string, v: string) { this.map.set(k.toLowerCase(), [k, [String(v)]]); }
  get(k: string) { const e = this.map.get(k.toLowerCase()); return e ? e[1].join(', ') : null; }
  has(k: string) { return this.map.has(k.toLowerCase()); }
  delete(k: string) { this.map.delete(k.toLowerCase()); }
  forEach(cb: (v: string, k: string, h: HeadersShim) => void) { for (const [k, [, v]] of this.map) cb(v.join(', '), k, this); }
  *entries(): IterableIterator<[string, string]> { for (const [k, [, v]] of this.map) yield [k, v.join(', ')]; }
  keys() { return this.map.keys(); }
  *values() { for (const [, [, v]] of this.map) yield v.join(', '); }
  getSetCookie() { return this.map.get('set-cookie')?.[1] ?? []; }
  [Symbol.iterator]() { return this.entries(); }
}

type BodyInit = string | ArrayBuffer | ArrayBufferView | URLSearchParams | null | undefined;

function bodyBytes(body: BodyInit): Uint8Array | null {
  if (body === null || body === undefined) return null;
  if (typeof body === 'string') return utf8Encode(body);
  if (body instanceof ArrayBuffer) return new Uint8Array(body);
  if (ArrayBuffer.isView(body)) return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  return utf8Encode(String(body));
}

class RequestShim {
  readonly url: string;
  readonly method: string;
  readonly headers: HeadersShim;
  readonly body: BodyInit;
  readonly signal: AbortSignalShim | undefined;
  readonly redirect: string;
  readonly credentials: string;
  constructor(input: string | URL | RequestShim, init: Partial<RequestShim> & { headers?: HeaderInit | HeadersShim } = {}) {
    const base = input instanceof RequestShim ? input : undefined;
    this.url = base ? base.url : String(input);
    this.method = (init.method ?? base?.method ?? 'GET').toUpperCase();
    this.headers = new HeadersShim(init.headers ?? base?.headers);
    this.body = init.body !== undefined ? init.body : base?.body;
    this.signal = init.signal ?? base?.signal;
    this.redirect = init.redirect ?? base?.redirect ?? 'follow';
    this.credentials = init.credentials ?? base?.credentials ?? 'same-origin';
  }
  clone() { return new RequestShim(this); }
}

class ResponseShim {
  readonly status: number;
  readonly statusText: string;
  readonly headers: HeadersShim;
  readonly url: string;
  readonly redirected = false;
  readonly type = 'basic';
  bodyUsed = false;
  private bytes: Uint8Array;
  private stream: ReadableStream<Uint8Array> | null = null;
  constructor(body?: BodyInit, init: { status?: number; statusText?: string; headers?: HeaderInit | HeadersShim; url?: string } = {}) {
    this.bytes = bodyBytes(body) ?? new Uint8Array(0);
    this.status = init.status ?? 200;
    this.statusText = init.statusText ?? '';
    this.headers = new HeadersShim(init.headers);
    this.url = init.url ?? '';
  }
  get ok() { return this.status >= 200 && this.status < 300; }
  get body(): ReadableStream<Uint8Array> {
    if (!this.stream) {
      const bytes = this.bytes;
      this.stream = new (g.ReadableStream as typeof ReadableStream<Uint8Array>)({
        start(c) { if (bytes.length) c.enqueue(bytes); c.close(); },
      });
    }
    return this.stream;
  }
  private take(): Uint8Array {
    if (this.bodyUsed) throw new TypeError('Body has already been consumed');
    this.bodyUsed = true;
    return this.bytes;
  }
  async arrayBuffer() { const b = this.take(); return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength); }
  async bytesArray() { return this.take(); }
  async text() { return utf8Decode(this.take()); }
  async json() { return JSON.parse(await this.text()); }
  clone() { return new ResponseShim(this.bytes, { status: this.status, statusText: this.statusText, headers: this.headers, url: this.url }); }
}

def('Headers', HeadersShim);
def('Request', RequestShim);
def('Response', ResponseShim);

if (g.fetch === undefined && native) {
  g.fetch = (input: string | URL | RequestShim, init?: Partial<RequestShim> & { headers?: HeaderInit | HeadersShim }) =>
    new Promise<ResponseShim>((resolve, reject) => {
      const req = new RequestShim(input, init ?? {});
      const signal = req.signal;
      if (signal?.aborted) return reject(signal.reason);
      const body = bodyBytes(req.body);
      const payload = JSON.stringify({
        url: req.url,
        method: req.method,
        headers: Array.from(req.headers.entries()),
        body: body ? bytesToBase64(body) : null,
        redirect: req.redirect,
      });
      let done = false;
      const id = native.fetch(payload, (err, meta, b64) => {
        if (done) return;
        done = true;
        if (err !== null) return reject(new TypeError(`fetch failed: ${err}`));
        const m = JSON.parse(meta!) as { status: number; statusText: string; url: string; headers: [string, string][] };
        resolve(new ResponseShim(base64ToBytes(b64 ?? ''), { status: m.status, statusText: m.statusText, headers: m.headers, url: m.url }));
      });
      signal?.addEventListener('abort', () => {
        if (done) return;
        done = true;
        native.cancelFetch(id);
        reject(signal.reason);
      });
    });
}
