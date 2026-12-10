import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { token as appToken } from "./helpers";
import { CLAUDE_CB, ORIGIN, admin, authorize, call, connect, form, pkce, register, rpc } from "./mcp-helpers";

describe("OAuth discovery", () => {
  it("answers an unauthenticated MCP call with 401 and the resource metadata pointer", async () => {
    const r = await call("/mcp", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
    expect(r.status).toBe(401);
    expect(r.headers.get("WWW-Authenticate")).toBe(
      `Bearer resource_metadata="${ORIGIN}/.well-known/oauth-protected-resource/mcp"`);
    expect((await call("/mcp")).status).toBe(401);
    const bad = await call("/mcp", { method: "POST", headers: { Authorization: "Bearer a.b" }, body: "{}" });
    expect(bad.headers.get("WWW-Authenticate")).toContain('error="invalid_token"');
  });

  it("serves protected resource metadata whose resource is the MCP URL", async () => {
    for (const p of ["/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource"]) {
      const r = await call(p);
      expect(r.status, p).toBe(200);
      const m = (await r.json()) as Record<string, unknown>;
      expect(m.resource).toBe(`${ORIGIN}/mcp`);
      expect(m.authorization_servers).toEqual([ORIGIN]);
    }
  });

  it("serves authorization server metadata with DCR and S256 PKCE", async () => {
    const m = (await (await call("/.well-known/oauth-authorization-server")).json()) as Record<string, unknown>;
    expect(m.issuer).toBe(ORIGIN);
    expect(m.authorization_endpoint).toBe(`${ORIGIN}/oauth/authorize`);
    expect(m.token_endpoint).toBe(`${ORIGIN}/oauth/token`);
    expect(m.registration_endpoint).toBe(`${ORIGIN}/oauth/register`);
    expect(m.code_challenge_methods_supported).toEqual(["S256"]);
    expect(m.token_endpoint_auth_methods_supported).toEqual(["none"]);
    expect(m.grant_types_supported).toEqual(["authorization_code", "refresh_token"]);
  });
});

describe("dynamic client registration", () => {
  it("registers Claude's callback and refuses other hosts", async () => {
    expect(await register()).toMatch(/^[\w-]{16,}$/);
    expect(await register("https://claude.com/api/mcp/auth_callback")).toBeTruthy();
    expect(await register("http://localhost/callback")).toBeTruthy();
    const bad = await call("/oauth/register", {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ redirect_uris: ["https://evil.example/cb"], client_name: "x" }),
    });
    expect(bad.status).toBe(400);
    expect(((await bad.json()) as { error: string }).error).toBe("invalid_redirect_uri");
  });

  it("rejects a body that is not JSON or too big", async () => {
    expect((await call("/oauth/register", { method: "POST", body: "nope" })).status).toBe(400);
    const big = JSON.stringify({ redirect_uris: [CLAUDE_CB], client_name: "x".repeat(20_000) });
    expect((await call("/oauth/register", { method: "POST", body: big })).status).toBe(400);
  });
});

