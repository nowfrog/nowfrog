import { tokenKey, type AuthEnv } from "../auth";
import { b64url, fromB64url, listKeys, randomId, readJSON, writeJSON } from "./util";

/** Connector state in R2 (`mcp/`): settings, encrypted service connections, pending actions, audit log, usage. */

export type StoreEnv = AuthEnv & { BACKUP: R2Bucket };

// MARK: settings

export const PHONE_SECTIONS = ["voiceMemos", "wardrobe", "finance", "notes", "photos", "music", "inventory"] as const;
/** Sections shared until Andrea switches them off (the others stay closed until he switches them on). */
const DEFAULT_ON: readonly PhoneSection[] = ["music"];
export type PhoneSection = (typeof PHONE_SECTIONS)[number];

export interface ConnectorSettings {
  /** Phone-only sections Claude may read from the latest backup. Off until Andrea switches them on, except Music (on until switched off). */
  sections: Record<PhoneSection, boolean>;
  /** "Allow Siri & Claude to read amounts": off means Finance answers with counts and categories only. */
  financeAmounts: boolean;
  updatedAt?: string;
}

const SETTINGS_KEY = "mcp/settings.json";

export function defaultSettings(): ConnectorSettings {
  return { sections: { voiceMemos: false, wardrobe: false, finance: false, notes: false, photos: false, music: true, inventory: false }, financeAmounts: false };
}

export async function readSettings(bucket: R2Bucket): Promise<ConnectorSettings> {
  const s = await readJSON<Partial<ConnectorSettings>>(bucket, SETTINGS_KEY);
  const d = defaultSettings();
  if (!s) return d;
  for (const k of PHONE_SECTIONS) d.sections[k] = DEFAULT_ON.includes(k) ? s.sections?.[k] !== false : s.sections?.[k] === true;
  d.financeAmounts = s.financeAmounts === true;
  d.updatedAt = typeof s.updatedAt === "string" ? s.updatedAt : undefined;
  return d;
}

/** Merges a partial update from the app; unknown keys are ignored, only booleans are taken. */
export function mergeSettings(current: ConnectorSettings, raw: unknown): ConnectorSettings | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as { sections?: Record<string, unknown>; financeAmounts?: unknown };
  const next: ConnectorSettings = { sections: { ...current.sections }, financeAmounts: current.financeAmounts };
  if (r.sections && typeof r.sections === "object") {
    for (const k of PHONE_SECTIONS) if (typeof r.sections[k] === "boolean") next.sections[k] = r.sections[k] as boolean;
  }
  if (typeof r.financeAmounts === "boolean") next.financeAmounts = r.financeAmounts;
  next.updatedAt = new Date().toISOString();
  return next;
}

export async function writeSettings(bucket: R2Bucket, s: ConnectorSettings): Promise<void> {
  await writeJSON(bucket, SETTINGS_KEY, s);
}

// MARK: service connections (encrypted at rest)

export const SERVICES = ["tvfrog", "nowmovies", "bookfrog", "bufferbuddy", "frogshop", "exploreit", "smileai", "halffrog"] as const;
export type ServiceId = (typeof SERVICES)[number];

export interface ServiceConn {
  url: string;
  token: string;
}

export type Connections = Partial<Record<ServiceId, ServiceConn>>;

const CONN_KEY = "mcp/connections.enc";

async function connKey(env: AuthEnv): Promise<CryptoKey> {
  const raw = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`mcp-connections|${tokenKey(env)}`));
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
}

export async function readConnections(env: StoreEnv): Promise<Connections> {
  const o = await env.BACKUP.get(CONN_KEY);
  if (!o) return {};
  try {
    const [iv, data] = (await o.text()).split(".");
    const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: fromB64url(iv) }, await connKey(env), fromB64url(data));
    return JSON.parse(new TextDecoder().decode(plain)) as Connections;
  } catch {
    return {}; // the password or secret changed: the app sends them again
  }
}

export async function writeConnections(env: StoreEnv, c: Connections): Promise<void> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv }, await connKey(env), new TextEncoder().encode(JSON.stringify(c))));
  await env.BACKUP.put(CONN_KEY, `${b64url(iv)}.${b64url(data)}`);
}

/** Validates what the app sends: https URLs (http only for localhost tests), tokens of sane length. */
export function cleanConnections(raw: unknown): Connections | null {
  const services = (raw as { services?: unknown } | null)?.services;
  if (!services || typeof services !== "object") return null;
  const out: Connections = {};
  for (const id of SERVICES) {
    const v = (services as Record<string, unknown>)[id] as { url?: unknown; token?: unknown } | undefined;
    if (!v || typeof v.url !== "string" || typeof v.token !== "string") continue;
    if (v.token.length < 1 || v.token.length > 4096 || /[\r\n]/.test(v.token)) continue;
    try {
      const u = new URL(v.url);
      if (u.protocol !== "https:") continue;
      out[id] = { url: u.toString(), token: v.token };
    } catch {
      // skip
    }
  }
  return out;
}

// MARK: pending actions (two-step confirm)

export const PENDING_TTL_MS = 10 * 60_000;
const PENDING = "mcp/pending/";

export interface PendingAction {
  id: string;
  grantId: string;
  tool: string;
  args: Record<string, unknown>;
  summary: string;
  createdAt: string;
  expiresAt: string;
}

