// GET /api/ai — list all AI items from KV metadata + R2
// nowfrog patch: each item also carries `prompt` (string or null), set through /api/categorize.
const IMG_EXTS = new Set(['.jpg','.jpeg','.png','.gif','.webp']);
const VID_EXTS = new Set(['.mp4','.webm','.mkv','.avi','.mov','.m4v','.flv','.wmv','.3gp','.ts','.mts']);

export async function onRequestGet(context) {
  const { KV, R2 } = context.env;

  // Get metadata from KV
  const metaRaw = await KV.get('ai_metadata', 'json');
  const metadata = metaRaw || {};

  // List R2 objects
  let items = [];
  let cursor = undefined;
  let allObjects = [];

  do {
    const list = await R2.list({ prefix: 'ai/', limit: 1000, cursor });
    allObjects.push(...list.objects);
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);

  const tags = new Set();
  const models = new Set();

  for (const obj of allObjects) {
    const key = obj.key; // e.g. "ai/photo.jpg"
    const name = key.replace('ai/', '');
    if (!name || name.startsWith('.')) continue;

    const ext = '.' + name.split('.').pop().toLowerCase();
    const isImage = IMG_EXTS.has(ext);
    const isVideo = VID_EXTS.has(ext);
    if (!isImage && !isVideo) continue;

    const meta = metadata[name] || {};
    const item = {
      key,
      name,
      type: isVideo ? 'video' : 'image',
      date: obj.uploaded.toISOString(),
      size: obj.size,
      etag: obj.etag,
      tag: meta.tag || null,
      model: meta.model || null,
      categorized: !!meta.categorized,
      prompt: typeof meta.prompt === 'string' && meta.prompt ? meta.prompt : null,
      thumb: isVideo && meta.thumbKey ? meta.thumbKey : null,
    };
    items.push(item);
    if (meta.tag) tags.add(meta.tag);
    if (meta.model) models.add(meta.model);
  }

  // Sort newest first
  items.sort((a, b) => b.date.localeCompare(a.date));

  return new Response(JSON.stringify({
    items,
    tags: [...tags].sort(),
    models: [...models].sort()
  }), {
    headers: { 'Content-Type': 'application/json' }
  });
}
