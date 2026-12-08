import { Hono } from 'hono';
import { cors } from 'hono/cors';
import { jwt, sign, verify } from 'hono/jwt';

type Bindings = {
  DB: D1Database;
  BUCKET: R2Bucket;
  IMAGES: ImagesBinding;
  APP_PASSWORD: string;
  JWT_SECRET: string;
};

const app = new Hono<{ Bindings: Bindings }>();

const mimeTypes: Record<string, string> = {
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png',
  gif: 'image/gif', webp: 'image/webp', heic: 'image/heic', heif: 'image/heif',
};
function getMimeType(filename: string): string {
  const ext = filename.split('.').pop()?.toLowerCase() || '';
  return mimeTypes[ext] || 'image/jpeg';
}

// nowfrog patch: stored file names are plain `<name>.<ext>` (spaces and parentheses allowed after the first
// character: some PC imports are named `x (1).jpg`); anything else never reaches R2 or the cache.
const SAFE_FILENAME = /^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$/;
function isSafeFilename(name: string): boolean {
  return SAFE_FILENAME.test(name) && !name.includes('..');
}
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function cleanExt(name: string): string {
  const ext = (name.split('.').pop() || '').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5);
  return ext || 'jpg';
}

// Bump to invalidate every cached thumbnail response across all data centers
const THUMB_CACHE_VERSION = 'v2';

// Generate a 300x300 cover JPEG thumbnail from the original in R2 and store it as thumb_<filename>.
// Returns the thumbnail bytes, or null if the original is missing or cannot be transformed.
async function createThumb(env: Bindings, filename: string): Promise<ArrayBuffer | null> {
  const original = await env.BUCKET.get(filename);
  if (!original) return null;
  try {
    const result = await env.IMAGES.input(original.body)
      .transform({ width: 300, height: 300, fit: 'cover' })
      .output({ format: 'image/jpeg', quality: 70 });
    const bytes = await result.response().arrayBuffer();
    await env.BUCKET.put(`thumb_${filename}`, bytes, {
      httpMetadata: { contentType: 'image/jpeg' },
    });
    return bytes;
  } catch (e) {
    console.error(`Thumbnail generation failed for ${filename}:`, e);
    return null;
  }
}

// A display-sized copy for the full screen viewer: the originals are ~900 KB and up to 1.8 MB,
// which is what makes photos crawl in on a phone. Generated once, then stored as view_<filename>.
const VIEW_WIDTH = 1600;

async function createViewImage(env: Bindings, filename: string): Promise<ArrayBuffer | null> {
  const original = await env.BUCKET.get(filename);
  if (!original) return null;
  try {
    const result = await env.IMAGES.input(original.body)
      .transform({ width: VIEW_WIDTH, fit: 'scale-down' })
      .output({ format: 'image/jpeg', quality: 80 });
    const bytes = await result.response().arrayBuffer();
    await env.BUCKET.put(`view_${filename}`, bytes, {
      httpMetadata: { contentType: 'image/jpeg' },
    });
    return bytes;
  } catch (e) {
    console.error(`View image generation failed for ${filename}:`, e);
    return null;
  }
}

app.use('*', cors());

// Authentication
app.post('/api/auth/login', async (c) => {
  // nowfrog patch (B29): a body that is not JSON is a 400, not a crash
  let password: unknown;
  try {
    ({ password } = await c.req.json());
  } catch {
    return c.json({ error: 'Invalid request' }, 400);
  }
  if (typeof password !== 'string') password = '';
  const storedPassword = c.env.APP_PASSWORD?.trim();
  const jwtSecret = c.env.JWT_SECRET?.trim();

  if (!storedPassword || !jwtSecret) {
    return c.json({ error: 'Server not configured' }, 500);
  }

  // Timing-safe comparison using SHA-256
  const enc = new TextEncoder();
  const inputHash = await crypto.subtle.digest('SHA-256', enc.encode((password as string) || ''));
  const storedHash = await crypto.subtle.digest('SHA-256', enc.encode(storedPassword));
  const inputArr = new Uint8Array(inputHash);
  const storedArr = new Uint8Array(storedHash);
  let match = inputArr.length === storedArr.length;
  for (let i = 0; i < storedArr.length; i++) {
    match = match && (inputArr[i] === storedArr[i]);
  }

  if (match) {
    return c.json({ token: await issueToken(jwtSecret) });
  }
  await new Promise(r => setTimeout(r, 2000));
  return c.json({ error: 'Invalid password' }, 401);
});

