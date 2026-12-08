// Small helpers shared by the routes, the filler and the auth layer.

export type Bindings = {
  DB: D1Database;
  R2: R2Bucket;
  BUFFER_API_KEY: string;
  APP_PASSWORD: string;
  MAX_QUEUE_SIZE: string;
  ASSETS?: Fetcher;
  /** Optional: HMAC key for the session cookie (B-2b). Without it the old cookie format is used. */
  SESSION_SECRET?: string;
  /** Optional: HMAC key for per-device tokens (B-2a). Without it /api/v2/auth/device returns the legacy token. */
  TOKEN_SECRET?: string;
};

export type Env = { Bindings: Bindings };

/** An error with an HTTP status, turned into `{error}` JSON by `app.onError`. */
export class HttpError extends Error {
  constructor(public status: number, message: string, public code?: string) {
    super(message);
  }
}

export function nowIso(): string {
  return new Date().toISOString();
}

/** One timestamp format everywhere (B-9): any parsable date becomes `YYYY-MM-DDTHH:MM:SS.sssZ`. */
export function normIso(value: unknown, field = 'scheduled_at'): string | null {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string') throw new HttpError(400, `${field} must be an ISO date string`);
  const d = new Date(value);
  if (isNaN(d.getTime())) throw new HttpError(400, `${field} is not a valid date: ${value.slice(0, 40)}`);
  return d.toISOString();
}

/** Integer query parameter clamped to [min, max] (B-10). */
export function clampInt(raw: string | undefined | null, fallback: number, min: number, max: number): number {
  const n = raw === undefined || raw === null || raw === '' ? NaN : Number(raw);
  if (!Number.isFinite(n)) return fallback;
  return Math.min(max, Math.max(min, Math.trunc(n)));
}

export function truncate(text: string, len: number): string {
  return text.length > len ? text.slice(0, len) + '...' : text;
}

export function hex(buf: ArrayBuffer): string {
  return Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, '0')).join('');
}

export async function sha256Hex(text: string): Promise<string> {
  return hex(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)));
}

export async function hmacHex(key: string, text: string): Promise<string> {
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode(key), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return hex(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(text)));
}

/** Compares two strings in time that depends only on their length (B-2a, B-3a). */
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  const n = Math.max(x.length, y.length);
  for (let i = 0; i < n; i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

/** Parses JSON text, returning `fallback` when it is not valid. */
export function parseJson<T>(text: string | null | undefined, fallback: T): T {
  if (text === null || text === undefined || text === '') return fallback;
  try {
    return JSON.parse(text) as T;
  } catch {
    return fallback;
  }
}

/** Reads a JSON request body; a malformed body is a 400, not a crash (B-3b). */
export async function readBody(req: { json(): Promise<unknown> }): Promise<Record<string, unknown>> {
  let body: unknown;
  try {
    body = await req.json();
  } catch {
    throw new HttpError(400, 'Body must be JSON');
  }
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'Body must be a JSON object');
  return body as Record<string, unknown>;
}
