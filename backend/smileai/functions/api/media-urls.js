// POST /api/media-urls {keys: ["ai/<name>", "tiky/<name>", …]} → {urls: {key: "/media/…?exp=…&sig=…"}, exp}
// nowfrog patch (bug 14): the web page asks here for short-lived URLs for <img>/<video> instead of putting the
// long-lived token in the URL. Authenticated by the middleware (header or cookie). At most 1000 keys per call.
import { json } from '../../lib/token.js';
import { expiryFor, isSignableKey, signMediaKey } from '../../lib/media-url.js';

export const MAX_KEYS = 1000;

export async function onRequestPost(context) {
  const { env, request } = context;
  let keys;
  try {
    ({ keys } = await request.json());
  } catch {
    return json({ error: 'Bad request' }, 400);
  }
  if (!Array.isArray(keys) || keys.length > MAX_KEYS) return json({ error: `keys: an array of at most ${MAX_KEYS}` }, 400);
  const exp = expiryFor(env);
  const urls = {};
  for (const key of new Set(keys)) {
    if (isSignableKey(key)) urls[key] = (await signMediaKey(env, key, exp)).url;
  }
  return json({ urls, exp }, 200, { 'Cache-Control': 'no-store' });
}
