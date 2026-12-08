// In-memory KV and R2 with the subset of the Workers API the functions use.
export class FakeKV {
  constructor(init = {}) { this.map = new Map(Object.entries(init)); this.puts = []; }
  async get(key, type) {
    if (!this.map.has(key)) return null;
    const v = this.map.get(key);
    return type === 'json' ? JSON.parse(v) : v;
  }
  async put(key, value, opts) { this.map.set(key, String(value)); this.puts.push({ key, opts }); }
  async delete(key) { this.map.delete(key); }
  async list({ prefix = '', cursor } = {}) {
    const keys = [...this.map.keys()].filter(k => k.startsWith(prefix)).sort().map(name => ({ name }));
    return { keys, list_complete: true, cursor: undefined };
  }
}

export class FakeR2 {
  constructor() { this.objects = new Map(); }
  async head(key) {
    const o = this.objects.get(key);
    return o ? { key, size: o.bytes.length, etag: o.etag, uploaded: o.uploaded, httpMetadata: o.httpMetadata } : null;
  }
  async put(key, value, opts = {}) {
    let bytes;
    if (value instanceof ArrayBuffer) bytes = new Uint8Array(value);
    else if (ArrayBuffer.isView(value)) bytes = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    else if (value && typeof value.getReader === 'function') bytes = new Uint8Array(await new Response(value).arrayBuffer());
    else bytes = new TextEncoder().encode(String(value));
    this.objects.set(key, { bytes, etag: 'etag-' + key.length + '-' + bytes.length, uploaded: new Date('2026-12-01T10:00:00.123Z'), httpMetadata: opts.httpMetadata, streamed: !(value instanceof ArrayBuffer) && !ArrayBuffer.isView(value) });
  }
  async delete(key) { this.objects.delete(key); }
  async get(key) {
    const o = this.objects.get(key);
    return o ? { ...(await this.head(key)), body: new Blob([o.bytes]).stream() } : null;
  }
  async list({ prefix = '' } = {}) {
    const objects = [];
    for (const [key, o] of [...this.objects.entries()].sort()) {
      if (key.startsWith(prefix)) objects.push({ key, size: o.bytes.length, etag: o.etag, uploaded: o.uploaded });
    }
    return { objects, truncated: false };
  }
}

export function ctx(request, env, next = async () => new Response('next')) {
  return { request, env, next, params: {} };
}

/** The Workers Rate Limiting binding: atomic counter per key, `limit` calls per period. */
export class FakeRateLimiter {
  constructor(limit) { this.max = limit; this.counts = new Map(); }
  async limit({ key }) {
    const n = (this.counts.get(key) || 0) + 1; // synchronous increment: atomic like the real binding
    this.counts.set(key, n);
    return { success: n <= this.max };
  }
}
