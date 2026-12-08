// POST /api/sync — used by local PC to sync files and metadata
// Actions: "list" (get all items + metadata), "pull-file" (download a file), "push-meta" (upload metadata)
// nowfrog patch: deleted files also leave the favourites list.
import { removeFavorites } from '../../lib/favorites.js';

export async function onRequestPost(context) {
  try {
    const { R2, KV } = context.env;
    const body = await context.request.json();
    const action = body.action;

    if (action === 'list') {
      // Return all file keys, sizes, metadata, and deleted list
      let allObjects = [];
      let cursor = undefined;
      do {
        const list = await R2.list({ prefix: 'ai/', limit: 1000, cursor });
        allObjects.push(...list.objects);
        cursor = list.truncated ? list.cursor : undefined;
      } while (cursor);

      const metaRaw = await KV.get('ai_metadata', 'json');
      const metadata = metaRaw || {};

      const deletedRaw = await KV.get('ai_deleted', 'json');
      const deleted = deletedRaw || [];

      const files = allObjects.map(obj => ({
        key: obj.key,
        name: obj.key.replace('ai/', ''),
        size: obj.size,
        uploaded: obj.uploaded.toISOString(),
      }));

      return jsonResponse({ files, metadata, deleted });
    }

    if (action === 'pull-file') {
      // Return a single file's binary data
      const key = body.key;
      if (!key) return jsonResponse({ error: 'Missing key' }, 400);

      const obj = await R2.get(key);
      if (!obj) return jsonResponse({ error: 'Not found' }, 404);

      return new Response(obj.body, {
        headers: {
          'Content-Type': obj.httpMetadata?.contentType || 'application/octet-stream',
          'Content-Length': obj.size,
        }
      });
    }

    if (action === 'push-meta') {
      // Merge metadata from local
      const incoming = body.metadata;
      if (!incoming) return jsonResponse({ error: 'Missing metadata' }, 400);

      const metaRaw = await KV.get('ai_metadata', 'json');
      const metadata = metaRaw || {};

      // Merge: incoming overwrites cloud for each key present
      for (const [name, meta] of Object.entries(incoming)) {
        metadata[name] = { ...metadata[name], ...meta };
      }
      await KV.put('ai_metadata', JSON.stringify(metadata));
      return jsonResponse({ ok: true });
    }

    if (action === 'delete-files') {
      // Delete multiple files from R2 (used during sync)
      const names = body.names;
      if (!names || !Array.isArray(names)) return jsonResponse({ error: 'Missing names array' }, 400);

      const metaRaw = await KV.get('ai_metadata', 'json');
      const metadata = metaRaw || {};
      let freedBytes = 0;

      for (const name of names) {
        const key = 'ai/' + name;
        const obj = await R2.head(key);
        if (obj) {
          freedBytes += obj.size;
          await R2.delete(key);
        }
        const thumbKey = 'thumbs/' + name.replace(/\.[^.]+$/, '.jpg');
        await R2.delete(thumbKey).catch(() => {});
        delete metadata[name];
      }

      await KV.put('ai_metadata', JSON.stringify(metadata));
      await removeFavorites(KV, names.map(n => 'ai/' + n));

      // Update storage counter
      const usedRaw = await KV.get('storage_bytes');
      const usedBytes = Math.max(0, (parseInt(usedRaw) || 0) - freedBytes);
      await KV.put('storage_bytes', String(usedBytes));

      return jsonResponse({ ok: true, deleted: names.length });
    }

    if (action === 'clear-deleted') {
      // Clear the deletion log after sync
      await KV.put('ai_deleted', JSON.stringify([]));
      return jsonResponse({ ok: true });
    }

    if (action === 'tiky-list') {
      // List tiky files in R2 + deletion log
      let allObjects = [];
      let cursor = undefined;
      do {
        const list = await R2.list({ prefix: 'tiky/', limit: 1000, cursor });
        allObjects.push(...list.objects);
        cursor = list.truncated ? list.cursor : undefined;
      } while (cursor);

      const files = allObjects.map(obj => ({
        key: obj.key,
        name: obj.key.replace('tiky/', ''),
        size: obj.size,
        uploaded: obj.uploaded.toISOString(),
      }));

      const deletedRaw = await KV.get('tiky_deleted', 'json');
      const deleted = deletedRaw || [];

      return jsonResponse({ files, deleted });
    }

    if (action === 'tiky-delete-files') {
      // Delete tiky files from R2
      const names = body.names;
      if (!names || !Array.isArray(names)) return jsonResponse({ error: 'Missing names array' }, 400);
      let freedBytes = 0;
      for (const name of names) {
        const key = 'tiky/' + name;
        const obj = await R2.head(key);
        if (obj) {
          freedBytes += obj.size;
          await R2.delete(key);
        }
      }
      // Track deletions so local can pick them up
      const deletedRaw = await KV.get('tiky_deleted', 'json');
      const deleted = deletedRaw || [];
      for (const name of names) {
        if (!deleted.includes(name)) deleted.push(name);
      }
      await KV.put('tiky_deleted', JSON.stringify(deleted));
      await removeFavorites(KV, names.map(n => 'tiky/' + n));
      // Update storage
      const usedRaw = await KV.get('storage_bytes');
      const usedBytes = Math.max(0, (parseInt(usedRaw) || 0) - freedBytes);
      await KV.put('storage_bytes', String(usedBytes));
      return jsonResponse({ ok: true, deleted: names.length });
    }

    if (action === 'tiky-clear-deleted') {
      await KV.put('tiky_deleted', JSON.stringify([]));
      return jsonResponse({ ok: true });
    }

    if (action === 'recalc-storage') {
      // Recalculate actual storage usage from R2
      let totalSize = 0;
      let cursor = undefined;
      do {
        const list = await R2.list({ limit: 1000, cursor });
        for (const obj of list.objects) totalSize += obj.size;
        cursor = list.truncated ? list.cursor : undefined;
      } while (cursor);
      await KV.put('storage_bytes', String(totalSize));
      return jsonResponse({ ok: true, totalBytes: totalSize });
    }

    return jsonResponse({ error: 'Unknown action' }, 400);
  } catch (e) {
    return jsonResponse({ error: e.message }, 500);
  }
}

function jsonResponse(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json' }
  });
}
