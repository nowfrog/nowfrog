// POST /api/login — password → token
// nowfrog patch: constant-time password check, per-IP throttle (bug 14), token salt.
import { makeToken, sha256Hex, timingSafeEqual, json } from '../../lib/token.js';

const MAX_FAILURES = 10;          // per IP …
const WINDOW_SECONDS = 15 * 60;   // … in 15 minutes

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
  const failKey = 'login_fail:' + ip;
  const failures = env.KV ? parseInt(await env.KV.get(failKey)) || 0 : 0;
  if (failures >= MAX_FAILURES) {
    return json({ error: 'Too many attempts. Try again in 15 minutes.' }, 429, { 'Retry-After': String(WINDOW_SECONDS) });
  }

  // Compare digests, not the strings: same time whatever the input.
  const ok = typeof password === 'string' && password.length > 0
    && timingSafeEqual(await sha256Hex(password), await sha256Hex(env.PASSWORD));

  if (!ok) {
    if (env.KV) await env.KV.put(failKey, String(failures + 1), { expirationTtl: WINDOW_SECONDS });
    // Slow down brute force (kept from the original)
    await new Promise(r => setTimeout(r, env.LOGIN_DELAY_MS !== undefined ? Number(env.LOGIN_DELAY_MS) : 2000));
    return json({ error: 'Wrong password' }, 401);
  }

  const token = await makeToken(password, env);
  return json({ token }, 200, {
    'Set-Cookie': `smile_token=${token}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=31536000`
  });
}