describe("authorization", () => {
  it("shows a consent page that asks for the nowfrog password", async () => {
    const id = await register(CLAUDE_CB, "Claude");
    const { challenge } = await pkce();
    const q = new URLSearchParams({ response_type: "code", client_id: id, redirect_uri: CLAUDE_CB, code_challenge: challenge, code_challenge_method: "S256", state: "s" });
    const r = await call(`/oauth/authorize?${q}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toContain("text/html");
    expect(r.headers.get("X-Frame-Options")).toBe("DENY");
    const html = await r.text();
    expect(html).toContain('type="password"');
    expect(html).toContain("claude.ai");
  });

  it("refuses requests without PKCE or with an unregistered redirect, without redirecting", async () => {
    const id = await register();
    const noPkce = new URLSearchParams({ response_type: "code", client_id: id, redirect_uri: CLAUDE_CB });
    expect((await call(`/oauth/authorize?${noPkce}`)).status).toBe(400);
    const { challenge } = await pkce();
    const other = new URLSearchParams({ response_type: "code", client_id: id, redirect_uri: "https://claude.com/api/mcp/auth_callback", code_challenge: challenge, code_challenge_method: "S256" });
    const r = await call(`/oauth/authorize?${other}`);
    expect(r.status).toBe(400);
    expect(r.headers.get("Location")).toBeNull();
    const plain = new URLSearchParams({ response_type: "code", client_id: id, redirect_uri: CLAUDE_CB, code_challenge: challenge, code_challenge_method: "plain" });
    expect((await call(`/oauth/authorize?${plain}`)).status).toBe(400);
  });

  it("a wrong password does not issue a code", async () => {
    const id = await register();
    const { challenge } = await pkce();
    const r = await authorize(id, challenge, CLAUDE_CB, "wrong", "7.7.7.7");
    expect(r.status).toBe(401);
    expect(r.headers.get("Location")).toBeNull();
  });

  it("deny redirects back with access_denied", async () => {
    const id = await register();
    const { challenge } = await pkce();
    const init = form({ response_type: "code", client_id: id, redirect_uri: CLAUDE_CB, code_challenge: challenge, code_challenge_method: "S256", state: "z", decision: "deny" });
    const r = await call("/oauth/authorize", init);
    expect(r.status).toBe(302);
    const loc = new URL(r.headers.get("Location")!);
    expect(loc.searchParams.get("error")).toBe("access_denied");
    expect(loc.searchParams.get("state")).toBe("z");
  });

  it("matches loopback redirects without the port (Claude Code)", async () => {
    const id = await register("http://localhost/callback");
    const { challenge } = await pkce();
    const r = await authorize(id, challenge, "http://localhost:3118/callback");
    expect(r.status).toBe(302);
    expect(r.headers.get("Location")).toMatch(/^http:\/\/localhost:3118\/callback\?code=/);
  });
});

describe("tokens", () => {
  it("runs the whole flow and the access token opens /mcp", async () => {
    const t = await connect();
    expect(t.token_type).toBe("Bearer");
    expect(t.expires_in).toBeGreaterThan(0);
    const r = await rpc(t.access_token, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "test", version: "1" } });
    expect(r.status).toBe(200);
  });

  it("refuses a wrong verifier and a reused code", async () => {
    const id = await register();
    const { verifier, challenge } = await pkce();
    const code = new URL((await authorize(id, challenge)).headers.get("Location")!).searchParams.get("code")!;
    const base = { grant_type: "authorization_code", code, redirect_uri: CLAUDE_CB, client_id: id };
    const bad = await call("/oauth/token", form({ ...base, code_verifier: "x".repeat(43) }));
    expect(bad.status).toBe(400);
    expect(((await bad.json()) as { error: string }).error).toBe("invalid_grant");
    // The code is single use: a failed attempt burns it too.
    const again = await call("/oauth/token", form({ ...base, code_verifier: verifier }));
    expect(again.status).toBe(400);
  });

  it("keeps the app token and the connector token apart", async () => {
    const t = await connect();
    const app = await appToken();
    expect((await rpc(app, "tools/list")).status).toBe(401);
    const backup = await call("/backup/manifest", { headers: { Authorization: `Bearer ${t.access_token}` } });
    expect(backup.status).toBe(401);
  });

  it("rotates refresh tokens", async () => {
    const t = await connect();
    const r1 = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(r1.status).toBe(200);
    const n = (await r1.json()) as { access_token: string; refresh_token: string };
    expect(n.refresh_token).not.toBe(t.refresh_token);
    expect((await rpc(n.access_token, "tools/list")).status).toBe(200);
    const old = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(old.status).toBe(400);
    expect(((await old.json()) as { error: string }).error).toBe("invalid_grant");
  });

  it("lists grants for the app and revokes one at once", async () => {
    const t = await connect("Claude (revoke test)");
    const list = (await (await admin("GET", "/connector/grants")).json()) as { grants: { id: string; clientName: string }[] };
    const g = list.grants.find((x) => x.clientName === "Claude (revoke test)");
    expect(g).toBeDefined();
    expect(JSON.stringify(list)).not.toContain(t.access_token);
    expect((await admin("DELETE", `/connector/grants/${g!.id}`)).status).toBe(204);
    expect((await rpc(t.access_token, "tools/list")).status).toBe(401);
    const refresh = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(refresh.status).toBe(400);
  });

  it("the connector admin routes need the app token", async () => {
    expect((await call("/connector/grants")).status).toBe(401);
    const t = await connect();
    expect((await call("/connector/grants", { headers: { Authorization: `Bearer ${t.access_token}` } })).status).toBe(401);
  });

  it("stores no raw secrets in R2", async () => {
    const t = await connect();
    const keys = (await env.BACKUP.list({ prefix: "mcp/" })).objects.map((o) => o.key);
    for (const k of keys) {
      const text = await (await env.BACKUP.get(k))!.text();
      expect(text).not.toContain(t.refresh_token);
      expect(text).not.toContain(t.access_token);
    }
  });

  it("a reused refresh token revokes the whole grant", async () => {
    const t = await connect();
    const r1 = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    const n = (await r1.json()) as { access_token: string; refresh_token: string };
    const replay = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(replay.status).toBe(400);
    expect((await rpc(n.access_token, "tools/list")).status).toBe(401);
    const next = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: n.refresh_token, client_id: t.clientId }));
    expect(next.status).toBe(400);
  });

  it("refresh requires the grant's client_id", async () => {
    const t = await connect();
    const none = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token }));
    expect(none.status).toBe(400);
    const other = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: "x".repeat(24) }));
    expect(other.status).toBe(400);
    const ok = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(ok.status).toBe(200);
  });

  it("changing the nowfrog password kills access and refresh tokens", async () => {
    const t = await connect();
    const changed = { NOWFROG_PASSWORD_HASH: env.NOWFROG_PASSWORD_HASH.replace(/.$/, (c) => (c === "A" ? "B" : "A")) };
    const access = await call("/mcp", {
      method: "POST", headers: { Authorization: `Bearer ${t.access_token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }),
    }, changed);
    expect(access.status).toBe(401);
    const refresh = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }), changed);
    expect(refresh.status).toBe(400);
    // The grant is gone for good, even with the old password back.
    const after = await call("/oauth/token", form({ grant_type: "refresh_token", refresh_token: t.refresh_token, client_id: t.clientId }));
    expect(after.status).toBe(400);
  });

  it("refuses an oversized streamed body without Content-Length", async () => {
    const chunk = new TextEncoder().encode("x".repeat(4096));
    let sent = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(ctrl) {
        if (sent > 200_000) return ctrl.close();
        sent += chunk.length;
        ctrl.enqueue(chunk);
      },
    });
    const r = await call("/oauth/register", { method: "POST", body, headers: { "Content-Type": "application/json" }, duplex: "half" } as RequestInit);
    expect(r.status).toBe(400);
    expect(sent).toBeLessThan(200_000);
  });
});
