// nowfrog patch — favourites for gallery items and Shorts (new; the PWA ignores it).
// GET  /api/favorites            → { keys: ["ai/<name>", "tiky/<name>", …] }
// POST /api/favorites {key, favorite: bool} → { ok: true }
import { json } from '../../lib/token.js';
import { FAVORITES_KEY, readFavorites, isMediaKey } from '../../lib/favorites.js';

export async function onRequestGet(context) {
  return json({ keys: await readFavorites(context.env.KV) });
}

export async function onRequestPost(context) {
  let body;
  try {
    body = await context.request.json();
  } catch {
    return json({ error: 'Bad request' }, 400);
  }
  const { key, favorite } = body || {};
  if (!isMediaKey(key) || typeof favorite !== 'boolean') {
    return json({ error: 'Expected {key: "ai/<name>" or "tiky/<name>", favorite: true|false}' }, 400);
  }
  const { KV } = context.env;
  const set = new Set(await readFavorites(KV));
  const had = set.has(key);
  if (favorite) set.add(key); else set.delete(key);
  if (had !== favorite) await KV.put(FAVORITES_KEY, JSON.stringify([...set].sort()));
  return json({ ok: true });
}
