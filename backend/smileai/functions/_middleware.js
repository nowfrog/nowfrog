// Auth middleware — protects /api/* and /media/* routes
// CORS restricted to project domain + localhost for sync
// nowfrog patch: exact origin match (bug 28); bug 14: required TOKEN_SALT secret, the long-lived token is accepted
// only from the Authorization header or the HttpOnly cookie (never from the URL), and media for <img>/<video>
// uses short-lived signed URLs (see lib/media-url.js).
import { isConfigured, makeToken, notConfigured, timingSafeEqual } from '../lib/token.js';
import { verifySignedMedia } from '../lib/media-url.js';

const PROJECT_ORIGIN = 'https://smile-ai.pages.dev';

export function isAllowedOrigin(origin) {
  // The production site, its preview deployments (<hash>.smile-ai.pages.dev) and the local app.
  return origin === PROJECT_ORIGIN
    || /^https:\/\/[a-z0-9-]+\.smile-ai\.pages\.dev$/.test(origin)
    || /^http:\/\/localhost(:\d+)?$/.test(origin);
}

function getCorsHeaders(request) {
  const origin = request.headers.get('Origin') || '';
  return {
    'Access-Control-Allow-Origin': isAllowedOrigin(origin) ? origin : PROJECT_ORIGIN,
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    'Vary': 'Origin',
  };
}

export function getTokenFromRequest(request) {
  // Authorization header (fetch/XHR calls, the PC sync, the nowfrog app)
  const authHeader = request.headers.get('Authorization') || '';
  if (authHeader.startsWith('Bearer ')) {
    const token = authHeader.slice(7);
    if (token) return token;
  }
  // HttpOnly cookie set at login (the web page). A `?token=` query parameter is ignored on purpose.
  const cookie = request.headers.get('Cookie') || '';
  const match = cookie.match(/(?:^|;\s*)smile_token=([^;]+)/);
  return match ? match[1] : '';
}

const COOKIE_OPTS = 'HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=31536000';

export async function onRequest(context) {
  const url = new URL(context.request.url);
  const path = url.pathname;
  const corsHeaders = getCorsHeaders(context.request);

  // Handle CORS preflight
  if (context.request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders });
  }

  // Allow login endpoint without auth (it checks the configuration itself)
  if (path === '/api/login') {
    const response = await context.next();
    return addCors(response, corsHeaders);
  }

  // Allow static public files (HTML, manifest, icons) — NOT /api/ or /media/
  if (!path.startsWith('/api/') && !path.startsWith('/media/')) {
    return context.next();
  }

  // Fail closed: without PASSWORD and TOKEN_SALT nothing protected is served.
  if (!isConfigured(context.env)) return notConfigured(corsHeaders);

  const unauthorized = () => new Response(JSON.stringify({ error: 'Unauthorized' }), {
    status: 401,
    headers: { 'Content-Type': 'application/json', ...corsHeaders }
  });

  // A signed URL (the web page's <img>/<video>): valid only for GET of exactly its /media/ key, until it expires.
  if (path.startsWith('/media/') && url.searchParams.has('sig')) {
    if (context.request.method !== 'GET') return unauthorized();
    let key;
    try {
      key = decodeURIComponent(path.slice('/media/'.length));
    } catch {
      return unauthorized();
    }
    if (!(await verifySignedMedia(context.env, key, url))) return unauthorized();
    return addCors(await context.next(), corsHeaders);
  }

  // Everything else: the long-lived token, from the Authorization header or the HttpOnly cookie only.
  const token = getTokenFromRequest(context.request);
  if (!token) return unauthorized();
  const expected = await makeToken(context.env.PASSWORD, context.env);
  if (!timingSafeEqual(token, expected)) return unauthorized();

  const response = await context.next();
  const newResponse = addCors(response, corsHeaders);
  // Refresh auth cookie on API requests (not media — to preserve browser caching)
  if (path.startsWith('/api/')) {
    newResponse.headers.set('Set-Cookie', `smile_token=${token}; ${COOKIE_OPTS}`);
  }
  return newResponse;
}

function addCors(response, corsHeaders) {
  const newResponse = new Response(response.body, response);
  for (const [k, v] of Object.entries(corsHeaders)) {
    newResponse.headers.set(k, v);
  }
  return newResponse;
}
