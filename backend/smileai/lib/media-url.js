// Short-lived signed media URLs (nowfrog patch, dossier bug 14). The web page cannot send a header from
// <img>/<video>, and the long-lived token must never travel in a URL (logs, history, Referer). Instead the
// server signs one media path for a few minutes: sig = HMAC-SHA256(key, "<R2 key>\n<exp>"), valid for
// GET /media/<that key> only, until <exp>. The HMAC key is derived from PASSWORD and TOKEN_SALT, so changing
// either revokes every signed URL too.

import { toHex, timingSafeEqual } from './token.js';

export const MAX_TTL_SECONDS = 600;   // a signed URL never lives longer than 10 minutes
const BUCKET_SECONDS = 300;           // expiries are rounded up to 5 minutes: same URL for a while, browser cache works

const nowSeconds = (env) => Math.floor((typeof env.NOW === 'function' ? env.NOW() : Date.now()) / 1000);

/** Media keys the page may ask for: `ai/<name>` or `tiky/<name>`, no path tricks. */
export function isSignableKey(key) {
  return typeof key === 'string' && /^(ai|tiky)\/[^/]+$/.test(key) && key.length <= 1100
    && !key.includes('..') && !/[\u0000-\u001f]/.test(key);
}

async function hmac(env, message) {
  const material = new TextEncoder().encode('smileai-media-url:' + env.PASSWORD + ':' + env.TOKEN_SALT);
  const k = await crypto.subtle.importKey('raw', material, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return toHex(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(message)));
}

/** Expiry between 5 and 10 minutes from now. */
export function expiryFor(env) {
  const now = nowSeconds(env);
  return Math.ceil((now + BUCKET_SECONDS) / BUCKET_SECONDS) * BUCKET_SECONDS;
}

export async function signMediaKey(env, key, exp = expiryFor(env)) {
  const sig = await hmac(env, key + '\n' + exp);
  const path = '/media/' + key.split('/').map(encodeURIComponent).join('/');
  return { url: `${path}?exp=${exp}&sig=${sig}`, exp };
}

/** True when `url` carries a valid, unexpired signature for exactly this key. */
export async function verifySignedMedia(env, key, url) {
  const exp = Number(url.searchParams.get('exp'));
  const sig = url.searchParams.get('sig') || '';
  if (!Number.isInteger(exp) || !/^[0-9a-f]{64}$/.test(sig)) return false;
  const now = nowSeconds(env);
  if (exp < now || exp - now > MAX_TTL_SECONDS) return false;
  return timingSafeEqual(sig, await hmac(env, key + '\n' + exp));
}
