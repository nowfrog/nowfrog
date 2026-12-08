// Token helpers shared by the middleware and /api/login (nowfrog patch).
// The token is SHA-256(password + ":" + TOKEN_SALT). TOKEN_SALT is a required secret: without it (or without
// PASSWORD) the server refuses every authenticated request with 500 "Server not configured" instead of falling
// back to a salt everyone can read in the sources (dossier bug 14). Changing TOKEN_SALT logs every device out
// without changing the password.

export class NotConfigured extends Error {}

export function isConfigured(env = {}) {
  return typeof env.PASSWORD === 'string' && env.PASSWORD.length > 0
    && typeof env.TOKEN_SALT === 'string' && env.TOKEN_SALT.length > 0;
}

export async function makeToken(password, env = {}) {
  if (!env.TOKEN_SALT) throw new NotConfigured('TOKEN_SALT is not set');
  return sha256Hex(password + ':' + env.TOKEN_SALT);
}

export async function sha256Hex(text) {
  const data = new TextEncoder().encode(text);
  const hash = await crypto.subtle.digest('SHA-256', data);
  return toHex(hash);
}

export function toHex(buffer) {
  return Array.from(new Uint8Array(buffer)).map(b => b.toString(16).padStart(2, '0')).join('');
}

export function timingSafeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let result = 0;
  for (let i = 0; i < a.length; i++) result |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return result === 0;
}

export function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json', ...headers },
  });
}

export const notConfigured = (headers = {}) => json({ error: 'Server not configured' }, 500, headers);
