/**
 * Cloudflare Pages middleware — server-side cookie gate.
 * Blocks all content until the user authenticates.
 *
 * Required env vars (set in Cloudflare Pages dashboard):
 *   APP_PASSWORD  — the login password
 *   JWT_SECRET    — same secret used by the backend Worker
 *   SESSION_SECRET — optional (nowfrog patch, B15): HMAC key for the cookie; APP_PASSWORD is used when unset
 *   API_URL       — backend Worker URL (the workers.dev address of the ExploreIT Worker)
 */

const SESSION_DAYS = 30;
const RENEW_BELOW_DAYS = 23;
const COOKIE_NAME = 'ei_session';

// ---- Crypto helpers ----

// nowfrog patch (B15): the cookie is an HMAC-SHA-256 of the expiry, not a plain hash of a string holding the
// password. Cookies signed the old way stop working once: the user enters the password one more time.
async function signSession(secret, expiry) {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key, enc.encode(`eisession:${expiry}`));
  return Array.from(new Uint8Array(mac)).map(b => b.toString(16).padStart(2, '0')).join('');
}

function sessionSecret(env) {
  return env.SESSION_SECRET || env.APP_PASSWORD;
}

// Compares two strings in time that does not depend on where they differ.
async function sameText(a, b) {
  const enc = new TextEncoder();
  const [x, y] = await Promise.all([crypto.subtle.digest('SHA-256', enc.encode(a)), crypto.subtle.digest('SHA-256', enc.encode(b))]);
  const u = new Uint8Array(x), v = new Uint8Array(y);
  let diff = 0;
  for (let i = 0; i < u.length; i++) diff |= u[i] ^ v[i];
  return diff === 0;
}

async function createSession(secret) {
  const maxAge = SESSION_DAYS * 24 * 60 * 60;
  const expiry = Math.floor(Date.now() / 1000) + maxAge;
  const sig = await signSession(secret, expiry);
  return { value: `${expiry}.${sig}`, maxAge };
}

async function verifySession(cookie, secret) {
  const dot = cookie.indexOf('.');
  if (dot === -1) return false;
  const expiry = parseInt(cookie.slice(0, dot));
  const sig = cookie.slice(dot + 1);
  if (isNaN(expiry) || Date.now() / 1000 > expiry) return false;
  return sameText(sig, await signSession(secret, expiry));
}

function getCookieValue(header, name) {
  const match = header.match(new RegExp(`(?:^|;\\s*)${name}=([^;]*)`));
  return match ? match[1] : null;
}

// ---- Login page HTML ----

function loginPage() {
  return new Response(`<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>ExploreIT</title>
<link rel="manifest" href="/manifest.webmanifest">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/favicon.svg">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="ExploreIT">
<meta name="theme-color" content="#0f172a">
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{min-height:100dvh;display:flex;align-items:center;justify-content:center;
background:#0f172a;color:#e2e8f0;font-family:-apple-system,system-ui,sans-serif}
.c{background:#1e293b;padding:2rem;border-radius:1rem;width:90%;max-width:360px;text-align:center}
h1{font-size:1.5rem;margin-bottom:1.5rem}
input{width:100%;padding:.75rem 1rem;border:1px solid #334155;border-radius:.5rem;
background:#0f172a;color:#e2e8f0;font-size:1rem;margin-bottom:1rem;outline:none}
input:focus{border-color:#6366f1}
button{width:100%;padding:.75rem;border:none;border-radius:.5rem;
background:#6366f1;color:#fff;font-size:1rem;cursor:pointer;font-weight:600}
button:hover{background:#4f46e5}
.e{color:#f87171;margin-top:.75rem;font-size:.875rem;min-height:1.25rem}
</style></head><body>
<div class="c">
<h1>ExploreIT</h1>
<form id="f"><input type="password" id="p" placeholder="Password" autofocus autocomplete="current-password">
<button type="submit">Enter</button></form>
<p class="e" id="e"></p>
</div>
<script>
document.getElementById('f').onsubmit=async e=>{
e.preventDefault();const p=document.getElementById('p').value;
const r=await fetch('/_auth/login',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({password:p})});
if(r.ok){const d=await r.json();if(d.token)localStorage.setItem('exploreit_token',d.token);location.reload()}
else{document.getElementById('e').textContent='Wrong password';document.getElementById('p').value='';document.getElementById('p').focus()}
};
</script></body></html>`, { headers: { 'Content-Type': 'text/html;charset=utf-8' } });
}

// ---- Main middleware ----

export async function onRequest(context) {
  const { request, next, env } = context;
  const url = new URL(request.url);

  // Handle login POST
  if (url.pathname === '/_auth/login' && request.method === 'POST') {
    let password = '';
    try { ({ password } = await request.json()); } catch (_) { password = ''; }
    if (typeof password !== 'string' || !password || !env.APP_PASSWORD || !(await sameText(password, env.APP_PASSWORD))) {
      // nowfrog patch (B15): slow down guessing like the Worker does
      await new Promise(r => setTimeout(r, 2000));
      return new Response(JSON.stringify({ error: 'Wrong password' }), {
        status: 401,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const session = await createSession(sessionSecret(env));

    // Also fetch JWT from backend so the app works without double login
    let token = null;
    if (env.API_URL) {
      try {
        const apiRes = await fetch(`${env.API_URL}/api/auth/login`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ password }),
        });
        if (apiRes.ok) {
          const data = await apiRes.json();
          token = data.token;
        }
      } catch (_) { /* backend unreachable — user can login from the app later */ }
    }

    return new Response(JSON.stringify({ ok: true, token }), {
      headers: {
        'Content-Type': 'application/json',
        'Set-Cookie': `${COOKIE_NAME}=${session.value}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${session.maxAge}`,
      },
    });
  }

  // PWA assets pass through (iOS needs these for home screen icons)
  if (/^\/(manifest\.webmanifest|manifest\.json|sw\.js|registerSW\.js|workbox-.*\.js|favicon\.svg|icons\.svg|profileicon\.jpg)$/.test(url.pathname)) {
    return next();
  }

  // Check session cookie for all other requests
  const cookies = request.headers.get('Cookie') || '';
  const session = getCookieValue(cookies, COOKIE_NAME);
  if (session && await verifySession(session, sessionSecret(env))) {
    // Sliding session, same rule as the app's token: once a week old it is pushed back to
    // 30 days, so only a site left unvisited for that long asks for the password again
    const expiry = parseInt(session.slice(0, session.indexOf('.')));
    const response = await next();
    if (expiry - Date.now() / 1000 > RENEW_BELOW_DAYS * 24 * 60 * 60) return response;

    const renewed = await createSession(sessionSecret(env));
    const withCookie = new Response(response.body, response);
    withCookie.headers.append('Set-Cookie', `${COOKIE_NAME}=${renewed.value}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${renewed.maxAge}`);
    return withCookie;
  }

  // Not authenticated — serve login page
  return loginPage();
}
