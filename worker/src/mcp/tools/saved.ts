import { addToInbox } from "../../saved";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { limitProp, matches } from "./backend";
import { changed } from "./life";
import { pinned, queue, resolve, stillThere, type Named } from "./life-common";
import { listDocs, readDoc } from "./phone";

/** Library › Saved: Claude can add a link; the phone downloads the page, video or post the next time nowfrog opens. */
const saveLink: Tool = {
  name: "save_link",
  title: "Saved: keep a link",
  description:
    "Saves a web page, YouTube video, Instagram/TikTok/X/Reddit post or file link to Andrea's nowfrog Library › Saved. " +
    "The iPhone downloads it for offline reading or viewing the next time nowfrog opens. Additive: nothing is published or deleted.",
  input: schema({
    url: { type: "string", format: "uri", maxLength: 2000, description: "http(s) address" },
    title: { type: "string", maxLength: 300 },
    tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    note: { type: "string", maxLength: 500 },
  }, ["url"]),
  kind: "write",
  async run(ctx, a) {
    let url: URL;
    try {
      url = new URL(String(a.url).trim());
    } catch {
      throw new ToolError("Not a valid address");
    }
    if (url.protocol !== "https:" && url.protocol !== "http:") throw new ToolError("Only http and https links can be saved");
    url.hash = "";
    const tags = Array.isArray(a.tags) ? [...new Set((a.tags as string[]).map((t) => t.trim()).filter(Boolean))] : undefined;
    const r = await addToInbox(ctx.env.BACKUP, {
      url: url.toString(),
      title: typeof a.title === "string" && a.title.trim() ? a.title.trim() : undefined,
      tags: tags?.length ? tags : undefined,
      note: typeof a.note === "string" && a.note.trim() ? a.note.trim() : undefined,
      addedAt: ctx.now.toISOString(),
    });
    if (!r.added && r.waiting >= 500) throw new ToolError("Too many links are waiting for the phone; open nowfrog first");
    return {
      url: url.toString(),
      already_waiting: !r.added,
      note: "Saved. The iPhone downloads it into Library › Saved the next time nowfrog opens.",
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

export const savedTools: Tool[] = [saveLink, savedList, savedUpdate, savedDelete];
