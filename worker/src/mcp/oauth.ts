import { Hono } from "hono";
import { AuthEnv, isLocked, recordFailure, tokenKey, verifyPassword } from "../auth";
import { b64url, bodyText, constantEqual, escapeHTML, fromB64url, hmac, listKeys, randomId, readJSON, sha256, sha256Hex, writeJSON } from "./util";

/**
 * OAuth 2.1 authorization server for the Claude connector (Claude custom connectors: DCR, PKCE S256, public clients,
 * rotating refresh tokens). The consent page asks for Andrea's nowfrog password, the same one the app uses.
 * State lives in R2 under `mcp/`: clients, single-use codes (hashed), grants (refresh token hashed). Access tokens
 * are HMAC-signed with a key that differs from the app's, carry the grant id, and are checked against the grant on
 * every call, so revoking a grant in the app cuts Claude off at once.
 */

export type OAuthEnv = AuthEnv & { BACKUP: R2Bucket };

export const ACCESS_TTL_S = 3600;
const CODE_TTL_MS = 5 * 60_000;
const REFRESH_IDLE_MS = 90 * 86_400_000;
const MAX_CLIENTS = 100;
const MAX_GRANTS = 20;
const MAX_REGISTER_BODY = 8_000;
export const SCOPE = "nowfrog";

const CLIENTS = "mcp/clients/";
const CODES = "mcp/codes/";
export const GRANTS = "mcp/grants/";

export interface OAuthClient {
  client_id: string;
  client_name: string;
  redirect_uris: string[];
  created_at: string;
}

export interface Grant {
  id: string;
  clientId: string;
  clientName: string;
  scope: string;
  createdAt: string;
  lastUsedAt: string;
  refreshedAt: string;
  refreshHash: string;
  prevRefreshHash?: string;
  /** HMAC of the grant id under the current password/secret: a password change makes every grant invalid. */
  epoch?: string;
}

interface CodeRecord {
  clientId: string;
  redirectUri: string;
  challenge: string;
  scope: string;
  exp: number;
}

export function origin(url: string): string {
  return new URL(url).origin;
}

export function mcpURL(url: string): string {
  return `${origin(url)}/mcp`;
}

export function resourceMetadataURL(url: string): string {
  return `${origin(url)}/.well-known/oauth-protected-resource/mcp`;
}

// MARK: redirect URIs

const HOSTED = ["https://claude.ai/api/mcp/auth_callback", "https://claude.com/api/mcp/auth_callback"];

function isLoopback(u: URL): boolean {
  return u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1" || u.hostname === "[::1]");
}

/** Only Claude's hosted callback and loopback redirects (Claude Code) may be registered: a single-user server. */
export function allowedRedirect(raw: string): boolean {
  if (HOSTED.includes(raw)) return true;
  try {
    const u = new URL(raw);
    return isLoopback(u) && !u.hash && !u.username && !u.password;
  } catch {
    return false;
  }
}

/** Exact match, except loopback redirects whose port is ignored (RFC 8252 §7.3). */
export function redirectMatches(registered: string[], given: string): boolean {
  if (registered.includes(given)) return true;
  let g: URL;
  try {
    g = new URL(given);
  } catch {
    return false;
  }
  if (!isLoopback(g)) return false;
  return registered.some((r) => {
    try {
      const u = new URL(r);
      return isLoopback(u) && u.hostname === g.hostname && u.pathname === g.pathname && u.search === g.search;
    } catch {
      return false;
    }
  });
}

// MARK: tokens

async function epochOf(env: AuthEnv, grantId: string): Promise<string> {
  return b64url(await hmac(`mcp-epoch|${tokenKey(env)}`, grantId));
}

/** The grant if it belongs to the current password epoch; a grant from an older epoch is deleted. */
async function liveGrant(env: OAuthEnv, grantId: string): Promise<Grant | null> {
  const g = await readJSON<Grant>(env.BACKUP, GRANTS + grantId + ".json");
  if (!g) return null;
  if (!g.epoch || g.epoch !== (await epochOf(env, g.id))) {
    await revokeGrant(env.BACKUP, g.id);
    return null;
  }
  return g;
}

function accessKey(env: AuthEnv): string {
  return `mcp-access|${tokenKey(env)}`;
}

export async function issueAccess(env: AuthEnv, grantId: string, now = Date.now()): Promise<string> {
  const body = b64url(new TextEncoder().encode(JSON.stringify({ g: grantId, exp: now + ACCESS_TTL_S * 1000, k: "mcp" })));
  return `${body}.${b64url(await hmac(accessKey(env), body))}`;
}

