import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import worker from "../src/index";
import { token } from "./helpers";

export const ORIGIN = "https://w";
export const CLAUDE_CB = "https://claude.ai/api/mcp/auth_callback";

/** Calls the Worker in this isolate (so tests can swap `deps.fetch` for the backends). */
export async function call(path: string, init: RequestInit = {}, envOverride: Partial<typeof env> = {}): Promise<Response> {
  const ctx = createExecutionContext();
  const r = await worker.fetch(new Request(ORIGIN + path, init), { ...env, ...envOverride }, ctx);
  await waitOnExecutionContext(ctx);
  return r;
}

function b64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export async function pkce(): Promise<{ verifier: string; challenge: string }> {
  const verifier = b64url(crypto.getRandomValues(new Uint8Array(32)));
  const challenge = b64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))));
  return { verifier, challenge };
}

export async function register(redirect = CLAUDE_CB, name = "Claude"): Promise<string> {
  const r = await call("/oauth/register", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ redirect_uris: [redirect], client_name: name, token_endpoint_auth_method: "none" }),
  });
  if (r.status !== 201) throw new Error(`register ${r.status} ${await r.text()}`);
  return ((await r.json()) as { client_id: string }).client_id;
}

export function form(fields: Record<string, string>): RequestInit {
  return {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(fields).toString(),
  };
}

export async function authorize(clientId: string, challenge: string, redirect = CLAUDE_CB, password = env.TEST_PASSWORD, ip = "9.9.9.9"): Promise<Response> {
  const init = form({
    response_type: "code", client_id: clientId, redirect_uri: redirect, code_challenge: challenge,
    code_challenge_method: "S256", state: "st4te", scope: "nowfrog", resource: `${ORIGIN}/mcp`, password, decision: "allow",
  });
  (init.headers as Record<string, string>)["CF-Connecting-IP"] = ip;
  return call("/oauth/authorize", init);
}

export interface Tokens { access_token: string; refresh_token: string; expires_in: number; token_type: string }

/** The full flow Claude runs: register, authorize with the password, exchange the code. */
export async function connect(name = "Claude"): Promise<Tokens & { clientId: string }> {
  const clientId = await register(CLAUDE_CB, name);
  const { verifier, challenge } = await pkce();
  const r = await authorize(clientId, challenge);
  if (r.status !== 302) throw new Error(`authorize ${r.status}`);
  const code = new URL(r.headers.get("Location")!).searchParams.get("code")!;
  const t = await call("/oauth/token", form({
    grant_type: "authorization_code", code, redirect_uri: CLAUDE_CB, client_id: clientId, code_verifier: verifier, resource: `${ORIGIN}/mcp`,
  }));
  if (t.status !== 200) throw new Error(`token ${t.status} ${await t.text()}`);
  return { ...((await t.json()) as Tokens), clientId };
}

let rpcId = 1;
export async function rpc(access: string, method: string, params?: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return call("/mcp", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${access}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream",
      "MCP-Protocol-Version": "2025-11-25", ...headers,
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: rpcId++, method, params }),
  });
}

export interface ToolResult { content: { type: string; text: string }[]; structuredContent?: any; isError?: boolean }

export async function tool(access: string, name: string, args: Record<string, unknown> = {}): Promise<ToolResult> {
  const r = await rpc(access, "tools/call", { name, arguments: args });
  const body = (await r.json()) as { result?: ToolResult; error?: { message: string } };
  if (body.error) throw new Error(`rpc error: ${body.error.message}`);
  return body.result!;
}

export async function admin(method: string, path: string, body?: unknown): Promise<Response> {
  return call(path, {
    method,
    headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

export async function putBackupFile(path: string, content: string): Promise<void> {
  await env.BACKUP.put(`documents/${path}`, content);
}
