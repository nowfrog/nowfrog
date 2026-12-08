// POST /api/upload — upload a file to R2
// nowfrog patch (bug 12): a raw-body upload bigger than FASTSTART_MAX_BYTES (default 64 MiB) is streamed
// straight into R2 instead of being read into memory, so large videos no longer fail. The limit and the
// 409 are checked before the body is read. nowfrog makes videos faststart on the phone before uploading,
// so skipping the server's faststart for those loses nothing. Small files and multipart work as before.
import { faststart } from '../../lib/faststart.js';
import { json } from '../../lib/token.js';

const MAX_STORAGE = 9.5 * 1024 * 1024 * 1024; // 9.5 GB
const FASTSTART_MAX = 64 * 1024 * 1024;

const cleanName = (n) => n.replace(/[<>:"/\\|?*\x00-\x1f]/g, '_');

export async function onRequestPost(context) {
  try {
    const { R2, KV } = context.env;
    const maxBytes = parseInt(context.env.MAX_STORAGE_BYTES) || MAX_STORAGE;
    const faststartMax = parseInt(context.env.FASTSTART_MAX_BYTES) || FASTSTART_MAX;

    // Check current storage usage
    const usedRaw = await KV.get('storage_bytes');
    const usedBytes = parseInt(usedRaw) || 0;

    // Support both multipart form and raw body upload
    const contentType = context.request.headers.get('Content-Type') || '';
    const url = new URL(context.request.url);
    let name, folder, fileSize, fileStream, fileType;

    const tooBig = (size) => {
      if (usedBytes + size <= maxBytes) return null;
      const remainMB = Math.max(0, (maxBytes - usedBytes) / 1024 / 1024).toFixed(0);
      return json({ error: `Storage limit reached. Only ${remainMB} MB remaining.` }, 413);
    };
    const exists = async (key, n) => (await R2.head(key)) ? json({ error: 'File already exists: ' + n }, 409) : null;
    const keyFor = (f, n) => ((f === 'tiky') ? 'tiky/' : 'ai/') + n;

    if (contentType.includes('multipart/form-data')) {
      // Standard multipart form upload
      const formData = await context.request.formData();
      const file = formData.get('file');
      if (!file || typeof file === 'string') {
        return json({ error: 'No file provided' }, 400);
      }
      name = cleanName(file.name);
      folder = formData.get('folder') || url.searchParams.get('folder') || 'ai';
      fileSize = file.size;
      fileStream = /\.(mp4|mov|m4v)$/i.test(name) ? await file.arrayBuffer() : file.stream();
      fileType = file.type;
    } else {
      // Raw body upload (from iOS Shortcuts, nowfrog etc.)
      name = cleanName(url.searchParams.get('name') || `upload_${Date.now()}.mp4`);
      folder = url.searchParams.get('folder') || 'ai';
      fileType = contentType || 'video/mp4';
      const declared = parseInt(context.request.headers.get('Content-Length'));
      if (declared > faststartMax && context.request.body) {
        // Large: check first, then stream (R2 needs the length, which Content-Length gives).
        const refusal = tooBig(declared) || await exists(keyFor(folder, name), name);
        if (refusal) return refusal;
        fileSize = declared;
        fileStream = context.request.body;
      } else {
        const body = await context.request.arrayBuffer();
        if (!body || body.byteLength === 0) {
          return json({ error: 'No file provided' }, 400);
        }
        fileSize = body.byteLength;
        fileStream = body;
      }
    }

    // Check size limit
    const refusal = tooBig(fileSize);
    if (refusal) return refusal;

    const key = keyFor(folder, name);

    // Check if already exists
    const conflict = await exists(key, name);
    if (conflict) return conflict;

    // MP4/MOV with the index (moov) at the end: move it to the front so playback
    // starts with one request. Lossless, same size; keeps the original if unsupported.
    if (fileStream instanceof ArrayBuffer && /\.(mp4|mov|m4v)$/i.test(name)) {
      try { fileStream = faststart(fileStream) || fileStream; } catch {}
    }

    // Upload to R2
    await R2.put(key, fileStream, {
      httpMetadata: { contentType: fileType || 'application/octet-stream' },
    });

    // Update storage counter
    await KV.put('storage_bytes', String(usedBytes + fileSize));

    return json({ ok: true, key, name, size: fileSize });
  } catch (e) {
    return json({ error: e.message }, 500);
  }
}