// Sessions expire after 30 days of NOT using the app: the frontend trades a still valid
// token for a fresh one while in use, so only an app left unopened has to log in again
const SESSION_DAYS = 30;

function issueToken(jwtSecret: string) {
  return sign({ sub: 'admin', exp: Math.floor(Date.now() / 1000) + 60 * 60 * 24 * SESSION_DAYS }, jwtSecret);
}

app.post('/api/auth/refresh', async (c) => {
  const token = c.req.header('Authorization')?.split(' ')[1];
  const jwtSecret = c.env.JWT_SECRET?.trim();
  if (!token || !jwtSecret) return c.json({ error: 'Unauthorized' }, 401);
  try {
    await verify(token, jwtSecret, "HS256");
  } catch (e) {
    return c.json({ error: 'Invalid token' }, 401);
  }
  return c.json({ token: await issueToken(jwtSecret) });
});

// Middleware to protect API routes
const authMiddleware = async (c: any, next: any) => {
  const token = c.req.header('Authorization')?.split(' ')[1];
  if (!token) return c.json({ error: 'Unauthorized' }, 401);
  const jwtSecret = c.env.JWT_SECRET?.trim();
  try {
    await verify(token, jwtSecret, "HS256");
    return next();
  } catch (e) {
    return c.json({ error: 'Invalid token' }, 401);
  }
};

app.use('/api/photos/*', authMiddleware);
app.use('/api/settings/*', authMiddleware);

