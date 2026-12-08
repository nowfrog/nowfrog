// POST /api/login — password → token
// nowfrog patch (bug 14): constant-time password check and brute-force limits that cannot lock the owner out.
//
// Policy (the same with or without the optional binding):
// - Known device: a request that already carries a valid token (cookie `smile_token` or `Authorization: Bearer`)
//   skips every limit.
// - Per IP, hard limit (429):
//   · KV fixed window: at most IP_FAILURES failed attempts per 15-minute bucket, key
//     `login_fail:ip:<ip>:<bucket>` with an absolute expiry at the end of the bucket (writes never extend it).
//   · Optional Workers Rate Limiting binding `LOGIN_LIMITER` (atomic, 60 s periods, sized IP_PER_MINUTE): bounds
//     parallel bursts that a KV read-then-write could let through. Used alongside the KV window, not instead.
//   A request refused here increments nothing (the KV window is checked first, read-only).
// - Global (all IPs), never a hard block: when more than GLOBAL_FAILURES failed attempts land in the current
//   bucket, every further failed attempt waits GLOBAL_DELAY_MS more and is logged; a correct password still works.
// - Only failed password checks are counted.
import { isConfigured, makeToken, notConfigured, sha256Hex, timingSafeEqual, json } from '../../lib/token.js';

export const WINDOW_SECONDS = 15 * 60;
export const IP_FAILURES = 10;        // failed attempts per IP per 15-minute bucket
export const IP_PER_MINUTE = 2;       // attempts per IP per 60 s (binding)
export const GLOBAL_FAILURES = 30;    // failed attempts per bucket across all IPs before the extra delay
export const GLOBAL_DELAY_MS = 3000;

const nowMs = (env) => (typeof env.NOW === 'function' ? env.NOW() : Date.now());
export const bucketOf = (ms) => Math.floor(ms / 1000 / WINDOW_SECONDS);
const ipKey = (ip, bucket) => `login_fail:ip:${ip}:${bucket}`;
const globalKey = (bucket) => `login_fail:global:${bucket}`;

function presentedToken(request) {
  const auth = request.headers.get('Authorization') || '';
  if (auth.startsWith('Bearer ') && auth.length > 7) return auth.slice(7);
  const m = (request.headers.get('Cookie') || '').match(/(?:^|;\s*)smile_token=([^;]+)/);
  return m ? m[1] : '';
}

async function count(KV, key) {
  return KV ? parseInt(await KV.get(key)) || 0 : 0;
}

/** Fixed window: the expiry is the end of the bucket (+60 s, KV's minimum), the same on every write. */
async function bump(KV, key, bucket) {
  if (!KV) return 0;
  const n = (await count(KV, key)) + 1;
  await KV.put(key, String(n), { expiration: (bucket + 1) * WINDOW_SECONDS + 60 });
  return n;
}

const tooMany = () => json({ error: 'Too many attempts. Try again in 15 minutes.' }, 429, { 'Retry-After': String(WINDOW_SECONDS) });
const sleep = (ms) => new Promise(r => setTimeout(r, ms));

export async function onRequestPost(context) {
  const { env, request } = context;
  let password;
  try {
    ({ password } = await request.json());
  } catch {
    return json({ error: 'Bad request' }, 400);
  }

  // Fail closed: PASSWORD and TOKEN_SALT are both required secrets.
  if (!isConfigured(env)) return notConfigured();

  const expected = await makeToken(env.PASSWORD, env);
  const knownDevice = timingSafeEqual(presentedToken(request), expected);
  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  const bucket = bucketOf(nowMs(env));

  if (!knownDevice) {
    // Read-only check first: a refused request changes no counter.
    if ((await count(env.KV, ipKey(ip, bucket))) >= IP_FAILURES) return tooMany();
    if (env.LOGIN_LIMITER && typeof env.LOGIN_LIMITER.limit === 'function') {
      const { success } = await env.LOGIN_LIMITER.limit({ key: 'ip:' + ip });
      if (!success) return tooMany();
    }
  }

  // Compare digests, not the strings: same time whatever the input.
  const ok = typeof password === 'string' && password.length > 0
    && timingSafeEqual(await sha256Hex(password), await sha256Hex(env.PASSWORD));

  if (!ok) {
    let delay = env.LOGIN_DELAY_MS !== undefined ? Number(env.LOGIN_DELAY_MS) : 2000;
    if (!knownDevice) {
      await bump(env.KV, ipKey(ip, bucket), bucket);
      const global = await bump(env.KV, globalKey(bucket), bucket);
      if (global > GLOBAL_FAILURES) {
        delay += env.GLOBAL_DELAY_MS !== undefined ? Number(env.GLOBAL_DELAY_MS) : GLOBAL_DELAY_MS;
        console.warn(`smile-ai login: ${global} failed attempts in the current 15-minute window (last from ${ip})`);
      }
    }
    // Slow down brute force (kept from the original)
    await sleep(delay);
    return json({ error: 'Wrong password' }, 401);
  }

  return json({ token: expected }, 200, {
    'Set-Cookie': `smile_token=${expected}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=31536000`
  });
}
