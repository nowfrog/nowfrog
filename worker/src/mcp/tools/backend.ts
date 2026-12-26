import { readDevice } from "../../commands";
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
  /** A multipart/form-data body (file uploads); fetch sets the boundary. Instead of `body`. */
  form?: FormData;
  /** A raw file body with its Content-Type (FrogShop photos: the JPEG itself; BufferBuddy's PUT api/v2/media). Instead of `body` and `form`. */
  raw?: { bytes: Uint8Array; type: string };
  timeoutMs?: number;
}

export async function callService<T = any>(ctx: ToolCtx, svc: ServiceId, path: string, o: CallOptions = {}): Promise<T> {
  const conn = await ctx.conn(svc);
  const url = new URL(joinURL(conn.url, path));
  for (const [k, v] of Object.entries(o.query ?? {})) if (v !== undefined) url.searchParams.set(k, String(v));
  const headers: Record<string, string> = { Accept: "application/json", ...(o.anonymous ? {} : authHeaders(svc, conn.token)), ...o.headers };
  if (o.body !== undefined) headers["Content-Type"] = "application/json";
  if (o.raw) headers["Content-Type"] = o.raw.type;
  let r: Response;
  try {
    r = await ctx.fetch(url.toString(), {
      method: o.method ?? (o.body === undefined && o.form === undefined && o.raw === undefined ? "GET" : "POST"),
      headers,
      body: o.raw?.bytes ?? o.form ?? (o.body === undefined ? undefined : JSON.stringify(o.body)),
      redirect: "manual",
      signal: AbortSignal.timeout(o.timeoutMs ?? TIMEOUT_MS),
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

/** Today on the phone's calendar (`YYYY-MM-DD`), in the time zone the app last reported (default Europe/Rome). */
export async function localDay(ctx: ToolCtx): Promise<string> {
  const tz = (await readDevice(ctx.env.BACKUP).catch(() => null))?.timeZone ?? "Europe/Rome";
  try {
    return new Intl.DateTimeFormat("en-CA", { timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit" }).format(ctx.now);
  } catch {
    return ctx.now.toISOString().slice(0, 10);
  }
}

/** A lower-case UUID, like the app's `UUID().uuidString.lowercased()`. */
export function uuid(): string {
  return crypto.randomUUID().toLowerCase();
}

/** One item out of many by id or name: exact id, then the only (or the exactly named) match, else a clear error. */
export function pickOne<T>(items: T[], ref: string, o: { id: (x: T) => string; name: (x: T) => string; fields?: (x: T) => unknown[]; what: string; hint: string }): T {
  const byId = items.find((x) => o.id(x) === ref);
  if (byId) return byId;
  const hits = items.filter((x) => matches(ref, o.name(x), ...(o.fields?.(x) ?? [])));
  if (hits.length === 0) throw new ToolError(`No ${o.what} matching "${ref}". ${o.hint}`);
  const exact = hits.filter((x) => norm(o.name(x)) === norm(ref));
  if (exact.length === 1) return exact[0];
  if (hits.length === 1) return hits[0];
  const list = (exact.length > 1 ? exact : hits).slice(0, 8).map((x) => `${o.name(x)} (id ${o.id(x)})`).join(", ");
  throw new ToolError(`Several ${o.what}s match "${ref}": ${list}. Pass the id.`);
}

// MARK: Pinned targets for confirm tools

/** A short, stable fingerprint of what Andrea confirmed (FNV-1a over the JSON of the parts). */
export function fingerprint(...parts: unknown[]): string {
  let h = 0x811c9dc5;
  for (const ch of JSON.stringify(parts)) {
    h ^= ch.charCodeAt(0);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(16).padStart(8, "0");
}

/** What `run` throws when the pinned item is gone or differs from the one confirmed. */
export function changedSince(what: string): ToolError {
  return new ToolError(`That ${what} changed or no longer exists since Andrea confirmed. Ask again.`);
}

/** The pinned target of a confirm tool (`summarize` returned `{ target: { id, fp } }`). */
export function target(a: Record<string, any>): { id: string; fp: string } {
  const t = a?.target;
  if (!t || typeof t.id !== "string" || typeof t.fp !== "string") throw new ToolError("This action was prepared by an older version. Ask again.");
  return t;
}

/** A backend 404 while reloading a pinned item means it is gone. */
export async function orGone<T>(p: Promise<T>, what: string): Promise<T> {
  try {
    return await p;
  } catch (e) {
    if (e instanceof ToolError && /answered 404/.test(e.message)) throw changedSince(what);
    throw e;
  }
}
