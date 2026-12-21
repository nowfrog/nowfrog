import { Hono } from "hono";

/**
 * The R2 storage of the whole Cloudflare account (every bucket: SmileAI, the backups, ExploreIT…), from the
 * GraphQL Analytics API. The free tier's 10 GB are for the account, not per bucket, so this is what the SmileAI
 * storage bar shows. Cloudflare updates these figures with a delay (tens of minutes).
 */
// Cloudflare bills R2 in GB of 1,073,741,824 bytes.
export const FREE_TIER_BYTES = 10 * 1_073_741_824;

export interface StorageKeys {
  /** Account › Account Analytics › Read. */
  CF_ANALYTICS_TOKEN?: string;
  CF_ACCOUNT_ID?: string;
}

export interface Storage {
  usedBytes: number;
  maxBytes: number;
  /** Biggest first. */
  buckets: { name: string; bytes: number }[];
  /** The newest reading among the buckets (ISO). */
  measuredAt: string | null;
}

interface Group {
  max?: { payloadSize?: number; metadataSize?: number };
  dimensions?: { bucketName?: string; datetime?: string };
}

/** Every bucket once, at its latest reading (the groups come newest first). */
export function parseR2Storage(json: unknown): Storage {
  const root = json as { errors?: { message?: string }[]; data?: { viewer?: { accounts?: { r2StorageAdaptiveGroups?: Group[] }[] } } };
  if (root.errors?.length) throw new Error(root.errors[0]?.message ?? "Cloudflare error");
  const groups = root.data?.viewer?.accounts?.[0]?.r2StorageAdaptiveGroups;
  if (!Array.isArray(groups)) throw new Error("Unexpected answer from Cloudflare");
  const latest = new Map<string, { bytes: number; at: string }>();
  for (const g of groups) {
    const name = g.dimensions?.bucketName;
    const at = g.dimensions?.datetime ?? "";
    if (!name) continue;
    const bytes = (g.max?.payloadSize ?? 0) + (g.max?.metadataSize ?? 0);
    const seen = latest.get(name);
    if (!seen || at > seen.at) latest.set(name, { bytes, at });
  }
  const buckets = [...latest].map(([name, v]) => ({ name, bytes: v.bytes })).sort((a, b) => b.bytes - a.bytes);
  const times = [...latest.values()].map((v) => v.at).filter(Boolean).sort();
  return {
    usedBytes: buckets.reduce((s, b) => s + b.bytes, 0),
    maxBytes: FREE_TIER_BYTES,
    buckets,
    measuredAt: times.length ? times[times.length - 1] : null,
  };
}

/** Asks Cloudflare for the last three days of readings (a bucket left untouched still has one a day). */
export async function readStorage(token: string, account: string, fetcher: (req: Request) => Promise<Response> = fetch,
                                  now = new Date()): Promise<Storage> {
  const since = new Date(now.getTime() - 3 * 86_400_000).toISOString().replace(/\.\d+Z$/, "Z");
  const query = `{viewer{accounts(filter:{accountTag:${JSON.stringify(account)}}){r2StorageAdaptiveGroups(limit:1000,` +
    `filter:{datetime_geq:${JSON.stringify(since)}},orderBy:[datetime_DESC]){max{payloadSize metadataSize}dimensions{bucketName datetime}}}}}`;
  const r = await fetcher(new Request("https://api.cloudflare.com/client/v4/graphql", {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ query }),
  }));
  if (!r.ok) throw new Error(`Cloudflare answered ${r.status}`);
  return parseR2Storage(await r.json());
}

type Env = { Bindings: StorageKeys };
export const storage = new Hono<Env>();

// A few minutes of memory: the figures change slowly, and the SmileAI screen asks on every open.
let cached: { at: number; value: Storage } | undefined;
const KEEP_MS = 10 * 60_000;

storage.get("/", async (c) => {
  const { CF_ANALYTICS_TOKEN: tok, CF_ACCOUNT_ID: acc } = c.env;
  if (!tok || !acc) return c.json({ error: "Storage figures are not set up on the server" }, 503);
  if (cached && Date.now() - cached.at < KEEP_MS) return c.json(cached.value);
  try {
    const value = await readStorage(tok, acc);
    cached = { at: Date.now(), value };
    return c.json(value);
  } catch (e) {
    console.warn("storage:", e instanceof Error ? e.message : e);
    return c.json({ error: "Cloudflare did not answer" }, 502);
  }
});
