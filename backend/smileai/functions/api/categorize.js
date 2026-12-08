// POST /api/categorize — save tag and model for an AI item
// nowfrog patch: optional `prompt` (string ≤ 4000 chars, null/empty clears). A request without the key
// (the PWA, the PC sync) leaves the stored prompt alone.
import { json } from '../../lib/token.js';

export async function onRequestPost(context) {
  try {
    const body = await context.request.json();
    const { name, tag, model } = body;
    if (!name || typeof name !== 'string') {
      return json({ error: 'Missing name' }, 400);
    }

    const { KV } = context.env;
    const metaRaw = await KV.get('ai_metadata', 'json');
    const metadata = metaRaw || {};

    const entry = {
      ...metadata[name],
      tag: tag || null,
      model: model || null,
      categorized: true,
    };
    if ('prompt' in body) {
      const p = typeof body.prompt === 'string' ? body.prompt.trim().slice(0, 4000) : '';
      if (p) entry.prompt = p; else delete entry.prompt;
    }
    metadata[name] = entry;

    await KV.put('ai_metadata', JSON.stringify(metadata));

    return json({ ok: true });
  } catch (e) {
    return json({ error: e.message }, 400);
  }
}
