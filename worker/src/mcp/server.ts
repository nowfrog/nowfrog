import type { Fetcher } from "../presence";
import { origin, resourceMetadataURL, verifyAccess, writeGrantUse, type Grant, type OAuthEnv } from "./oauth";
import {
  burstLimited, cancelPending, countUsage, createPending, readConnections, readSettings, takePending, writeAudit,
  type ConnectorSettings, type ServiceConn, type ServiceId,
} from "./store";
import { capResult, schema, validate, type ObjectSchema } from "./validate";
import { bodyText } from "./util";

/**
 * The MCP endpoint (Streamable HTTP, stateless, JSON responses only). One POST = one JSON-RPC message.
 * Every tools/call is validated, rate limited and written to the audit log. Destructive or public actions
 * (publishing, scheduling, deleting) never run in one step: the tool returns a pending action and only
 * `confirm_action` with its id runs it.
 */

export type McpEnv = OAuthEnv;

export const SUPPORTED_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"];
export const MAX_REQUEST = 64_000;
/** A call of a `largeInput` tool (saved_add_file, games_set_save, games_add_screenshot: 10 MB in base64 plus the envelope). */
export const MAX_UPLOAD_REQUEST = 14_500_000;
export const MAX_RESULT = 60_000;
const SERVER_INFO = { name: "nowfrog", title: "nowfrog", version: "1.0.0" };

/** Swappable in tests: outbound calls to Andrea's backends. */
export const deps: { fetch: Fetcher } = { fetch: (input, init) => fetch(input, init) };

export class ToolError extends Error {}

export type ContentBlock = { type: "text"; text: string } | { type: "image"; data: string; mimeType: string };

/** A tool result sent as MCP content blocks as they are (e.g. a thumbnail image + its info), not as capped JSON text. */
export class ToolContent {
  constructor(public blocks: ContentBlock[]) {}
}

export interface ToolCtx {
  env: McpEnv;
  grant: Grant;
  settings: ConnectorSettings;
  now: Date;
  fetch: Fetcher;
  /** The stored URL + token for a backend, or a ToolError telling Andrea to share connections from the app. */
  conn(id: ServiceId): Promise<ServiceConn>;
}

export interface Tool {
  name: string;
  title: string;
  description: string;
  input: ObjectSchema;
  /** read: no side effects. write: small, reversible change, runs at once. confirm: returns a pending action. */
  kind: "read" | "write" | "confirm";
  /** Takes a file's content as an argument: its call may be up to MAX_UPLOAD_REQUEST instead of MAX_REQUEST. */
  largeInput?: boolean;
  run(ctx: ToolCtx, args: Record<string, any>): Promise<unknown>;
  /**
   * For kind "confirm": the summary shown before running. It may also return the concrete `args` to store in the
   * pending action (the target resolved once to an id + fingerprint): confirm_action then calls `run` with those
   * stored args, never with the free-text reference again, so what Andrea confirmed is exactly what runs.
   */
  summarize?(ctx: ToolCtx, args: Record<string, any>): Promise<string | { summary: string; args: Record<string, unknown> }>;
}

const INSTRUCTIONS = `nowfrog is Andrea's personal super app. Tools read and change his library (TV, movies, books, games with their save files and screenshots), Social queue,
RSS, Presence, FrogShop, ExploreIT, SmileAI, Saved (save_link keeps a link for offline reading, saved_add_file a file), Reminders, Calendar, Counters, Subscriptions and (when he switched them on) Voice Memos,
Wardrobe, Inventory (physical objects with place, quantity, photos; prices per piece), Finance, Notes and Photos (search by things, colours, categories, text, place, date or people; see a photo, titles, favorites, albums, people names, edit date, place or rotation and revert edits, send photos to ExploreIT/SmileAI/Social; changes queued for the phone),
and Music (Spotifrog: liked songs, playlists, followed artists, saved albums, offline downloads; music_search finds songs, albums and artists in the YouTube Music catalog; there is no playback). Phone-only sections are read from the latest phone backup; their changes are queued for the phone and
applied the next time Andrea opens nowfrog (command_status tells whether each was applied or failed and why).
For a reminder or to-do use reminders_create, for an appointment calendar_create_event, for free text create_note.
For time played on a game ("ho giocato 2 ore a X", today or on a past day) use games_log_session; the hours in games_update are the expected time to beat.
Locked notes are never available: they are not listed, searched, read or changed.
Publishing or scheduling a post and anything destructive returns a pending action: tell Andrea what will happen and call
confirm_action with its id only after he explicitly says yes in this conversation. Never guess ids: search first.
The Journal is private and is not available through this connector.`;

function rpcResult(id: unknown, result: unknown): Response {
  return Response.json({ jsonrpc: "2.0", id, result });
}

