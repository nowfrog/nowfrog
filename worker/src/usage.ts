import { Hono } from "hono";
import { readAccountStorage, type AccountStorage } from "./account-storage";
import type { StorageKeys } from "./storage";

/**
 * What each part of nowfrog keeps in the R2 bucket, for the storage bar in Settings › nowfrog. Unlike /storage (the
 * whole account, from Cloudflare's analytics, minutes late), this lists the bucket itself and sums its objects by
 * prefix. Listing costs one class A operation per 1000 objects, so the answer is kept for a few minutes.
 */

// Cloudflare bills R2 in GB of 1,073,741,824 bytes; the free tier is 10 of them (for the whole account).
export const DEFAULT_LIMIT_BYTES = 10 * 1_073_741_824;

/** The bucket bound as BACKUP (wrangler.jsonc): its own listing replaces its analytics reading in the account total. */
export const OWN_BUCKET = "nowfrog-backup";

export type ComponentID = "backup" | "photos" | "music" | "saved" | "presence" | "social" | "other";
const ORDER: ComponentID[] = ["backup", "photos", "music", "saved", "presence", "social", "other"];

interface Count { bytes: number; objects: number }

export interface BucketUsage {
  usedBytes: number;
  limitBytes: number;
  objects: number;
  /** Every component, in a fixed order (the app draws them in this order). */
  components: ({ id: ComponentID } & Count)[];
  /** The phone's backup: the mirrored files, and the copies the Worker keeps of deleted ones (trash/<day>/). */
  backup: { files: number; bytes: number; versions: Count & { days: number } };
  /** Photos: thumbnail packs, and the index (manifest, embeddings, vocabulary). Full photos are never uploaded. */
  photos: { packs: Count; index: Count };
  measuredAt: string;
  /** This bucket's name, as it appears in `account.buckets`. */
  bucket: string;
  /** Every bucket of the account (analytics, up to about an hour late), or why it is not known. */
  account?: AccountStorage;
  /**
   * What the account uses against the free tier: this bucket as listed now, plus the other buckets' latest analytics
   * readings. null when the other buckets are unknown.
   */
  accountUsedBytes?: number | null;
}

/** Adds the account's other buckets to a bucket's own measurement. */
export function withAccount(own: BucketUsage, account: AccountStorage): BucketUsage {
  const others = account.status === "ok" ? account.buckets.filter((b) => b.name !== own.bucket) : [];
  return {
    ...own,
    account,
    accountUsedBytes: account.status === "ok" ? own.usedBytes + others.reduce((s, b) => s + b.bytes, 0) : null,
  };
}

/**
 * The component a key belongs to. The phone's Documents mirror is `documents/<Folder>/…` (backup.ts): Music and
 * Saved are counted on their own, the rest is the backup. `trash/` holds the backup's deleted files.
 */
export function componentOf(key: string): ComponentID {
  if (key.startsWith("documents/Music/")) return "music";
  if (key.startsWith("documents/Saved/") || key.startsWith("saved/")) return "saved";
  if (key.startsWith("documents/") || key.startsWith("trash/")) return "backup";
  if (key.startsWith("photos/")) return "photos";
  if (key.startsWith("presence/")) return "presence";
  if (key.startsWith("rss/")) return "social";
  return "other";
}

/** Lists the whole bucket (pages of up to 1000, R2's most) and sums it up. */
export async function measureBucket(bucket: R2Bucket, limitBytes: number, now = new Date(), pageSize = 1000): Promise<BucketUsage> {
  const sums = new Map<ComponentID, Count>(ORDER.map((id) => [id, { bytes: 0, objects: 0 }]));
  const backup = { files: 0, bytes: 0, versions: { bytes: 0, objects: 0, days: 0 } };
  const photos = { packs: { bytes: 0, objects: 0 }, index: { bytes: 0, objects: 0 } };
  const trashDays = new Set<string>();
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ cursor, limit: pageSize });
    for (const o of page.objects) {
      const id = componentOf(o.key);
      const sum = sums.get(id)!;
      sum.bytes += o.size;
      sum.objects += 1;
      if (o.key.startsWith("trash/")) {
        backup.versions.bytes += o.size;
        backup.versions.objects += 1;
        trashDays.add(o.key.split("/")[1] ?? "");
      } else if (id === "backup") {
        backup.files += 1;
        backup.bytes += o.size;
      } else if (id === "photos") {
        const part = o.key.startsWith("photos/v1/packs/") ? photos.packs : photos.index;
        part.bytes += o.size;
        part.objects += 1;
      }
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  backup.versions.days = trashDays.size;
  const components = ORDER.map((id) => ({ id, ...sums.get(id)! }));
  return {
    usedBytes: components.reduce((s, c) => s + c.bytes, 0),
    limitBytes,
    objects: components.reduce((s, c) => s + c.objects, 0),
    components,
    backup,
    photos,
    measuredAt: now.toISOString(),
    bucket: OWN_BUCKET,
  };
}

/** STORAGE_LIMIT_BYTES (wrangler.jsonc vars): the limit the bar is drawn against. */
export function limitFrom(raw: string | undefined): number {
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? n : DEFAULT_LIMIT_BYTES;
}

type Env = { Bindings: StorageKeys & { BACKUP: R2Bucket; STORAGE_LIMIT_BYTES?: string } };
export const usage = new Hono<Env>();

const KEEP_MS = 10 * 60_000;
let cached: { at: number; value: BucketUsage } | undefined;

export function resetUsageCache() {
  cached = undefined;
}

usage.get("/", async (c) => {
  if (cached && Date.now() - cached.at < KEEP_MS) return c.json(cached.value);
  const [own, account] = await Promise.all([
    measureBucket(c.env.BACKUP, limitFrom(c.env.STORAGE_LIMIT_BYTES)),
    readAccountStorage(c.env.CF_ANALYTICS_TOKEN, c.env.CF_ACCOUNT_ID),
  ]);
  // the status only: never the token, the account or the bucket names
  console.log("usage: account storage", account.status);
  const value = withAccount(own, account);
  cached = { at: Date.now(), value };
  return c.json(value);
});
