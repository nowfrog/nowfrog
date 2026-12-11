import { Hono } from "hono";

type Bucket = { BACKUP: R2Bucket };

/** Links saved through the Claude connector (`save_link`), waiting for the app to download them into Library › Saved. */
export const SAVED_INBOX_KEY = "saved/inbox.json";
export const SAVED_INBOX_MAX = 500;

export interface SavedInboxLink {
  url: string;
  title?: string;
  tags?: string[];
  note?: string;
  addedAt: string;
}

async function readInbox(bucket: R2Bucket): Promise<SavedInboxLink[]> {
  const o = await bucket.get(SAVED_INBOX_KEY);
  if (!o) return [];
  try {
    const v = await o.json();
    return Array.isArray(v) ? (v as SavedInboxLink[]) : [];
  } catch {
    return [];
  }
}

export async function writeInbox(bucket: R2Bucket, links: SavedInboxLink[]): Promise<void> {
  await bucket.put(SAVED_INBOX_KEY, JSON.stringify(links), { httpMetadata: { contentType: "application/json" } });
}

/** Adds a link unless it is already waiting; false when the inbox is full. */
export async function addToInbox(bucket: R2Bucket, link: SavedInboxLink): Promise<{ added: boolean; waiting: number }> {
  const links = await readInbox(bucket);
  if (links.some((l) => l.url === link.url)) return { added: false, waiting: links.length };
  if (links.length >= SAVED_INBOX_MAX) return { added: false, waiting: links.length };
  links.push(link);
  await writeInbox(bucket, links);
  return { added: true, waiting: links.length };
}

export const saved = new Hono<{ Bindings: Bucket }>();

saved.get("/inbox", async (c) => c.json({ links: await readInbox(c.env.BACKUP) }));

/** The app saved these links: drop them from the inbox. */
saved.post("/inbox/ack", async (c) => {
  let urls: unknown;
  try {
    urls = ((await c.req.json()) as { urls?: unknown }).urls;
  } catch {
    return c.json({ error: "Expected JSON {urls: [url]}" }, 400);
  }
  if (!Array.isArray(urls)) return c.json({ error: "Expected JSON {urls: [url]}" }, 400);
  const done = new Set(urls.filter((u): u is string => typeof u === "string"));
  const left = (await readInbox(c.env.BACKUP)).filter((l) => !done.has(l.url));
  await writeInbox(c.env.BACKUP, left);
  return c.json({ links: left });
});