// Get Photos — supports pagination (?limit=50&offset=0) and tag filter (?tag=nature)
app.get('/api/photos', async (c) => {
  const limit = parseInt(c.req.query('limit') || '0');
  const offset = parseInt(c.req.query('offset') || '0');
  const tag = (c.req.query('tag') || '').toLowerCase().replace(/^#/, '');

  if (tag) {
    const { results } = await c.env.DB.prepare('SELECT * FROM photos ORDER BY timestamp DESC').all();
    const filtered = (results || []).filter((p: any) => {
      const tags = (p.hashtags || '').split(/[\s,]+/).map((t: string) => t.trim().replace(/^#/, '').toLowerCase()).filter((t: string) => t.length > 0);
      return tags.includes(tag);
    });
    const total = filtered.length;
    const photos = limit > 0 ? filtered.slice(offset, offset + limit) : filtered;
    return c.json({ photos, total, hasMore: limit > 0 && offset + photos.length < total });
  }

  if (limit > 0) {
    const countResult = await c.env.DB.prepare('SELECT COUNT(*) as count FROM photos').first<{count: number}>();
    const total = countResult?.count || 0;
    const { results } = await c.env.DB.prepare('SELECT * FROM photos ORDER BY timestamp DESC LIMIT ? OFFSET ?').bind(limit, offset).all();
    return c.json({ photos: results, total, hasMore: offset + (results?.length || 0) < total });
  }

  // No limit = return all as array (backward compat for sync)
  const { results } = await c.env.DB.prepare('SELECT * FROM photos ORDER BY timestamp DESC').all();
  return c.json(results);
});

// Upload Photo
app.post('/api/photos', async (c) => {
  const formData = await c.req.parseBody();
  const photo = formData['photo'] as File;
  const hashtags = formData['hashtags'] as string;
  const rating = parseInt(formData['rating'] as string) || 0;

  if (!photo || typeof photo === 'string') return c.json({ error: 'No photo uploaded' }, 400);

  // nowfrog patch: a client may name the id (a UUID) so a retried upload whose answer was lost returns the
  // photo it already made instead of storing a second copy. Without `id` it works as before.
  const wanted = typeof formData['id'] === 'string' ? (formData['id'] as string).toLowerCase() : '';
  const id = UUID_RE.test(wanted) ? wanted : crypto.randomUUID();
  if (wanted && id === wanted) {
    const existing = await c.env.DB.prepare('SELECT * FROM photos WHERE id = ?').bind(id).first();
    if (existing) return c.json(existing, 200);
  }
  const filename = `${id}.${cleanExt(photo.name)}`;
  const timestamp = Date.now();
  const safeRating = Math.max(0, Math.min(5, rating));

  await c.env.BUCKET.put(filename, photo, {
    httpMetadata: { contentType: photo.type || 'image/jpeg' },
  });
  // created_at (migration 0001) keeps the upload date when likes and tag edits move `timestamp` (B3)
  await c.env.DB.prepare('INSERT INTO photos (id, filename, hashtags, rating, timestamp, created_at) VALUES (?, ?, ?, ?, ?, ?)')
    .bind(id, filename, hashtags || '', safeRating, timestamp, timestamp)
    .run();

  // Build the thumbnail and the display copy server-side, so API/script uploads get them too
  c.executionCtx.waitUntil(Promise.all([createThumb(c.env, filename), createViewImage(c.env, filename)]));

  return c.json({ id, filename, hashtags: hashtags || '', rating: safeRating, timestamp, created_at: timestamp }, 201);
});

// Tags endpoint — aggregated tag list with counts and preview photos
app.get('/api/photos/tags', async (c) => {
  // SQL string literals must be single-quoted; D1 still tolerates "" here, stricter SQLite engines do not
  const { results } = await c.env.DB.prepare("SELECT id, filename, hashtags FROM photos WHERE hashtags != '' AND hashtags IS NOT NULL").all();
  const tagMap = new Map<string, { count: number; previews: { id: string; filename: string }[] }>();

  for (const photo of (results || []) as any[]) {
    const tags = photo.hashtags.split(/[\s,]+/).map((t: string) => t.trim().replace(/^#/, '').toLowerCase()).filter((t: string) => t.length > 0);
    for (const tag of tags) {
      if (!tagMap.has(tag)) tagMap.set(tag, { count: 0, previews: [] });
      const entry = tagMap.get(tag)!;
      entry.count++;
      if (entry.previews.length < 3) entry.previews.push({ id: photo.id, filename: photo.filename });
    }
  }

  const result = Array.from(tagMap.entries())
    .sort((a, b) => a[0].localeCompare(b[0]))
    .map(([name, data]) => ({ name, count: data.count, previews: data.previews }));

  return c.json(result);
});

// Sync Photo (keep existing ID)
app.post('/api/photos/sync', async (c) => {
  const formData = await c.req.parseBody();
  const photo = formData['photo'] as File;
  const hashtags = formData['hashtags'] as string;
  const rating = parseInt(formData['rating'] as string) || 0;
  const id = formData['id'] as string;
  const timestamp = parseInt(formData['timestamp'] as string);

  if (!photo) return c.json({ error: 'No photo uploaded' }, 400);

  const filename = photo.name;
  if (!isSafeFilename(filename) || !id) return c.json({ error: 'Invalid photo' }, 400);
  await c.env.BUCKET.put(filename, photo, {
    httpMetadata: { contentType: photo.type || 'image/jpeg' },
  });
  // nowfrog patch: an upsert, so a re-pushed photo keeps its created_at (INSERT OR REPLACE dropped it)
  await c.env.DB.prepare(`INSERT INTO photos (id, filename, hashtags, rating, timestamp, created_at) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET filename = excluded.filename, hashtags = excluded.hashtags, rating = excluded.rating,
      timestamp = excluded.timestamp, created_at = COALESCE(photos.created_at, excluded.created_at)`)
    .bind(id, filename, hashtags || '', rating, timestamp, timestamp)
    .run();

  // Photos pushed up by a sync need the thumbnail and display copy too, not just uploads
  c.executionCtx.waitUntil(Promise.all([createThumb(c.env, filename), createViewImage(c.env, filename)]));

  return c.json({ id, filename, hashtags, rating, timestamp }, 201);
});

// Edit Photo
app.put('/api/photos/:id', async (c) => {
  const id = c.req.param('id');
  let body: any;
  try { body = await c.req.json(); } catch { return c.json({ error: 'Invalid request' }, 400); }
  // nowfrog patch (B12): a field that is not sent keeps its value instead of being wiped
  const hashtags = typeof body.hashtags === 'string' ? body.hashtags : null;
  const parsed = body.rating === undefined || body.rating === null ? null : parseInt(body.rating);
  const rating = parsed === null || isNaN(parsed) ? null : Math.max(0, Math.min(5, parsed));
  const timestamp = Number.isFinite(Number(body.timestamp)) && Number(body.timestamp) > 0 ? Number(body.timestamp) : Date.now();

  const result = await c.env.DB.prepare('UPDATE photos SET hashtags = COALESCE(?, hashtags), rating = COALESCE(?, rating), timestamp = ? WHERE id = ?')
    .bind(hashtags, rating, timestamp, id)
    .run();
  
  if (result.meta.changes === 0) return c.json({ error: 'Photo not found' }, 404);
  return c.json({ success: true });
});

// Upload Thumbnail to R2
app.post('/api/photos/upload-thumb', async (c) => {
  const formData = await c.req.parseBody();
  const file = formData['file'] as File;
  if (!file || typeof file === 'string') return c.json({ error: 'No file' }, 400);
  // nowfrog patch (B4): only `thumb_<filename of an existing photo>`; anything else could overwrite an original
  const name = file.name || '';
  const target = name.startsWith('thumb_') ? name.slice('thumb_'.length) : '';
  if (!isSafeFilename(target)) return c.json({ error: 'The file must be named thumb_<photo filename>' }, 400);
  const owner = await c.env.DB.prepare('SELECT id FROM photos WHERE filename = ?').bind(target).first();
  if (!owner) return c.json({ error: 'No photo with that filename' }, 400);
  await c.env.BUCKET.put(name, file, {
    httpMetadata: { contentType: file.type || 'image/jpeg' },
  });
  return c.json({ success: true });
});

// Delete Photo
app.delete('/api/photos/:id', async (c) => {
  const id = c.req.param('id');
  const photo = await c.env.DB.prepare('SELECT filename FROM photos WHERE id = ?').bind(id).first<{filename: string}>();
  
  // nowfrog patch (B17): an unknown id is a 404 and leaves no stray tombstone
  if (!photo) return c.json({ error: 'Photo not found' }, 404);
  await c.env.BUCKET.delete(photo.filename);
  await c.env.BUCKET.delete(`thumb_${photo.filename}`);
  await c.env.BUCKET.delete(`view_${photo.filename}`);
  await c.env.DB.prepare('DELETE FROM photos WHERE id = ?').bind(id).run();
  await c.env.DB.prepare('INSERT OR IGNORE INTO deleted_photos (id, timestamp) VALUES (?, ?)').bind(id, Date.now()).run();
  // nowfrog patch (B30): drop the edge-cached copies too, so a deleted photo stops being served
  c.executionCtx.waitUntil(purgeCached(c.req.url, photo.filename));
  return c.json({ success: true });
});

// Settings
app.get('/api/settings/:key', async (c) => {
  const key = c.req.param('key');
  const row = await c.env.DB.prepare('SELECT value, timestamp FROM settings WHERE key = ?').bind(key).first<{value: string; timestamp: number}>();
  return c.json({ value: row?.value || null, timestamp: row?.timestamp || 0 });
});
app.put('/api/settings/:key', async (c) => {
  const key = c.req.param('key');
  const { value, timestamp } = await c.req.json();
  const ts = timestamp || Date.now();
  await c.env.DB.prepare('INSERT OR REPLACE INTO settings (key, value, timestamp) VALUES (?, ?, ?)').bind(key, value, ts).run();
  return c.json({ success: true });
});

// Get Deleted
app.get('/api/photos/deleted', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT * FROM deleted_photos').all();
  return c.json(results);
});

// Post Deleted
app.post('/api/photos/deleted', async (c) => {
  const { id, timestamp } = await c.req.json();
  await c.env.DB.prepare('INSERT OR IGNORE INTO deleted_photos (id, timestamp) VALUES (?, ?)').bind(id, timestamp).run();
  return c.json({ success: true });
});

async function purgeCached(requestUrl: string, filename: string) {
  const cache = caches.default;
  const name = encodeURIComponent(filename);
  const keys = [`/photos/thumb/${name}?cv=${THUMB_CACHE_VERSION}`, `/photos/view/${name}?cv=${THUMB_CACHE_VERSION}`, `/photos/${name}`];
  await Promise.all(keys.map(k => cache.delete(new Request(new URL(k, requestUrl).toString()))));
}

// Auth check for photo routes (header or query param token)
// nowfrog patch (B18): the token may come as `Authorization: Bearer` (native app: no token in URLs, logs or
// caches) or, as before, `?token=` (PWA <img> tags and the PC sync). Unsafe file names are refused.
const photoAuth = async (c: any): Promise<boolean> => {
  const filename = c.req.param('filename');
  if (filename !== undefined && !isSafeFilename(filename)) return false;
  const header = c.req.header('Authorization') || '';
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : c.req.query('token');
  if (!token) return false;
  try {
    await verify(token, c.env.JWT_SECRET?.trim(), "HS256");
    return true;
  } catch (e) {
    return false;
  }
};

// Serve Thumbnails from R2 (with edge caching)
app.get('/photos/thumb/:filename', async (c) => {
  if (!await photoAuth(c)) return c.text('Unauthorized', 401);

  const filename = c.req.param('filename');
  const cache = caches.default;
  const cacheUrl = new URL(c.req.url);
  cacheUrl.search = `?cv=${THUMB_CACHE_VERSION}`;
  const cacheKey = new Request(cacheUrl.toString());

  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const headers = new Headers();
  let body: ReadableStream | ArrayBuffer;
  const thumb = await c.env.BUCKET.get(`thumb_${filename}`);
  if (thumb) {
    thumb.writeHttpMetadata(headers);
    headers.set('etag', thumb.httpEtag);
    body = thumb.body;
  } else {
    // No thumbnail yet (e.g. photo uploaded via API): generate and store it now
    const generated = await createThumb(c.env, filename);
    if (!generated) {
      // Last resort: serve the original, but never cache it under the thumbnail URL
      const original = await c.env.BUCKET.get(filename);
      if (!original) return c.text('Not found', 404);
      const fallbackHeaders = new Headers();
      original.writeHttpMetadata(fallbackHeaders);
      if (!fallbackHeaders.get('Content-Type')) fallbackHeaders.set('Content-Type', getMimeType(filename));
      fallbackHeaders.set('Cache-Control', 'no-store');
      return new Response(original.body, { headers: fallbackHeaders });
    }
    headers.set('Content-Type', 'image/jpeg');
    body = generated;
  }
  if (!headers.get('Content-Type')) headers.set('Content-Type', getMimeType(filename));
  headers.set('Cache-Control', 'public, max-age=604800, immutable');

  const response = new Response(body, { headers });
  c.executionCtx.waitUntil(cache.put(cacheKey, response.clone()));
  return response;
});

// Serve the display-sized copy for the viewer; falls back to the original if it cannot be made
app.get('/photos/view/:filename', async (c) => {
  if (!await photoAuth(c)) return c.text('Unauthorized', 401);

  const filename = c.req.param('filename');
  const cache = caches.default;
  const cacheUrl = new URL(c.req.url);
  cacheUrl.search = `?cv=${THUMB_CACHE_VERSION}`;
  const cacheKey = new Request(cacheUrl.toString());

  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const headers = new Headers();
  let body: ReadableStream | ArrayBuffer;
  const view = await c.env.BUCKET.get(`view_${filename}`);
  if (view) {
    view.writeHttpMetadata(headers);
    headers.set('etag', view.httpEtag);
    body = view.body;
  } else {
    const generated = await createViewImage(c.env, filename);
    if (!generated) {
      const original = await c.env.BUCKET.get(filename);
      if (!original) return c.text('Not found', 404);
      const fallbackHeaders = new Headers();
      original.writeHttpMetadata(fallbackHeaders);
      if (!fallbackHeaders.get('Content-Type')) fallbackHeaders.set('Content-Type', getMimeType(filename));
      fallbackHeaders.set('Cache-Control', 'no-store');
      return new Response(original.body, { headers: fallbackHeaders });
    }
    headers.set('Content-Type', 'image/jpeg');
    body = generated;
  }
  if (!headers.get('Content-Type')) headers.set('Content-Type', 'image/jpeg');
  headers.set('Cache-Control', 'public, max-age=604800, immutable');

  const response = new Response(body, { headers });
  c.executionCtx.waitUntil(cache.put(cacheKey, response.clone()));
  return response;
});

// Serve Photos Securely from R2 (with edge caching)
app.get('/photos/:filename', async (c) => {
  if (!await photoAuth(c)) return c.text('Unauthorized', 401);

  const filename = c.req.param('filename');
  const cache = caches.default;
  const cacheUrl = new URL(c.req.url);
  cacheUrl.search = '';
  const cacheKey = new Request(cacheUrl.toString());

  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const object = await c.env.BUCKET.get(filename);
  if (!object) return c.text('Not found', 404);

  const headers = new Headers();
  object.writeHttpMetadata(headers);
  if (!headers.get('Content-Type')) headers.set('Content-Type', getMimeType(filename));
  headers.set('etag', object.httpEtag);
  headers.set('Cache-Control', 'public, max-age=604800, immutable');

  const response = new Response(object.body, { headers });
  c.executionCtx.waitUntil(cache.put(cacheKey, response.clone()));
  return response;
});

export default app;