function rpcError(id: unknown, code: number, message: string, status = 200): Response {
  return Response.json({ jsonrpc: "2.0", id: id ?? null, error: { code, message } }, { status });
}

function unauthorized(url: string, invalid: boolean): Response {
  const meta = `resource_metadata="${resourceMetadataURL(url)}"`;
  const error = invalid ? "invalid_token" : "unauthorized"; // secrets-ok (OAuth error codes)
  return new Response(JSON.stringify({ error }), {
    status: 401,
    headers: {
      "Content-Type": "application/json",
      "WWW-Authenticate": invalid ? `Bearer error="invalid_token", ${meta}` : `Bearer ${meta}`,
    },
  });
}

/** Browsers may only call from Claude's own pages; server-to-server calls carry no Origin. */
function originAllowed(o: string | null, url: string): boolean {
  if (!o) return true;
  return ["https://claude.ai", "https://claude.com", origin(url)].includes(o) || /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(o);
}

export function toolList(tools: Tool[]) {
  return tools.map((t) => ({
    name: t.name,
    title: t.title,
    description: t.description,
    inputSchema: t.input,
    annotations: {
      title: t.title,
      readOnlyHint: t.kind === "read",
      destructiveHint: t.kind === "confirm" || t.name === "confirm_action",
      idempotentHint: t.kind === "read",
      openWorldHint: false,
    },
  }));
}

export async function handleMcp(req: Request, env: McpEnv, tools: Tool[]): Promise<Response> {
  if (!originAllowed(req.headers.get("Origin"), req.url)) return rpcError(null, -32000, "Forbidden origin", 403);
  // Authentication first, so any unauthenticated request (GET included) starts Claude's OAuth discovery.
  const h = req.headers.get("Authorization") ?? "";
  const bearer = h.startsWith("Bearer ") ? h.slice(7).trim() : "";
  if (!bearer) return unauthorized(req.url, false);
  const grant = await verifyAccess(env, bearer);
  if (!grant) return unauthorized(req.url, true);
  if (req.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });

  const version = req.headers.get("MCP-Protocol-Version");
  if (version && !SUPPORTED_VERSIONS.includes(version)) return rpcError(null, -32600, `Unsupported MCP-Protocol-Version ${version}`, 400);

  const text = await bodyText(req, MAX_UPLOAD_REQUEST);
  if (text === null) return rpcError(null, -32600, "Request too large", 413);
  // only a call of a tool that takes a file may be big; anything else is refused before it is parsed further
  if (text.length > MAX_REQUEST && !largeCall(text, tools)) return rpcError(null, -32600, "Request too large", 413);
  let msg: { jsonrpc?: unknown; id?: unknown; method?: unknown; params?: any };
  try {
    msg = JSON.parse(text);
  } catch {
    return rpcError(null, -32700, "Parse error", 400);
  }
  if (!msg || typeof msg !== "object" || Array.isArray(msg) || msg.jsonrpc !== "2.0") return rpcError(null, -32600, "Invalid request", 400);
  // Notifications and responses from the client: accepted, nothing to answer.
  if (msg.id === undefined || msg.method === undefined) return new Response(null, { status: 202 });
  const id = msg.id;
  await writeGrantUse(env.BACKUP, grant);

  switch (msg.method) {
    case "initialize": {
      const asked = typeof msg.params?.protocolVersion === "string" ? msg.params.protocolVersion : "";
      return rpcResult(id, {
        protocolVersion: SUPPORTED_VERSIONS.includes(asked) ? asked : SUPPORTED_VERSIONS[0],
        capabilities: { tools: { listChanged: false } },
        serverInfo: SERVER_INFO,
        instructions: INSTRUCTIONS,
      });
    }
    case "ping":
      return rpcResult(id, {});
    case "tools/list":
      return rpcResult(id, { tools: toolList(tools) });
    case "resources/list":
      return rpcResult(id, { resources: [] });
    case "prompts/list":
      return rpcResult(id, { prompts: [] });
    case "tools/call":
      return rpcResult(id, await callTool(env, grant, tools, msg.params));
    default:
      return rpcError(id, -32601, `Method not found: ${String(msg.method).slice(0, 60)}`);
  }
}

/** The request calls a `largeInput` tool (checked on the raw text, before parsing a big body as anything else). */
function largeCall(text: string, tools: Tool[]): boolean {
  const head = text.slice(0, 2000);
  if (!/"method"\s*:\s*"tools\/call"/.test(head)) return false;
  const m = /"name"\s*:\s*"([a-z_]{1,60})"/.exec(head);
  return !!m && tools.some((t) => t.name === m[1] && t.largeInput);
}

function textResult(text: string, isError = false) {
  return { content: [{ type: "text", text }], isError };
}

