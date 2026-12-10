import { readCappedText } from "../../http";
import { ToolError, type ToolCtx } from "../server";
import type { ServiceId } from "../store";

/** Calls Andrea's backends the way the app's Swift clients do (same paths, same auth headers). */

const NAMES: Record<ServiceId, string> = {
  tvfrog: "TVfrog", nowmovies: "NowMovies", bookfrog: "BookFrog", bufferbuddy: "BufferBuddy",
  frogshop: "FrogShop", exploreit: "ExploreIT", smileai: "SmileAI", halffrog: "HalfFrog",
};

export const MAX_BACKEND_BODY = 12_000_000;
const TIMEOUT_MS = 15_000;

function authHeaders(svc: ServiceId, token: string): Record<string, string> {
  switch (svc) {
    case "tvfrog":
      return { "X-Auth-Token": token };
    case "nowmovies":
      return { Authorization: `Bearer ${token}`, "X-NowMovies-Token": token };
    case "bookfrog":
      return { Authorization: `Bearer ${token}`, "X-Auth-Token": token };
    case "frogshop":
      return { Cookie: `sessione=${token}` };
    default:
      return { Authorization: `Bearer ${token}` };
  }
}

export function joinURL(base: string, path: string): string {
  return (base.endsWith("/") ? base : base + "/") + path.replace(/^\/+/, "");
}

export interface CallOptions {
  method?: string;
  body?: unknown;
  query?: Record<string, string | number | undefined>;
  headers?: Record<string, string>;
  /** Send no credentials (public files such as NowMovies lists). */
  anonymous?: boolean;
}

export async function callService<T = any>(ctx: ToolCtx, svc: ServiceId, path: string, o: CallOptions = {}): Promise<T> {
  const conn = await ctx.conn(svc);
  const url = new URL(joinURL(conn.url, path));
  for (const [k, v] of Object.entries(o.query ?? {})) if (v !== undefined) url.searchParams.set(k, String(v));
  const headers: Record<string, string> = { Accept: "application/json", ...(o.anonymous ? {} : authHeaders(svc, conn.token)), ...o.headers };
  if (o.body !== undefined) headers["Content-Type"] = "application/json";
  let r: Response;
  try {
    r = await ctx.fetch(url.toString(), {
      method: o.method ?? (o.body === undefined ? "GET" : "POST"),
      headers,
      body: o.body === undefined ? undefined : JSON.stringify(o.body),
      redirect: "manual",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    throw new ToolError(`${NAMES[svc]} did not answer. Try again later.`);
  }
  if (r.status === 401 || r.status === 403) {
    await r.body?.cancel().catch(() => {});
    throw new ToolError(`${NAMES[svc]} refused the stored login. In nowfrog log in to ${NAMES[svc]} again, then Settings → Claude → Share connections.`);
  }
  const text = await readCappedText(r, MAX_BACKEND_BODY).catch(() => {
    throw new ToolError(`${NAMES[svc]} sent too much data.`);
  });
  let json: any = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = undefined;
  }
  const errMsg = json && typeof json === "object" ? json.error ?? json.errore ?? json.message : undefined;
  if (!r.ok) throw new ToolError(`${NAMES[svc]} answered ${r.status}${typeof errMsg === "string" ? `: ${errMsg.slice(0, 200)}` : ""}`);
  if (json === undefined) throw new ToolError(`${NAMES[svc]} did not answer with JSON (is the address right?).`);
  if (svc === "nowmovies" && typeof json?.error === "string") throw new ToolError(`NowMovies: ${json.error.slice(0, 200)}`);
  return json as T;
}

export function norm(s: unknown): string {
  return String(s ?? "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().trim();
}

/** Simple relevance: every word of the query must appear in the haystack. */
export function matches(query: string | undefined, ...fields: unknown[]): boolean {
  if (!query) return true;
  const hay = norm(fields.map((f) => (Array.isArray(f) ? f.join(" ") : f ?? "")).join(" "));
  return norm(query).split(/\s+/).filter(Boolean).every((w) => hay.includes(w));
}

export function stripHTML(s: unknown, max = 400): string | undefined {
  if (typeof s !== "string" || !s) return undefined;
  const t = s.replace(/<[^>]*>/g, " ").replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/\s+/g, " ").trim();
  return t.length > max ? t.slice(0, max) + "…" : t;
}

export function num(v: unknown): number | undefined {
  if (typeof v === "number" && Number.isFinite(v)) return v;
  if (typeof v === "string" && v.trim() && Number.isFinite(Number(v.replace(",", ".")))) return Number(v.replace(",", "."));
  return undefined;
}

export const limitProp = { type: "integer" as const, minimum: 1, maximum: 100, description: "Max results (default 25)" };
