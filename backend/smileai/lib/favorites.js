// Favourites (nowfrog patch): one KV value `favorites` = sorted array of R2 keys ("ai/<name>", "tiky/<name>").
// A single value keeps reads consistent right after a write; the app sends one change at a time.

export const FAVORITES_KEY = 'favorites';

export async function readFavorites(KV) {
  const list = await KV.get(FAVORITES_KEY, 'json');
  return Array.isArray(list) ? list.filter(k => typeof k === 'string') : [];
}

export async function removeFavorites(KV, keys) {
  const list = await readFavorites(KV);
  const drop = new Set(keys);
  const next = list.filter(k => !drop.has(k));
  if (next.length !== list.length) await KV.put(FAVORITES_KEY, JSON.stringify(next));
}

export function isMediaKey(key) {
  return typeof key === 'string' && /^(ai|tiky)\/[^/]+$/.test(key) && key.length <= 600;
}