export async function createPending(bucket: R2Bucket, grantId: string, tool: string, args: Record<string, unknown>, summary: string, now = Date.now()): Promise<PendingAction> {
  const p: PendingAction = {
    id: `pa_${randomId(12)}`, grantId, tool, args, summary,
    createdAt: new Date(now).toISOString(), expiresAt: new Date(now + PENDING_TTL_MS).toISOString(),
  };
  await writeJSON(bucket, PENDING + p.id + ".json", p);
  return p;
}

/** Takes a pending action once: it is deleted whether or not it is still valid. */
export async function takePending(bucket: R2Bucket, id: string, grantId: string, now = Date.now()): Promise<PendingAction | string> {
  if (!/^pa_[\w-]{10,40}$/.test(id)) return "Unknown action id";
  const key = PENDING + id + ".json";
  const p = await readJSON<PendingAction>(bucket, key);
  if (!p) return "Unknown or already used action id";
  if (p.grantId !== grantId) return "Unknown action id";
  await bucket.delete(key);
  if (Date.parse(p.expiresAt) < now) return "This action expired. Ask again to prepare it.";
  return p;
}

export async function cancelPending(bucket: R2Bucket, id: string, grantId: string): Promise<boolean> {
  if (!/^pa_[\w-]{10,40}$/.test(id)) return false;
  const key = PENDING + id + ".json";
  const p = await readJSON<PendingAction>(bucket, key);
  if (!p || p.grantId !== grantId) return false;
  await bucket.delete(key);
  return true;
}

// MARK: audit log

const AUDIT = "mcp/audit/";
const AUDIT_KEEP_DAYS = 90;

export interface AuditEntry {
  at: string;
  grantId: string;
  client: string;
  tool: string;
  kind: "read" | "write" | "pending" | "confirm";
  args: string;
  ok: boolean;
  error?: string;
  ms: number;
}

export async function writeAudit(bucket: R2Bucket, e: AuditEntry): Promise<void> {
  await writeJSON(bucket, `${AUDIT}${e.at.slice(0, 10)}/${e.at}-${randomId(4)}.json`, e);
}

export async function readAudit(bucket: R2Bucket, days: number, limit: number, now = new Date()): Promise<AuditEntry[]> {
  const out: AuditEntry[] = [];
  for (let d = 0; d < days && out.length < limit; d++) {
    const day = new Date(now.getTime() - d * 86_400_000).toISOString().slice(0, 10);
    const keys = (await listKeys(bucket, `${AUDIT}${day}/`, 2 * DAILY_CALLS)).sort().reverse();
    for (const k of keys) {
      if (out.length >= limit) break;
      const e = await readJSON<AuditEntry>(bucket, k);
      if (e) out.push(e);
    }
  }
  return out;
}

/** Drops audit days past the keep window, and expired pending actions and codes. Run by the cron. */
export async function pruneConnector(bucket: R2Bucket, now = new Date()): Promise<number> {
  let n = 0;
  const cutoff = new Date(now.getTime() - AUDIT_KEEP_DAYS * 86_400_000).toISOString().slice(0, 10);
  for (const k of await listKeys(bucket, AUDIT, 20_000)) {
    if (k.slice(AUDIT.length, AUDIT.length + 10) < cutoff) {
      await bucket.delete(k);
      n++;
    }
  }
  for (const prefix of [PENDING, "mcp/codes/"]) {
    for (const k of await listKeys(bucket, prefix, 1000)) {
      const o = await readJSON<{ expiresAt?: string; exp?: number }>(bucket, k);
      const exp = o?.exp ?? (o?.expiresAt ? Date.parse(o.expiresAt) : 0);
      if (exp < now.getTime()) {
        await bucket.delete(k);
        n++;
      }
    }
  }
  return n;
}

// MARK: usage (daily caps across isolates)

// An emergency brake for a runaway client, above a long day of bulk edits (FrogShop alone has thousands of items).
export const DAILY_CALLS = 10_000;
export const DAILY_WRITES = 2000;

export async function countUsage(bucket: R2Bucket, grantId: string, write: boolean, now = new Date()): Promise<string | null> {
  const key = `mcp/usage/${now.toISOString().slice(0, 10)}.json`;
  const u = (await readJSON<Record<string, { calls: number; writes: number }>>(bucket, key)) ?? {};
  const mine = u[grantId] ?? { calls: 0, writes: 0 };
  if (mine.calls >= DAILY_CALLS) return "Daily limit of tool calls reached. It resets at midnight UTC.";
  if (write && mine.writes >= DAILY_WRITES) return "Daily limit of changes reached. It resets at midnight UTC.";
  mine.calls++;
  if (write) mine.writes++;
  u[grantId] = mine;
  await writeJSON(bucket, key, u);
  return null;
}

/** Per-isolate burst limit, like the login limiter: one user, so a small window is enough. */
const bursts = new Map<string, number[]>();
export const BURST_PER_MINUTE = 60;

export function burstLimited(grantId: string, now = Date.now()): boolean {
  const list = (bursts.get(grantId) ?? []).filter((t) => now - t < 60_000);
  if (list.length >= BURST_PER_MINUTE) {
    bursts.set(grantId, list);
    return true;
  }
  list.push(now);
  bursts.set(grantId, list);
  return false;
}

export function resetBursts(): void {
  bursts.clear();
}
