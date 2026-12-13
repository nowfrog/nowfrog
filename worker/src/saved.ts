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

/**
 * Files Claude sent (`saved_add_file`): the list in `saved/files.json`, the bytes in `saved/files/<id>` until the app
 * imports them and acknowledges (then the transit copy is deleted). Kept apart from the links so an older app,
 * which reads only `links`, is not confused by them.
 */
export const SAVED_FILES_KEY = "saved/files.json";
export const SAVED_FILE_PREFIX = "saved/files/";
export const SAVED_FILE_MAX_BYTES = 10 * 1024 * 1024;
export const SAVED_FILES_MAX = 50;
export const SAVED_FILES_TOTAL_MAX = 200 * 1024 * 1024;

export interface SavedInboxFile {
  id: string;
  filename: string;
  bytes: number;
  contentType: string;
  title?: string;
  tags?: string[];
  note?: string;
  addedAt: string;
}

async function readFiles(bucket: R2Bucket): Promise<SavedInboxFile[]> {
  const o = await bucket.get(SAVED_FILES_KEY);
  if (!o) return [];
  try {
    const v = await o.json();
    return Array.isArray(v) ? (v as SavedInboxFile[]) : [];
  } catch {
    return [];
  }
}

async function writeFiles(bucket: R2Bucket, files: SavedInboxFile[]): Promise<void> {
  await bucket.put(SAVED_FILES_KEY, JSON.stringify(files), { httpMetadata: { contentType: "application/json" } });
}

const FILE_ID = /^[A-Za-z0-9_-]{1,64}$/;

/** A plain file name: the last path segment, no control or reserved characters, at most 120 characters. */
export function safeFilename(raw: string): string {
  const last = raw.split(/[\\/]/).pop() ?? "";
  let name = last.replace(/[\u0000-\u001f\u007f:*?"<>|]/g, "-").replace(/^[.\s]+/, "").trim();
  if (name.length > 120) {
    const dot = name.lastIndexOf(".");
    const ext = dot > 0 && name.length - dot <= 10 ? name.slice(dot) : "";
    name = name.slice(0, 120 - ext.length) + ext;
  }
  return name || "file";
}

const TYPES: Record<string, string> = {
  pdf: "application/pdf", txt: "text/plain", md: "text/markdown", csv: "text/csv", json: "application/json", html: "text/html",
  jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", heic: "image/heic",
  mp4: "video/mp4", mov: "video/quicktime", mp3: "audio/mpeg", m4a: "audio/mp4", epub: "application/epub+zip", zip: "application/zip",
  doc: "application/msword", docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
};

export function contentTypeFor(filename: string): string {
  const dot = filename.lastIndexOf(".");
  return (dot > 0 && TYPES[filename.slice(dot + 1).toLowerCase()]) || "application/octet-stream";
}

/** Keeps a file for the phone; a string says why it was refused (too many or too much waiting). */
export async function addFileToInbox(
  bucket: R2Bucket, body: Uint8Array, meta: Omit<SavedInboxFile, "id" | "bytes" | "contentType">,
): Promise<SavedInboxFile | string> {
  const files = await readFiles(bucket);
  if (files.length >= SAVED_FILES_MAX) return `${files.length} files are already waiting for the phone; open nowfrog first`;
  const waiting = files.reduce((n, f) => n + (f.bytes || 0), 0);
  if (waiting + body.byteLength > SAVED_FILES_TOTAL_MAX) return "Too much is waiting for the phone (200 MB); open nowfrog first";
  const file: SavedInboxFile = {
    ...meta, id: crypto.randomUUID(), bytes: body.byteLength, contentType: contentTypeFor(meta.filename),
  };
  await bucket.put(SAVED_FILE_PREFIX + file.id, body, {
    httpMetadata: { contentType: file.contentType }, customMetadata: { filename: file.filename },
  });
  files.push(file);
  await writeFiles(bucket, files);
  return file;
}

export const saved = new Hono<{ Bindings: Bucket }>();

saved.get("/inbox", async (c) => c.json({ links: await readInbox(c.env.BACKUP), files: await readFiles(c.env.BACKUP) }));

/** A waiting file's bytes, for the app to import. */
saved.get("/files/:id", async (c) => {
  const id = c.req.param("id");
  if (!FILE_ID.test(id)) return c.json({ error: "Not found" }, 404);
  const o = await c.env.BACKUP.get(SAVED_FILE_PREFIX + id);
  if (!o) return c.json({ error: "Not found" }, 404);
  return new Response(o.body, {
    headers: { "Content-Type": o.httpMetadata?.contentType ?? "application/octet-stream", "Content-Length": String(o.size) },
  });
});

/** The app saved these links and files: drop them from the inbox (and the files' transit copies). */
saved.post("/inbox/ack", async (c) => {
  let body: { urls?: unknown; files?: unknown };
  try {
    body = (await c.req.json()) as { urls?: unknown; files?: unknown };
  } catch {
    return c.json({ error: "Expected JSON {urls: [url], files: [id]}" }, 400);
  }
  const { urls, files } = body ?? {};
  if (!Array.isArray(urls) && !Array.isArray(files)) return c.json({ error: "Expected JSON {urls: [url], files: [id]}" }, 400);
  let left = await readInbox(c.env.BACKUP);
  if (Array.isArray(urls)) {
    const done = new Set(urls.filter((u): u is string => typeof u === "string"));
    left = left.filter((l) => !done.has(l.url));
    await writeInbox(c.env.BACKUP, left);
  }
  let leftFiles = await readFiles(c.env.BACKUP);
  if (Array.isArray(files)) {
    const done = new Set(files.filter((f): f is string => typeof f === "string" && FILE_ID.test(f)));
    if (done.size) {
      await c.env.BACKUP.delete([...done].map((id) => SAVED_FILE_PREFIX + id));
      leftFiles = leftFiles.filter((f) => !done.has(f.id));
      await writeFiles(c.env.BACKUP, leftFiles);
    }
  }
  return c.json({ links: left, files: leftFiles });
});
