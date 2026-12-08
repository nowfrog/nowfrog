// Token helpers shared by the middleware and /api/login (nowfrog patch).
// The token stays SHA-256(password + ":" + salt): with no TOKEN_SALT secret the salt is the original
// "smile-ai-secret", so every token issued before the patch keeps working. Setting (or changing) the
// TOKEN_SALT secret logs every device out without changing the password (dossier bug 14).

export async function makeToken(password, env = {}) {
  const salt = env.TOKEN_SALT || 'smile-ai-secret';
  return sha256Hex(password + ':' + salt);
}

export async function sha256Hex(text) {
  const data = new TextEncoder().encode(text);
  const hash = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(hash)).map(b => b.toString(16).padStart(2, '0')).join('');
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
