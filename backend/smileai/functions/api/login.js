// POST /api/login — password → token
// nowfrog patch (bug 14): constant-time password check, attempt limits per IP and across all IPs, token salt.
//
// Limits: every attempt is reserved BEFORE the password is checked (count first, refuse when over the limit),
// so a burst of guesses cannot slip in before a failure is recorded.
// - Preferred: Workers Rate Limiting bindings `LOGIN_LIMITER` (per IP) and `LOGIN_LIMITER_GLOBAL` (one key for
//   everyone). They are atomic at the edge. See DEPLOY.md.
// - Fallback when the bindings are absent: KV counters `login_attempts:<ip>` and `login_attempts:global` over
//   15 minutes. KV is eventually consistent, so a parallel burst can still exceed the limit by a little; the
//   bindings close that gap.
import { makeToken, sha256Hex, timingSafeEqual, json } from '../../lib/token.js';

export const IP_LIMIT = 10;          // attempts per IP …
export const GLOBAL_LIMIT = 30;      // … and across all IPs …
export const WINDOW_SECONDS = 15 * 60; // … per 15 minutes (KV fallback)

async function kvReserve(KV, key, limit) {
  const n = (parseInt(await KV.get(key)) || 0) + 1;
  await KV.put(key, String(n), { expirationTtl: WINDOW_SECONDS });
  return n <= limit;
}

/** Reserves one attempt; false = refuse without looking at the password. */
export async function reserveAttempt(env, ip) {
  if (env.LOGIN_LIMITER && typeof env.LOGIN_LIMITER.limit === 'function') {
    const perIp = await env.LOGIN_LIMITER.limit({ key: 'ip:' + ip });
    const global = env.LOGIN_LIMITER_GLOBAL && typeof env.LOGIN_LIMITER_GLOBAL.limit === 'function'
      ? await env.LOGIN_LIMITER_GLOBAL.limit({ key: 'global' })
      : { success: true };
    return perIp.success && global.success;
  }
  if (!env.KV) return true;
  // Both counters move on every attempt, so neither can be skipped.
  const ipOk = await kvReserve(env.KV, 'login_attempts:' + ip, IP_LIMIT);
  const globalOk = await kvReserve(env.KV, 'login_attempts:global', GLOBAL_LIMIT);
  return ipOk && globalOk;
}

export async function onRequestPost(context) {
  const { env, request } = context;
  let password;
  try {
    ({ password } = await request.json());
  } catch {
    return json({ error: 'Bad request' }, 400);
  }

  if (!env.PASSWORD) {
    return json({ error: 'Server not configured' }, 500);
  }

  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  if (!(await reserveAttempt(env, ip))) {
    return json({ error: 'Too many attempts. Try again in 15 minutes.' }, 429, { 'Retry-After': String(WINDOW_SECONDS) });
  }

  // Compare digests, not the strings: same time whatever the input.
  const ok = typeof password === 'string' && password.length > 0
    && timingSafeEqual(await sha256Hex(password), await sha256Hex(env.PASSWORD));

  if (!ok) {
    // Slow down brute force (kept from the original)
    await new Promise(r => setTimeout(r, env.LOGIN_DELAY_MS !== undefined ? Number(env.LOGIN_DELAY_MS) : 2000));
    return json({ error: 'Wrong password' }, 401);
  }

  const token = await makeToken(password, env);
  return json({ token }, 200, {
    'Set-Cookie': `smile_token=${token}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=31536000`
  });
}