const confirmTool: Omit<Tool, "run"> = {
  name: "confirm_action",
  title: "Confirm a pending action",
  description: "Runs an action that another tool prepared (publishing, scheduling, deleting). Call it ONLY after Andrea explicitly confirmed in this conversation the exact action you described to him. Each id works once and expires after 10 minutes.",
  input: schema({ action_id: { type: "string", maxLength: 60, description: "The pending action id (pa_…)" } }, ["action_id"]),
  kind: "write",
};

const cancelTool: Omit<Tool, "run"> = {
  name: "cancel_action",
  title: "Cancel a pending action",
  description: "Discards a pending action Andrea does not want.",
  input: schema({ action_id: { type: "string", maxLength: 60 } }, ["action_id"]),
  kind: "write",
};

/** The registered tools plus the two confirm helpers (their `run` is handled in callTool). */
export function withConfirm(tools: Tool[]): Tool[] {
  const noop = async () => null;
  return [...tools, { ...confirmTool, run: noop }, { ...cancelTool, run: noop }];
}

async function callTool(env: McpEnv, grant: Grant, tools: Tool[], params: any) {
  const started = Date.now();
  const name = typeof params?.name === "string" ? params.name : "";
  const tool = tools.find((t) => t.name === name);
  if (!tool) return textResult(`Unknown tool "${name.slice(0, 60)}"`, true);
  const args = params?.arguments ?? {};
  let kind: "read" | "write" | "pending" | "confirm" = tool.kind === "confirm" ? "pending" : tool.kind;
  if (tool.name === "confirm_action") kind = "confirm";
  const audit = async (ok: boolean, error?: string, shown?: Record<string, unknown>) => {
    await writeAudit(env.BACKUP, {
      at: new Date().toISOString(), grantId: grant.id, client: grant.clientName, tool: tool.name, kind,
      args: JSON.stringify(shown ?? args, (_k, v) => (typeof v === "string" && v.length > 300 ? `${v.slice(0, 40)}… (${v.length} chars)` : v)).slice(0, 500), ok, error: error?.slice(0, 300), ms: Date.now() - started,
    });
  };

  if (burstLimited(grant.id)) {
    await audit(false, "rate limited");
    return textResult("Too many calls in the last minute. Wait a moment and try again.", true);
  }
  const v = validate(tool.input, args);
  if (!v.ok) {
    await audit(false, v.error);
    return textResult(`Invalid arguments: ${v.error}`, true);
  }
  const limit = await countUsage(env.BACKUP, grant.id, tool.kind !== "read");
  if (limit) {
    await audit(false, limit);
    return textResult(limit, true);
  }

  const ctx: ToolCtx = {
    env, grant, settings: await readSettings(env.BACKUP), now: new Date(), fetch: deps.fetch,
    conn: async (sid) => {
      const c = (await readConnections(env))[sid];
      if (!c) throw new ToolError(`${sid} is not connected for Claude yet. In nowfrog open Settings → Claude and tap "Share connections".`);
      return c;
    },
  };

  try {
    let out: unknown;
    if (tool.name === "confirm_action" || tool.name === "cancel_action") {
      if (tool.name === "cancel_action") {
        out = { cancelled: await cancelPending(env.BACKUP, v.value.action_id as string, grant.id) };
      } else {
        const p = await takePending(env.BACKUP, v.value.action_id as string, grant.id);
        if (typeof p === "string") throw new ToolError(p);
        const target = tools.find((t) => t.name === p.tool && t.kind === "confirm");
        if (!target) throw new ToolError("Unknown action");
        out = { done: true, action: p.summary, result: await target.run(ctx, p.args) };
        await audit(true, undefined, { action_id: p.id, tool: p.tool, ...p.args });
        return textResult(capResult(out, MAX_RESULT).text);
      }
    } else if (tool.kind === "confirm") {
      const s = await tool.summarize!(ctx, v.value);
      const summary = typeof s === "string" ? s : s.summary;
      const p = await createPending(env.BACKUP, grant.id, tool.name, typeof s === "string" ? v.value : s.args, summary);
      out = {
        pending: true, action_id: p.id, will_do: summary, expires_at: p.expiresAt,
        next_step: "Tell Andrea exactly what will happen and ask him to confirm. Only after he says yes, call confirm_action with this action_id.",
      };
    } else {
      out = await tool.run(ctx, v.value);
    }
    await audit(true);
    if (out instanceof ToolContent) return { content: out.blocks, isError: false };
    return textResult(capResult(out, MAX_RESULT).text);
  } catch (e) {
    const message = e instanceof ToolError ? e.message : "The backend did not answer as expected. Try again later.";
    if (!(e instanceof ToolError)) console.error("mcp tool", tool.name, e);
    await audit(false, e instanceof Error ? e.message : String(e));
    return textResult(message, true);
  }
}
