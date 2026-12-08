// Serve files from R2 — handles /media/ai/filename.jpg, /media/tiky/video.mp4 etc.
// nowfrog patch: authenticated media is `private` (shared caches must not keep it, bug 14);
// a malformed %-escape is a 400 instead of an exception.

export async function onRequestGet(context) {
  const url = new URL(context.request.url);
  // path after /media/ — decode %20 etc. to match R2 keys with spaces
  let key;
  try {
    key = decodeURIComponent(url.pathname.replace('/media/', ''));
  } catch {
    return new Response('Bad path', { status: 400 });
  }

  if (!key) {
    return new Response('Not found', { status: 404 });
  }

  const { R2 } = context.env;
  const reqHeaders = context.request.headers;

  // Browser already has this exact object cached
  const ifNoneMatch = reqHeaders.get('If-None-Match');
  if (ifNoneMatch) {
    const head = await R2.head(key);
    if (!head) return new Response('Not found', { status: 404 });
    if (ifNoneMatch.replace(/^W\//, '') === `"${head.etag}"`) {
      return new Response(null, { status: 304, headers: baseHeaders(head) });
    }
  }

  // One R2 round-trip per request: R2 parses the Range header itself
  // (bytes=a-b, bytes=a-, bytes=-suffix) and returns size + metadata with the body.
  const range = reqHeaders.get('Range');
  let object;
  try {
    object = await R2.get(key, range ? { range: reqHeaders } : undefined);
  } catch {
    // Unsatisfiable/malformed range
    const head = await R2.head(key);
    if (!head) return new Response('Not found', { status: 404 });
    return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${head.size}` } });
  }

  if (!object) {
    return new Response('Not found', { status: 404 });
  }

  const headers = baseHeaders(object);

  if (range && object.range) {
    const offset = object.range.offset ?? (object.size - object.range.suffix);
    const length = object.range.length ?? (object.size - offset);
    headers.set('Content-Range', `bytes ${offset}-${offset + length - 1}/${object.size}`);
    headers.set('Content-Length', length);
    return new Response(object.body, { status: 206, headers });
  }

  // Full file — streamed, the browser can start playing while downloading
  headers.set('Content-Length', object.size);
  return new Response(object.body, { headers });
}

function baseHeaders(object) {
  const headers = new Headers();
  headers.set('Content-Type', object.httpMetadata?.contentType || 'application/octet-stream');
  headers.set('Cache-Control', 'private, max-age=86400, immutable');
  headers.set('Accept-Ranges', 'bytes');
  if (object.etag) headers.set('ETag', `"${object.etag}"`);
  return headers;
}