/** The grant behind a valid, unexpired access token whose grant still exists; null otherwise. */
export async function verifyAccess(env: OAuthEnv, token: string, now = Date.now()): Promise<Grant | null> {
  const [body, sig, extra] = token.split(".");
  if (!body || !sig || extra !== undefined) return null;
  try {
    if (!constantEqual(await hmac(accessKey(env), body), fromB64url(sig))) return null;
    const p = JSON.parse(new TextDecoder().decode(fromB64url(body))) as { g?: unknown; exp?: unknown; k?: unknown };
    if (p.k !== "mcp" || typeof p.g !== "string" || typeof p.exp !== "number" || p.exp <= now) return null;
    if (!/^[\w-]{10,64}$/.test(p.g)) return null;
    return await liveGrant(env, p.g);
  } catch {
    return null;
  }
}

async function newRefresh(grantId: string): Promise<{ token: string; hash: string }> {
  const secret = randomId(32);
  return { token: `${grantId}.${secret}`, hash: await sha256Hex(secret) };
}

async function tokenResponse(env: OAuthEnv, grant: Grant, refresh: string): Promise<Response> {
  return new Response(JSON.stringify({
    access_token: await issueAccess(env, grant.id),
    token_type: "Bearer",
    expires_in: ACCESS_TTL_S,
    refresh_token: refresh,
    scope: grant.scope,
  }), { headers: { "Content-Type": "application/json", "Cache-Control": "no-store", Pragma: "no-cache" } });
}

