import { addFileToInbox, addToInbox, safeFilename, SAVED_FILE_MAX_BYTES } from "../../saved";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { limitProp, matches } from "./backend";
import { changed } from "./life";
import { pinned, queue, resolve, stillThere, type Named } from "./life-common";
import { listDocs, readDoc } from "./phone";

/** Queues a link for the phone (save_link, and saved_add_file given an address). */
async function queueLink(ctx: ToolCtx, raw: unknown, title: unknown, tags: unknown, note: unknown) {
  let url: URL;
  try {
    url = new URL(String(raw).trim());
  } catch {
    throw new ToolError("Not a valid address");
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") throw new ToolError("Only http and https links can be saved");
  url.hash = "";
  const list = cleanTags(tags);
  const r = await addToInbox(ctx.env.BACKUP, {
    url: url.toString(),
    title: typeof title === "string" && title.trim() ? title.trim() : undefined,
    tags: list,
    note: typeof note === "string" && note.trim() ? note.trim() : undefined,
    addedAt: ctx.now.toISOString(),
  });
  if (!r.added && r.waiting >= 500) throw new ToolError("Too many links are waiting for the phone; open nowfrog first");
  return { url: url.toString(), already_waiting: !r.added };
}

function cleanTags(tags: unknown): string[] | undefined {
  const list = Array.isArray(tags) ? [...new Set((tags as string[]).map((t) => t.trim()).filter(Boolean))] : [];
  return list.length ? list : undefined;
}

/** Library › Saved: Claude can add a link; the phone downloads the page, video or post the next time nowfrog opens. */
const saveLink: Tool = {
  name: "save_link",
  title: "Saved: keep a link",
  description:
    "Saves a web page, YouTube video, Instagram/TikTok/X/Reddit post or file link (PDF, image, video, document: kept as the file) " +
    "to Andrea's nowfrog Library › Saved. The iPhone downloads it for offline reading or viewing the next time nowfrog opens, " +
    "after Andrea taps Save. Additive: nothing is published or deleted.",
  input: schema({
    url: { type: "string", format: "uri", maxLength: 2000, description: "http(s) address" },
    title: { type: "string", maxLength: 300 },
    tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    note: { type: "string", maxLength: 500 },
  }, ["url"]),
  kind: "write",
  async run(ctx, a) {
    const r = await queueLink(ctx, a.url, a.title, a.tags, a.note);
    return { ...r, note: "Saved. The iPhone downloads it into Library › Saved the next time nowfrog opens." };
  },
};

/** 10 MB decoded is at most this many base64 characters. */
const MAX_BASE64 = Math.ceil(SAVED_FILE_MAX_BYTES / 3) * 4;

/** Standard or URL-safe base64, with or without a `data:…;base64,` prefix and line breaks; null when it is not base64. */
export function decodeBase64(raw: string): Uint8Array | null {
  let t = raw.trim();
  const comma = t.startsWith("data:") ? t.indexOf(",") : -1;
  if (comma >= 0) t = t.slice(comma + 1);
  t = t.replace(/\s+/g, "").replace(/-/g, "+").replace(/_/g, "/");
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(t)) return null;
  if (t.length % 4) t += "=".repeat(4 - (t.length % 4));
  try {
    const bin = atob(t);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

const mb = (n: number) => (n / (1024 * 1024)).toFixed(1);

/** Library › Saved: a file Claude made or has (base64, up to 10 MB) or a file's address. */
const savedAddFile: Tool = {
  name: "saved_add_file",
  title: "Saved: keep a file",
  description:
    "Keeps a file in Andrea's nowfrog Library › Saved: either its content (content_base64, at most 10 MB decoded, with filename " +
    "including the extension, e.g. \"notes.md\") or its http(s) address (url; the phone downloads it like save_link). The file waits " +
    "on the nowfrog server until the iPhone imports it the next time nowfrog opens, then the server copy is deleted; it appears in " +
    "Saved after Andrea taps Save. Additive: nothing is published or deleted.",
  input: schema({
    filename: { type: "string", maxLength: 200, description: "File name with extension (required with content_base64)" },
    content_base64: { type: "string", maxLength: 20_000_000, description: "The file's bytes in base64 (at most 10 MB decoded)" },
    url: { type: "string", format: "uri", maxLength: 2000, description: "Instead of content: the file's http(s) address" },
    title: { type: "string", maxLength: 300 },
    tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    note: { type: "string", maxLength: 500 },
  }),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const hasContent = typeof a.content_base64 === "string";
    if (hasContent === (typeof a.url === "string")) throw new ToolError("Give either content_base64 (with filename) or url.");
    if (!hasContent) {
      const stem = typeof a.filename === "string" ? a.filename.trim().replace(/\.[^.]*$/, "") : "";
      const r = await queueLink(ctx, a.url, typeof a.title === "string" && a.title.trim() ? a.title : stem || undefined, a.tags, a.note);
      return { ...r, note: "Saved. The iPhone downloads the file into Library › Saved the next time nowfrog opens." };
    }
    if (typeof a.filename !== "string" || !a.filename.trim()) throw new ToolError("filename is required with content_base64 (e.g. \"notes.md\").");
    const raw = a.content_base64 as string;
    if (raw.replace(/\s+/g, "").length > MAX_BASE64 + 200) {
      throw new ToolError(`The file is about ${mb((raw.length * 3) / 4)} MB; saved_add_file takes at most 10 MB. ` +
        "For a bigger file pass its address as url (or use save_link).");
    }
    const body = decodeBase64(raw);
    if (!body) throw new ToolError("content_base64 is not valid base64.");
    if (body.byteLength === 0) throw new ToolError("The file is empty.");
    if (body.byteLength > SAVED_FILE_MAX_BYTES) {
      throw new ToolError(`The file is ${mb(body.byteLength)} MB; saved_add_file takes at most 10 MB. ` +
        "For a bigger file pass its address as url (or use save_link).");
    }
    const filename = safeFilename(a.filename);
    const r = await addFileToInbox(ctx.env.BACKUP, body, {
      filename,
      title: typeof a.title === "string" && a.title.trim() ? a.title.trim() : undefined,
      tags: cleanTags(a.tags),
      note: typeof a.note === "string" && a.note.trim() ? a.note.trim() : undefined,
      addedAt: ctx.now.toISOString(),
    });
    if (typeof r === "string") throw new ToolError(r);
    return {
      id: r.id, filename: r.filename, bytes: r.bytes,
      note: "Kept. The iPhone imports it into Library › Saved the next time nowfrog opens (after Andrea taps Save); the server copy is then deleted.",
    };
  },
};

// What is already saved lives on the phone (Documents/Saved/<id>/item.json, in the backup); changes go through the
// phone command inbox like the other phone-only sections.

interface SavedRef extends Named { raw: any }

async function savedItems(ctx: ToolCtx): Promise<SavedRef[]> {
  const keys = (await listDocs(ctx, "Saved")).filter((k) => /^Saved\/[^/]+\/item\.json$/.test(k)).slice(0, 1000);
  const out: SavedRef[] = [];
  for (const k of keys) {
    const it = await readDoc<any>(ctx, k);
    if (typeof it?.id === "string" && typeof it.title === "string") out.push({ id: it.id, name: it.title, raw: it });
  }
  return out.sort((x, y) => String(y.raw.savedAt ?? "").localeCompare(String(x.raw.savedAt ?? "")));
}

const savedFp = (x: SavedRef) => JSON.stringify([x.raw.title, x.raw.url ?? null]);
const hint = "Use saved_list to find it.";

const savedList: Tool = {
  name: "saved_list",
  title: "Saved: list",
  description: "What is in Andrea's Library › Saved (pages, videos, posts, files kept on the phone), newest first, as of the last phone backup: title, site, tags, read/favourite, state. Filter by text or tag.",
  input: schema({
    query: { type: "string", maxLength: 200 }, tag: { type: "string", maxLength: 40 },
    unread: { type: "boolean" }, favorites: { type: "boolean" }, limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const tag = typeof a.tag === "string" ? a.tag.trim().toLowerCase() : "";
    const list = (await savedItems(ctx)).filter((x) => matches(a.query, x.raw.title, x.raw.site, x.raw.url, x.raw.excerpt)
      && (!tag || (x.raw.tags ?? []).some((t: string) => t.toLowerCase() === tag))
      && (!a.unread || !x.raw.isRead) && (!a.favorites || x.raw.isFavorite));
    return {
      total: list.length,
      items: list.slice(0, a.limit ?? 25).map((x) => ({
        id: x.id, title: x.raw.title, kind: x.raw.kind, site: x.raw.site || undefined, url: x.raw.url || undefined,
        saved_at: x.raw.savedAt, tags: x.raw.tags?.length ? x.raw.tags : undefined, read: !!x.raw.isRead, favorite: !!x.raw.isFavorite,
        state: x.raw.state,
      })),
    };
  },
};

const savedUpdate: Tool = {
  name: "saved_update",
  title: "Saved: tags, read, favourite, title",
  description: "Changes a saved item (by id or title): replaces its tags, marks it read/unread (read = done with it), favourite, or renames it. Applied on the phone the next time nowfrog opens.",
  input: schema({
    item: { type: "string", maxLength: 300, description: "Saved item id or title" },
    tags: { type: "array", maxItems: 20, items: { type: "string", maxLength: 40 } },
    read: { type: "boolean" }, favorite: { type: "boolean" }, title: { type: "string", minLength: 1, maxLength: 300 },
  }, ["item"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["tags", "read", "favorite", "title"]);
    const x = resolve(await savedItems(ctx), a.item, "saved item", hint);
    const tags = Array.isArray(a.tags) ? [...new Set((a.tags as string[]).map((t) => t.trim().replace(/^#/, "")).filter(Boolean))] : undefined;
    return queue(ctx, "saved.update", { itemId: x.id, tags, read: a.read, favorite: a.favorite, title: a.title }, `Edit saved “${x.name}”`);
  },
};

const savedDelete: Tool = {
  name: "saved_delete",
  title: "Saved: delete",
  description: "Prepares deleting a saved item and its downloaded files from the phone. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ item: { type: "string", maxLength: 300 } }, ["item"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const x = resolve(await savedItems(ctx), a.item, "saved item", hint);
    return pinned(`Delete “${x.name}”${x.raw.site ? ` (${x.raw.site})` : ""} from Saved, with its downloaded files`, { id: x.id, fp: savedFp(x) });
  },
  async run(ctx, a) {
    const x = stillThere(await savedItems(ctx), a.target, savedFp, "saved item");
    return queue(ctx, "saved.delete", { itemId: x.id }, `Delete saved “${x.name}”`);
  },
};

export const savedTools: Tool[] = [saveLink, savedAddFile, savedList, savedUpdate, savedDelete];
