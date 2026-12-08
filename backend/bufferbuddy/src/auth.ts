// Login, session cookie and API tokens.
// - Passwords and tokens are compared in constant time (B-2a, B-3a).
// - Failed logins are throttled per IP in D1 (B-3a): 10 failures per 15 minutes.
// - With SESSION_SECRET set, the cookie is an HMAC under that secret, not a hash of the password (B-2b).
// - With TOKEN_SECRET set, each device gets its own revocable token (B-2a). The legacy shared token keeps working
//   so the PWA and existing logins are not broken.

import { Bindings, hmacHex, HttpError, nowIso, safeEqual, sha256Hex } from './util';

export const SESSION_DAYS = 30;
const MAX_FAILURES = 10;
const WINDOW_MS = 15 * 60_000;

/** The first version's token: SHA-256(password:BufferKey). Still accepted. */
export async function legacyToken(env: Bindings): Promise<string> {
  return sha256Hex(env.APP_PASSWORD + ':' + env.BUFFER_API_KEY);
}

function clientIp(headers: Headers): string {
  return headers.get('CF-Connecting-IP') || headers.get('X-Forwarded-For')?.split(',')[0].trim() || 'unknown';
}

async function tableExists(db: D1Database, name: string): Promise<boolean> {
  try {
    const row = await db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?").bind(name).first();
    return !!row;
  } catch {
    return false;
  }
}

/** Checks the password with throttling. Throws 429 when the IP failed too often, 401 on a wrong password. */
export async function checkPassword(env: Bindings, headers: Headers, password: unknown): Promise<void> {
  const db = env.DB;
  const ip = clientIp(headers);
  const throttled = await tableExists(db, 'login_attempts');
  if (throttled) {
    const row = await db.prepare('SELECT failures, window_start FROM login_attempts WHERE ip = ?').bind(ip)
      .first<{ failures: number; window_start: string }>();
    if (row && Date.now() - Date.parse(row.window_start) < WINDOW_MS && row.failures >= MAX_FAILURES) {
      throw new HttpError(429, 'Too many wrong passwords. Try again in 15 minutes.');
    }
  }
  const ok = typeof password === 'string' && password.length > 0 && safeEqual(password, env.APP_PASSWORD);
  if (ok) {
    if (throttled) await db.prepare('DELETE FROM login_attempts WHERE ip = ?').bind(ip).run();
    return;
  }
  if (throttled) {
    const now = nowIso();
    const resetBefore = new Date(Date.now() - WINDOW_MS).toISOString();
    await db.prepare(
      `INSERT INTO login_attempts (ip, failures, window_start) VALUES (?, 1, ?)
       ON CONFLICT(ip) DO UPDATE SET
         failures = CASE WHEN login_attempts.window_start < ? THEN 1 ELSE login_attempts.failures + 1 END,
         window_start = CASE WHEN login_attempts.window_start < ? THEN excluded.window_start ELSE login_attempts.window_start END`
    ).bind(ip, now, resetBefore, resetBefore).run();
  }
  await new Promise(r => setTimeout(r, 1000));
  throw new HttpError(401, 'Wrong password');
}

// ---- Session cookie (opens the PWA shell) ----

async function signSession(env: Bindings, expiry: number): Promise<string> {
  if (env.SESSION_SECRET) return hmacHex(env.SESSION_SECRET, `bbsession:${expiry}`);
  return sha256Hex(`bbsession:${expiry}:${env.APP_PASSWORD}`);
}

export async function createSession(env: Bindings): Promise<{ value: string; maxAge: number }> {
  const maxAge = SESSION_DAYS * 24 * 60 * 60;
  const expiry = Math.floor(Date.now() / 1000) + maxAge;
  return { value: `${expiry}.${await signSession(env, expiry)}`, maxAge };
}

export async function verifySession(env: Bindings, cookie: string): Promise<boolean> {
  const dot = cookie.indexOf('.');
  if (dot === -1) return false;
  const expiry = parseInt(cookie.slice(0, dot));
  const sig = cookie.slice(dot + 1);
  if (isNaN(expiry) || Date.now() / 1000 > expiry) return false;
  return safeEqual(sig, await signSession(env, expiry));
}

export function sessionCookie(value: string, maxAge: number): string {
  return `bb_session=${value}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAge}`;
}

// ---- Bearer tokens ----

const DEVICE_PREFIX = 'bbd1.';

/** `bbd1.<deviceId>.<hmac>`: one per device, revocable in D1. */
export async function issueDeviceToken(env: Bindings, deviceName: string): Promise<{ token: string; device_id: string | null }> {
  if (!env.TOKEN_SECRET || !(await tableExists(env.DB, 'devices'))) {
    return { token: await legacyToken(env), device_id: null };
  }
  const id = crypto.randomUUID();
  await env.DB.prepare('INSERT INTO devices (id, name, created_at, last_seen_at) VALUES (?, ?, ?, ?)')
    .bind(id, deviceName.slice(0, 80), nowIso(), nowIso()).run();
  return { token: `${DEVICE_PREFIX}${id}.${await hmacHex(env.TOKEN_SECRET, `device:${id}`)}`, device_id: id };
}

export interface TokenCheck {
  ok: boolean;
  deviceId?: string;
  reason?: string;
}

export async function verifyBearer(env: Bindings, token: string): Promise<TokenCheck> {
  if (token.startsWith(DEVICE_PREFIX)) {
    if (!env.TOKEN_SECRET) return { ok: false, reason: 'Invalid token' };
    const rest = token.slice(DEVICE_PREFIX.length);
    const dot = rest.lastIndexOf('.');
    if (dot <= 0) return { ok: false, reason: 'Invalid token' };
    const id = rest.slice(0, dot);
    const sig = rest.slice(dot + 1);
    if (!safeEqual(sig, await hmacHex(env.TOKEN_SECRET, `device:${id}`))) return { ok: false, reason: 'Invalid token' };
    const row = await env.DB.prepare('SELECT revoked_at, last_seen_at FROM devices WHERE id = ?').bind(id)
      .first<{ revoked_at: string | null; last_seen_at: string | null }>();
    if (!row || row.revoked_at) return { ok: false, reason: 'This device was logged out' };
    // Touch at most once an hour to keep writes low.
    if (!row.last_seen_at || Date.now() - Date.parse(row.last_seen_at) > 3600_000) {
      await env.DB.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').bind(nowIso(), id).run();
    }
    return { ok: true, deviceId: id };
  }
  return safeEqual(token, await legacyToken(env)) ? { ok: true } : { ok: false, reason: 'Invalid token' };
}

export async function listDevices(db: D1Database) {
  const { results } = await db.prepare('SELECT id, name, created_at, last_seen_at, revoked_at FROM devices ORDER BY created_at DESC').all();
  return results;
}

export async function revokeDevice(db: D1Database, id: string): Promise<boolean> {
  const r = await db.prepare('UPDATE devices SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL').bind(nowIso(), id).run();
  return (r.meta.changes ?? 0) > 0;
}

/** True when the caller wants JSON errors instead of the HTML login page (native clients, B-14). */
export function wantsJson(headers: Headers): boolean {
  return (headers.get('Accept') || '').includes('application/json') || !!headers.get('X-Client');
}
