// POST /api/delete — delete an item from R2
// nowfrog patch: the item also leaves the favourites list.
import { json } from '../../lib/token.js';
import { removeFavorites } from '../../lib/favorites.js';

export async function onRequestPost(context) {
  try {
    const { name } = await context.request.json();
    if (!name || typeof name !== 'string') {
      return json({ error: 'Missing name' }, 400);
    }

    const { R2, KV } = context.env;
    const key = 'ai/' + name;

    // Get file size before deleting to update counter
    const obj = await R2.head(key);
    if (!obj) {
      return json({ error: 'File not found' }, 404);
    }

    const fileSize = obj.size;
    await R2.delete(key);

    // Also delete thumbnail if exists
    const thumbKey = 'thumbs/' + name.replace(/\.[^.]+$/, '.jpg');
    await R2.delete(thumbKey).catch(() => {});

    // Update storage counter
    const usedRaw = await KV.get('storage_bytes');
    const usedBytes = Math.max(0, (parseInt(usedRaw) || 0) - fileSize);
    await KV.put('storage_bytes', String(usedBytes));

    // Remove from metadata
    const metaRaw = await KV.get('ai_metadata', 'json');
    const metadata = metaRaw || {};
    delete metadata[name];
    await KV.put('ai_metadata', JSON.stringify(metadata));

    // Track deletion for sync
    const deletedRaw = await KV.get('ai_deleted', 'json');
    const deleted = deletedRaw || [];
    if (!deleted.includes(name)) deleted.push(name);
    await KV.put('ai_deleted', JSON.stringify(deleted));

    await removeFavorites(KV, [key]);

    return json({ ok: true });
  } catch (e) {
    return json({ error: e.message }, 500);
  }
}
