// R2 media: uploads, byte-range serving (B-16), and deletes that never remove a file another draft still uses.

import { HttpError } from './util';

export const ALLOWED_TYPES: Record<string, string> = {
  'image/jpeg': 'jpg', 'image/png': 'png', 'image/gif': 'gif', 'image/webp': 'webp',
  'video/mp4': 'mp4', 'video/quicktime': 'mov', 'video/webm': 'webm',
};
export const IMAGE_MAX = 10 * 1024 * 1024;
export const VIDEO_MAX = 100 * 1024 * 1024;

/** Unguessable object names (B-3c). */
export function newKey(ext: string): string {
  return `uploads/${Date.now()}-${crypto.randomUUID()}.${ext}`;
}

export function checkUpload(contentType: string, size: number | null): { ext: string; isVideo: boolean } {
  const type = contentType.split(';')[0].trim().toLowerCase();
  const ext = ALLOWED_TYPES[type];
  if (!ext) throw new HttpError(400, `Unsupported file type: ${type || 'unknown'}`);
  const isVideo = type.startsWith('video/');
  if (size !== null && size > (isVideo ? VIDEO_MAX : IMAGE_MAX)) {
    throw new HttpError(413, `File too large. Max: ${isVideo ? '100MB' : '10MB'}`);
  }
  return { ext, isVideo };
}

/** Deletes the objects no draft references any more. Call after the database change has committed (B-11). */
export async function deleteUnreferenced(db: D1Database, r2: R2Bucket, keys: string[]): Promise<number> {
  let deleted = 0;
  for (const key of [...new Set(keys)]) {
    const used = await db.prepare('SELECT 1 FROM drafts WHERE instr(media, ?) > 0 LIMIT 1').bind(`/media/${key}`).first();
    if (used) continue;
    await r2.delete(key).catch(() => {});
    deleted++;
  }
  return deleted;
}

/** GET/HEAD `/media/uploads/:file` with Range support, ETag and Accept-Ranges, as iOS players need. */
export async function serveMedia(r2: R2Bucket, filename: string, request: Request): Promise<Response> {
  if (!/^[A-Za-z0-9._-]{1,160}$/.test(filename)) return new Response('Not found', { status: 404 });
  const key = `uploads/${filename}`;
  const isHead = request.method === 'HEAD';
  const rangeHeader = request.headers.get('Range');

  const head = await r2.head(key);
  if (!head) return new Response('Not found', { status: 404 });
  const size = head.size;
  const headers = new Headers();
  headers.set('Content-Type', head.httpMetadata?.contentType || 'application/octet-stream');
  headers.set('Cache-Control', 'public, max-age=31536000, immutable');
  headers.set('Accept-Ranges', 'bytes');
  headers.set('ETag', head.httpEtag);

  if (request.headers.get('If-None-Match') === head.httpEtag) return new Response(null, { status: 304, headers });

  let range: { offset: number; length: number } | null = null;
  if (rangeHeader) {
    const m = rangeHeader.match(/^bytes=(\d*)-(\d*)$/);
    if (m && (m[1] || m[2])) {
      let start: number;
      let end: number;
      if (m[1] === '') {
        const suffix = Number(m[2]);
        start = Math.max(0, size - suffix);
        end = size - 1;
      } else {
        start = Number(m[1]);
        end = m[2] === '' ? size - 1 : Math.min(Number(m[2]), size - 1);
      }
      if (start >= size || start > end) {
        headers.set('Content-Range', `bytes */${size}`);
        return new Response(null, { status: 416, headers });
      }
      range = { offset: start, length: end - start + 1 };
    }
  }

  if (range) {
    headers.set('Content-Range', `bytes ${range.offset}-${range.offset + range.length - 1}/${size}`);
    headers.set('Content-Length', String(range.length));
    if (isHead) return new Response(null, { status: 206, headers });
    const obj = await r2.get(key, { range });
    if (!obj) return new Response('Not found', { status: 404 });
    return new Response(obj.body, { status: 206, headers });
  }
  headers.set('Content-Length', String(size));
  if (isHead) return new Response(null, { status: 200, headers });
  const obj = await r2.get(key);
  if (!obj) return new Response('Not found', { status: 404 });
  return new Response(obj.body, { status: 200, headers });
}
