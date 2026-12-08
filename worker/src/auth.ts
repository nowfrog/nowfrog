export const ITERATIONS = 100_000;
const TOKEN_DAYS = 90;
const MAX_FAILURES = 10;
const WINDOW_MS = 15 * 60_000;

export interface AuthEnv {
  NOWFROG_PASSWORD_HASH: string;
  NOWFROG_TOKEN_SECRET: string;
}

const enc = new TextEncoder();

/** Signing key for tokens: tied to the password hash, so changing the password revokes every token. */
export function tokenKey(env: AuthEnv): string {
  return `${env.NOWFROG_TOKEN_SECRET}|${env.NOWFROG_PASSWORD_HASH}`;
}

function b64(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes));
}
function fromB64(s: string): Uint8Array {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}
function b64url(bytes: Uint8Array): string {
  return b64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function fromB64url(s: string): Uint8Array {
  return fromB64(s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4));
}

function equal(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a[i] ^ b[i];
  return d === 0;
}

export async function verifyPassword(password: string, stored: string): Promise<boolean> {
  const [scheme, iter, salt, hash] = stored.split("$");
  if (scheme !== "pbkdf2" || !iter || !salt || !hash) return false;
  const key = await crypto.subtle.importKey("raw", enc.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt: fromB64(salt), iterations: Number(iter) }, key, 256);
  return equal(new Uint8Array(bits), fromB64(hash));
}

async function hmac(secret: string, data: string): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(data)));
}

/** Token = base64url(JSON {exp}) + "." + base64url(HMAC). */
export async function issueToken(secret: string, now = Date.now()): Promise<{ token: string; expiresAt: string }> {
  const exp = now + TOKEN_DAYS * 86_400_000;
  const body = b64url(enc.encode(JSON.stringify({ exp })));
  return { token: `${body}.${b64url(await hmac(secret, body))}`, expiresAt: new Date(exp).toISOString() };
}

export async function verifyToken(secret: string, token: string, now = Date.now()): Promise<boolean> {
  const [body, sig] = token.split(".");
  if (!body || !sig) return false;
  try {
    if (!equal(await hmac(secret, body), fromB64url(sig))) return false;
    const { exp } = JSON.parse(new TextDecoder().decode(fromB64url(body))) as { exp: number };
    return typeof exp === "number" && exp > now;
  } catch {
    return false;
  }
}

/** Per-isolate failure counter; good enough for one user (an attacker spread over isolates still pays PBKDF2). */
const failures = new Map<string, { count: number; since: number }>();

export function isLocked(ip: string, now = Date.now()): boolean {
  const f = failures.get(ip);
  if (!f) return false;
  if (now - f.since > WINDOW_MS) {
    failures.delete(ip);
    return false;
  }
  return f.count >= MAX_FAILURES;
}

export function recordFailure(ip: string, now = Date.now()): void {
  const f = failures.get(ip);
  if (!f || now - f.since > WINDOW_MS) failures.set(ip, { count: 1, since: now });
  else f.count++;
}
