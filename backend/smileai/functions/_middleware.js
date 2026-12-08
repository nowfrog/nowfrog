// Auth middleware — protects /api/* and /media/* routes
// CORS restricted to project domain + localhost for sync
// nowfrog patch: exact origin match (bug 28), token salt (bug 14), shared token helpers.
import { makeToken, timingSafeEqual } from '../lib/token.js';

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

function getTokenFromRequest(request) {
  // Check Authorization header first (used by fetch/XHR calls and the nowfrog app)
  const authHeader = request.headers.get('Authorization') || '';
  if (authHeader.startsWith('Bearer ')) {
    const token = authHeader.slice(7);
    if (token) return token;
  }
  // Check query param (used by <video>/<img> src on iOS PWA where cookies fail)
  const url = new URL(request.url);
  const queryToken = url.searchParams.get('token');
  if (queryToken) return queryToken;
  // Fallback to cookie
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

  // Allow login endpoint without auth
  if (path === '/api/login') {
    const response = await context.next();
    return addCors(response, corsHeaders);
  }

  // Allow static public files (HTML, manifest, icons) — NOT /api/ or /media/
  if (!path.startsWith('/api/') && !path.startsWith('/media/')) {
    return context.next();
  }

  const token = getTokenFromRequest(context.request);
  const unauthorized = () => new Response(JSON.stringify({ error: 'Unauthorized' }), {
    status: 401,
    headers: { 'Content-Type': 'application/json', ...corsHeaders }
  });

  if (!token || !context.env.PASSWORD) return unauthorized();

  // Validate token (timing-safe comparison)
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