function oauthError(error: string, description: string, status = 400): Response {
  return new Response(JSON.stringify({ error, error_description: description }), {
    status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// MARK: grants (also used by the app's Settings)

export async function listGrants(bucket: R2Bucket): Promise<Grant[]> {
  const out: Grant[] = [];
  for (const k of await listKeys(bucket, GRANTS, 200)) {
    const g = await readJSON<Grant>(bucket, k);
    if (g) out.push(g);
  }
  return out.sort((a, b) => (a.createdAt < b.createdAt ? 1 : -1));
}

/** Records that a grant was used, at most every 10 minutes (shown as "last used" in the app). */
export async function writeGrantUse(bucket: R2Bucket, grant: Grant, now = Date.now()): Promise<void> {
  if (now - Date.parse(grant.lastUsedAt) < 10 * 60_000) return;
  const fresh = await readJSON<Grant>(bucket, GRANTS + grant.id + ".json");
  if (fresh) await writeJSON(bucket, GRANTS + grant.id + ".json", { ...fresh, lastUsedAt: new Date(now).toISOString() });
}

export async function revokeGrant(bucket: R2Bucket, id: string): Promise<void> {
  if (/^[\w-]{10,64}$/.test(id)) await bucket.delete(GRANTS + id + ".json");
}

async function createGrant(env: OAuthEnv, client: OAuthClient, scope: string): Promise<{ grant: Grant; refresh: string }> {
  const existing = await listGrants(env.BACKUP);
  if (existing.length >= MAX_GRANTS) {
    const oldest = [...existing].sort((a, b) => (a.lastUsedAt < b.lastUsedAt ? -1 : 1));
    for (const g of oldest.slice(0, existing.length - MAX_GRANTS + 1)) await revokeGrant(env.BACKUP, g.id);
  }
  const id = randomId(18);
  const r = await newRefresh(id);
  const now = new Date().toISOString();
  const grant: Grant = {
    id, clientId: client.client_id, clientName: client.client_name, scope, createdAt: now, lastUsedAt: now, refreshedAt: now,
    refreshHash: r.hash, epoch: await epochOf(env, id),
  };
  await writeJSON(env.BACKUP, GRANTS + id + ".json", grant);
  return { grant, refresh: r.token };
}

// MARK: authorize page

interface AuthorizeParams {
  client: OAuthClient;
  redirectUri: string;
  challenge: string;
  state: string;
  scope: string;
}

async function getClient(bucket: R2Bucket, id: string): Promise<OAuthClient | null> {
  if (!/^[\w-]{16,64}$/.test(id)) return null;
  return readJSON<OAuthClient>(bucket, CLIENTS + id + ".json");
}

/** Validates an authorization request; a string is an error to show (never a redirect to an unchecked URI). */
async function checkAuthorize(env: OAuthEnv, p: Record<string, string>, url: string): Promise<AuthorizeParams | string> {
  const client = await getClient(env.BACKUP, p.client_id ?? "");
  if (!client) return "Unknown client. Remove the connector in Claude and add it again.";
  const redirectUri = p.redirect_uri ?? "";
  if (!redirectMatches(client.redirect_uris, redirectUri)) return "The redirect address is not registered for this client.";
  if (p.response_type !== "code") return "Only response_type=code is supported.";
  if (p.code_challenge_method !== "S256" || !/^[\w-]{43,128}$/.test(p.code_challenge ?? "")) return "PKCE with S256 is required.";
  if (p.resource && p.resource !== mcpURL(url)) return "Unknown resource.";
  const scope = SCOPE;
  return { client, redirectUri, challenge: p.code_challenge, state: (p.state ?? "").slice(0, 1000), scope };
}

const PAGE_HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  "X-Frame-Options": "DENY",
  "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https://claude.ai https://claude.com http://localhost:* http://127.0.0.1:*; frame-ancestors 'none'",
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
};

function page(title: string, body: string, status = 200): Response {
  const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHTML(title)}</title><style>
body{font:16px -apple-system,system-ui,sans-serif;background:#0b1410;color:#e9f3ec;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0}
main{max-width:380px;padding:28px;background:#14231b;border-radius:20px;box-shadow:0 10px 40px #0008}
h1{font-size:22px;margin:0 0 8px}p{color:#b7c9bd;line-height:1.4}.host{color:#fff;font-weight:600}
input[type=password]{width:100%;box-sizing:border-box;padding:12px;border-radius:12px;border:1px solid #2f4a3a;background:#0b1410;color:#fff;font-size:16px;margin:8px 0 16px}
.row{display:flex;gap:10px}button{flex:1;padding:12px;border-radius:12px;border:0;font-size:16px;font-weight:600}
.allow{background:#4cc36f;color:#06210f}.deny{background:#2a3b31;color:#e9f3ec}.err{color:#ff8a80}</style></head>
<body><main>${body}</main></body></html>`;
  return new Response(html, { status, headers: PAGE_HEADERS });
}

function consent(p: AuthorizeParams, raw: Record<string, string>, error = "", status = 200): Response {
  const host = new URL(p.redirectUri).host;
  const hidden = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state", "scope", "resource"]
    .filter((k) => raw[k] !== undefined)
    .map((k) => `<input type="hidden" name="${k}" value="${escapeHTML(raw[k])}">`).join("");
  const loopback = isLoopback(new URL(p.redirectUri))
    ? `<p class="err">This sends access to a program on this computer (${escapeHTML(host)}). Allow it only if you just started it.</p>` : "";
  return page("Connect nowfrog", `<h1>Connect nowfrog</h1>
<p><span class="host">${escapeHTML(p.client.client_name)}</span> wants to use nowfrog for you. After you allow it, access goes to <span class="host">${escapeHTML(host)}</span>.</p>
<p>It can read your library, Social, RSS and Shop, and make small changes (watchlist, ratings, reading progress, drafts). Publishing and deleting always ask you again. Your Journal is never shared. You can revoke it in nowfrog → Settings → Claude.</p>
${loopback}${error ? `<p class="err">${escapeHTML(error)}</p>` : ""}
<form method="post" action="/oauth/authorize">${hidden}
<label for="pw">nowfrog password</label><input id="pw" type="password" name="password" autocomplete="current-password" autofocus>
<div class="row"><button class="deny" name="decision" value="deny">Deny</button><button class="allow" name="decision" value="allow">Allow</button></div>
</form>`, status);
}

function redirect(to: string, params: Record<string, string>): Response {
  const u = new URL(to);
  for (const [k, v] of Object.entries(params)) if (v) u.searchParams.set(k, v);
  return new Response(null, { status: 302, headers: { Location: u.toString(), "Cache-Control": "no-store" } });
}

// MARK: routes

export const oauth = new Hono<{ Bindings: OAuthEnv }>();

oauth.get("/.well-known/oauth-protected-resource/mcp", (c) => c.json(protectedResource(c.req.url)));
oauth.get("/.well-known/oauth-protected-resource", (c) => c.json(protectedResource(c.req.url)));

function protectedResource(url: string) {
  return {
    resource: mcpURL(url),
    authorization_servers: [origin(url)],
    scopes_supported: [SCOPE],
    bearer_methods_supported: ["header"],
    resource_name: "nowfrog",
  };
}

oauth.get("/.well-known/oauth-authorization-server", (c) => {
  const o = origin(c.req.url);
  return c.json({
    issuer: o,
    authorization_endpoint: `${o}/oauth/authorize`,
    token_endpoint: `${o}/oauth/token`,
    registration_endpoint: `${o}/oauth/register`,
    revocation_endpoint: `${o}/oauth/revoke`,
    response_types_supported: ["code"],
    grant_types_supported: ["authorization_code", "refresh_token"],
    code_challenge_methods_supported: ["S256"],
    token_endpoint_auth_methods_supported: ["none"],
    revocation_endpoint_auth_methods_supported: ["none"],
    scopes_supported: [SCOPE],
    service_documentation: `${o}/oauth/about`,
  });
});

oauth.get("/oauth/about", () => page("nowfrog connector", "<h1>nowfrog connector</h1><p>Andrea's personal nowfrog server. Add <span class=\"host\">/mcp</span> on this host as a custom connector in Claude.</p>"));

oauth.post("/oauth/register", async (c) => {
  const text = await bodyText(c.req.raw, MAX_REGISTER_BODY);
  if (text === null) return oauthError("invalid_client_metadata", "Body too large");
  let meta: { redirect_uris?: unknown; client_name?: unknown; token_endpoint_auth_method?: unknown };
  try {
    meta = JSON.parse(text);
  } catch {
    return oauthError("invalid_client_metadata", "Expected JSON");
  }
  const uris = Array.isArray(meta.redirect_uris) ? meta.redirect_uris.filter((u): u is string => typeof u === "string") : [];
  if (uris.length === 0 || uris.length > 5 || uris.some((u) => u.length > 300 || !allowedRedirect(u))) {
    return oauthError("invalid_redirect_uri", "Only Claude's callback or a loopback address can be registered");
  }
  if (meta.token_endpoint_auth_method !== undefined && meta.token_endpoint_auth_method !== "none") {
    return oauthError("invalid_client_metadata", "Only public clients (token_endpoint_auth_method none) are supported");
  }
  const name = typeof meta.client_name === "string" && meta.client_name.trim() ? meta.client_name.trim().slice(0, 80) : "MCP client";
  await pruneClients(c.env.BACKUP);
  const client: OAuthClient = { client_id: randomId(18), client_name: name, redirect_uris: uris, created_at: new Date().toISOString() };
  await writeJSON(c.env.BACKUP, CLIENTS + client.client_id + ".json", client);
  return c.json({
    ...client,
    client_id_issued_at: Math.floor(Date.now() / 1000),
    token_endpoint_auth_method: "none",
    grant_types: ["authorization_code", "refresh_token"],
    response_types: ["code"],
  }, 201, { "Cache-Control": "no-store" });
});

/** Claude registers a client on each fresh connection: keep the list bounded, never dropping one a grant uses. */
async function pruneClients(bucket: R2Bucket): Promise<void> {
  const keys = await listKeys(bucket, CLIENTS, 1000);
  if (keys.length < MAX_CLIENTS) return;
  const used = new Set((await listGrants(bucket)).map((g) => g.clientId));
  const clients: OAuthClient[] = [];
  for (const k of keys) {
    const cl = await readJSON<OAuthClient>(bucket, k);
    if (cl && !used.has(cl.client_id)) clients.push(cl);
  }
  clients.sort((a, b) => (a.created_at < b.created_at ? -1 : 1));
  for (const cl of clients.slice(0, keys.length - MAX_CLIENTS + 10)) await bucket.delete(CLIENTS + cl.client_id + ".json");
}

oauth.get("/oauth/authorize", async (c) => {
  const raw = Object.fromEntries(new URL(c.req.url).searchParams);
  const p = await checkAuthorize(c.env, raw, c.req.url);
  if (typeof p === "string") return page("Can't connect", `<h1>Can't connect</h1><p class="err">${escapeHTML(p)}</p>`, 400);
  return consent(p, raw);
});

oauth.post("/oauth/authorize", async (c) => {
  const text = await bodyText(c.req.raw, 16_000);
  if (text === null) return page("Can't connect", "<h1>Can't connect</h1>", 400);
  const raw = Object.fromEntries(new URLSearchParams(text));
  const p = await checkAuthorize(c.env, raw, c.req.url);
  if (typeof p === "string") return page("Can't connect", `<h1>Can't connect</h1><p class="err">${escapeHTML(p)}</p>`, 400);
  const iss = origin(c.req.url);
  if (raw.decision !== "allow") return redirect(p.redirectUri, { error: "access_denied", state: p.state, iss });
  const ip = c.req.header("CF-Connecting-IP") ?? "unknown";
  if (isLocked(ip)) return consent(p, raw, "Too many attempts. Try again in 15 minutes.", 429);
  if (!(await verifyPassword(raw.password ?? "", c.env.NOWFROG_PASSWORD_HASH))) {
    recordFailure(ip);
    return consent(p, raw, "Wrong password.", 401);
  }
  const code = randomId(32);
  const rec: CodeRecord = { clientId: p.client.client_id, redirectUri: p.redirectUri, challenge: p.challenge, scope: p.scope, exp: Date.now() + CODE_TTL_MS };
  await writeJSON(c.env.BACKUP, CODES + (await sha256Hex(code)) + ".json", rec);
  return redirect(p.redirectUri, { code, state: p.state, iss });
});

oauth.post("/oauth/token", async (c) => {
  const text = await bodyText(c.req.raw, 16_000);
  if (text === null) return oauthError("invalid_request", "Body too large");
  const type = c.req.header("Content-Type") ?? "";
  let f: Record<string, string>;
  try {
    f = type.includes("application/json") ? (JSON.parse(text) as Record<string, string>) : Object.fromEntries(new URLSearchParams(text));
  } catch {
    return oauthError("invalid_request", "Unreadable body");
  }
  if (f.grant_type === "authorization_code") return exchangeCode(c.env, f, c.req.url);
  if (f.grant_type === "refresh_token") return refresh(c.env, f);
  return oauthError("unsupported_grant_type", "Use authorization_code or refresh_token");
});

async function exchangeCode(env: OAuthEnv, f: Record<string, string>, url: string): Promise<Response> {
  const code = f.code ?? "";
  if (!/^[\w-]{20,100}$/.test(code)) return oauthError("invalid_grant", "Unknown code");
  const key = CODES + (await sha256Hex(code)) + ".json";
  const rec = await readJSON<CodeRecord>(env.BACKUP, key);
  await env.BACKUP.delete(key); // single use, even when the exchange below fails
  if (!rec || rec.exp < Date.now()) return oauthError("invalid_grant", "Unknown or expired code");
  if (f.client_id !== rec.clientId || f.redirect_uri !== rec.redirectUri) return oauthError("invalid_grant", "Client or redirect mismatch");
  if (f.resource && f.resource !== mcpURL(url)) return oauthError("invalid_target", "Unknown resource");
  const verifier = f.code_verifier ?? "";
  if (!/^[A-Za-z0-9._~-]{43,128}$/.test(verifier) || b64url(await sha256(verifier)) !== rec.challenge) {
    return oauthError("invalid_grant", "PKCE verification failed");
  }
  const client = await getClient(env.BACKUP, rec.clientId);
  if (!client) return oauthError("invalid_grant", "Unknown client");
  const { grant, refresh: r } = await createGrant(env, client, rec.scope);
  return tokenResponse(env, grant, r);
}

async function refresh(env: OAuthEnv, f: Record<string, string>): Promise<Response> {
  const [gid, secret, extra] = (f.refresh_token ?? "").split(".");
  if (!gid || !secret || extra !== undefined || !/^[\w-]{10,64}$/.test(gid)) return oauthError("invalid_grant", "Unknown refresh token");
  const grant = await liveGrant(env, gid);
  if (!grant) return oauthError("invalid_grant", "Revoked");
  if (!f.client_id || f.client_id !== grant.clientId) return oauthError("invalid_grant", "Client mismatch");
  if (Date.now() - Date.parse(grant.refreshedAt) > REFRESH_IDLE_MS) {
    await revokeGrant(env.BACKUP, gid);
    return oauthError("invalid_grant", "Expired");
  }
  const h = await sha256Hex(secret);
  if (h !== grant.refreshHash) {
    if (h === grant.prevRefreshHash) {
      // A rotated token came back: it was stolen or replayed. Kill the grant (OAuth 2.1 refresh token reuse detection).
      await revokeGrant(env.BACKUP, gid);
      return oauthError("invalid_grant", "Refresh token already used; access revoked");
    }
    return oauthError("invalid_grant", "Unknown refresh token");
  }
  const r = await newRefresh(gid);
  const now = new Date().toISOString();
  const next: Grant = { ...grant, prevRefreshHash: grant.refreshHash, refreshHash: r.hash, refreshedAt: now, lastUsedAt: now };
  await writeJSON(env.BACKUP, GRANTS + gid + ".json", next);
  return tokenResponse(env, next, r.token);
}

oauth.post("/oauth/revoke", async (c) => {
  const text = (await bodyText(c.req.raw, 16_000)) ?? "";
  const t = new URLSearchParams(text).get("token") ?? "";
  const [a] = t.split(".");
  const access = await verifyAccess(c.env, t);
  if (access) await revokeGrant(c.env.BACKUP, access.id);
  else if (a && /^[\w-]{10,64}$/.test(a)) {
    const g = await readJSON<Grant>(c.env.BACKUP, GRANTS + a + ".json");
    const secret = t.split(".")[1] ?? "";
    if (g && secret && (await sha256Hex(secret)) === g.refreshHash) await revokeGrant(c.env.BACKUP, a);
  }
  return c.body(null, 200);
});
