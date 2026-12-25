/**
 * Every R2 bucket of the Cloudflare account, from the GraphQL Analytics API (r2StorageAdaptiveGroups), so the storage
 * bar in Settings › nowfrog can show the account's real free space: R2's 10 GB free tier is for the whole account
 * (SmileAI, ExploreIT… have their own buckets). Cloudflare updates these readings with a delay (up to about an hour).
 * Needs the secrets CF_ANALYTICS_TOKEN (permission Account › Account Analytics › Read) and CF_ACCOUNT_ID; neither is
 * ever logged or returned.
 */

export interface AccountBucket {
  name: string;
  bytes: number;
  objects: number;
}

export type AccountStorage =
  | { status: "ok"; buckets: AccountBucket[]; measuredAt: string | null }
  | { status: "missing-permission" | "not-configured" | "unavailable"; message: string };

export const MISSING_PERMISSION =
  "The Worker's CF_ANALYTICS_TOKEN cannot read R2 analytics: it needs the permission Account › Account Analytics › Read " +
  "(for this account), or it is no longer valid.";
export const NOT_CONFIGURED = "CF_ANALYTICS_TOKEN or CF_ACCOUNT_ID is not set on the Worker.";

interface Group {
  max?: { payloadSize?: number; metadataSize?: number; objectCount?: number };
  dimensions?: { bucketName?: string; datetime?: string };
}

type GraphQLError = { message?: string; extensions?: { code?: string } };

/** An error that says the token may not read this account's analytics (or is not a valid token). */
export function isPermissionError(errors: GraphQLError[]): boolean {
  return errors.some((e) => /authz|authn|unauthori[sz]ed|forbidden/i.test(e.extensions?.code ?? "") ||
    /not authorized|authentication|permission|forbidden|unauthori[sz]ed|access denied/i.test(e.message ?? ""));
}

/** Every bucket once, at its latest reading (biggest first). */
export function parseAccountBuckets(json: unknown): AccountStorage {
  const root = json as { errors?: GraphQLError[] | null; data?: { viewer?: { accounts?: { r2StorageAdaptiveGroups?: Group[] }[] } } };
  if (root.errors?.length) {
    return isPermissionError(root.errors)
      ? { status: "missing-permission", message: MISSING_PERMISSION }
      : { status: "unavailable", message: "Cloudflare could not give the account's storage." };
  }
  const groups = root.data?.viewer?.accounts?.[0]?.r2StorageAdaptiveGroups;
  if (!Array.isArray(groups)) return { status: "unavailable", message: "Unexpected answer from Cloudflare." };
  const latest = new Map<string, AccountBucket & { at: string }>();
  for (const g of groups) {
    const name = g.dimensions?.bucketName;
    if (!name) continue;
    const at = g.dimensions?.datetime ?? "";
    const seen = latest.get(name);
    if (seen && seen.at >= at) continue;
    latest.set(name, { name, at, bytes: (g.max?.payloadSize ?? 0) + (g.max?.metadataSize ?? 0), objects: g.max?.objectCount ?? 0 });
  }
  const buckets = [...latest.values()].map(({ name, bytes, objects }) => ({ name, bytes, objects })).sort((a, b) => b.bytes - a.bytes);
  const times = [...latest.values()].map((b) => b.at).filter(Boolean).sort();
  return { status: "ok", buckets, measuredAt: times.length ? times[times.length - 1] : null };
}

/** Asks Cloudflare for the last three days of readings (a bucket left untouched still has one a day). Never throws. */
export async function readAccountStorage(token: string | undefined, account: string | undefined,
                                         fetcher: (req: Request) => Promise<Response> = fetch, now = new Date()): Promise<AccountStorage> {
  if (!token || !account) return { status: "not-configured", message: NOT_CONFIGURED };
  const since = new Date(now.getTime() - 3 * 86_400_000).toISOString().replace(/\.\d+Z$/, "Z");
  const query = `{viewer{accounts(filter:{accountTag:${JSON.stringify(account)}}){r2StorageAdaptiveGroups(limit:1000,` +
    `filter:{datetime_geq:${JSON.stringify(since)}},orderBy:[datetime_DESC]){max{payloadSize metadataSize objectCount}` +
    `dimensions{bucketName datetime}}}}}`;
  try {
    const r = await fetcher(new Request("https://api.cloudflare.com/client/v4/graphql", {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ query }),
    }));
    if (r.status === 401 || r.status === 403) return { status: "missing-permission", message: MISSING_PERMISSION };
    const body = await r.json().catch(() => undefined);
    if (!r.ok && !(body as { errors?: unknown } | undefined)?.errors) {
      return { status: "unavailable", message: `Cloudflare answered ${r.status}.` };
    }
    return parseAccountBuckets(body);
  } catch {
    return { status: "unavailable", message: "Cloudflare did not answer." };
  }
}
