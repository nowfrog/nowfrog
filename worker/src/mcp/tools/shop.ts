import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { callService, limitProp, matches, num } from "./backend";

/** FrogShop (inventory, listings, sales), ExploreIT (photo metadata), SmileAI (library metadata): the reads. Changes are in server-write.ts. */

// MARK: FrogShop

export interface Mirror {
  oggetto: any[];
  annuncio: any[];
  oggetto_annuncio: { oggetto_id: number; annuncio_id: number }[];
  recipiente: any[];
}

export async function mirror(ctx: ToolCtx): Promise<Mirror> {
  const r = await callService<any>(ctx, "frogshop", "api/specchio");
  const rows = r?.righe ?? {};
  return {
    oggetto: Array.isArray(rows.oggetto) ? rows.oggetto : [],
    annuncio: Array.isArray(rows.annuncio) ? rows.annuncio : [],
    oggetto_annuncio: Array.isArray(rows.oggetto_annuncio) ? rows.oggetto_annuncio : [],
    recipiente: Array.isArray(rows.recipiente) ? rows.recipiente : [],
  };
}

export function listingsByItem(m: Mirror): Map<number, any[]> {
  const byId = new Map(m.annuncio.map((a) => [a.id, a]));
  const out = new Map<number, any[]>();
  for (const l of m.oggetto_annuncio) {
    const a = byId.get(l.annuncio_id);
    if (!a) continue;
    out.set(l.oggetto_id, [...(out.get(l.oggetto_id) ?? []), a]);
  }
  return out;
}

export function itemsByListing(m: Mirror): Map<number, any[]> {
  const byId = new Map(m.oggetto.map((o) => [o.id, o]));
  const out = new Map<number, any[]>();
  for (const l of m.oggetto_annuncio) {
    const o = byId.get(l.oggetto_id);
    if (!o || o.assorbito_il) continue;
    out.set(l.annuncio_id, [...(out.get(l.annuncio_id) ?? []), o]);
  }
  return out;
}

const isSoldItem = (o: any) => o.stato === "venduto" && !!o.cestinato_il;
const isOpenState = (s: string) => s === "attivo" || s === "bozza";

/**
 * What a listing is really doing, given its items. FrogShop's "Mark sold" puts the item in the trash and leaves its
 * listing "attivo", so that Restore can undo the sale; the server writes "venduto" on the listing only at Delete
 * Forever (dati.ts segnaVenduto / elimina). Read raw, a sold item's listing looked active. A listing whose items are all
 * in the trash, at least one sold, is "venduto"; a lot that still holds a live item stays as it is.
 * Same rule as the app (NowfrogCore `ShopCatalog.state(of:)`).
 */
export function listingState(l: any, owners: any[]): string {
  const state = String(l.stato ?? "attivo");
  if (!isOpenState(state) || !owners.length) return state;
  return owners.every((o) => o.cestinato_il) && owners.some(isSoldItem) ? "venduto" : state;
}

/** Still selling: "attivo" by the rule above and holding an item not in the trash (or linked to no item). */
export function isActiveListing(l: any, owners: any[]): boolean {
  return listingState(l, owners) === "attivo" && (!owners.length || owners.some((o) => !o.cestinato_il));
}

/** Sold = stato "venduto" with cestinato_il (the sale time); the amount is the sold listing's prezzo_finale, else the item's. */
export function sales(m: Mirror, since: number) {
  const links = listingsByItem(m);
  return m.oggetto
    .filter((o) => o.stato === "venduto" && o.cestinato_il && !o.assorbito_il && Date.parse(o.cestinato_il) >= since)
    .map((o) => {
      const ls = links.get(o.id) ?? [];
      // The listing that sold: the one with the amount received, else one already closed as sold, else the only one.
      const sold = ls.find((l) => num(l.prezzo_finale) !== undefined) ?? ls.find((l) => l.stato === "venduto") ?? ls[0];
      const amount = num(sold?.prezzo_finale) ?? num(o.prezzo_finale);
      return { id: o.id, title: o.titolo, sold_at: o.cestinato_il, amount, currency: sold?.valuta ?? "EUR", platform: sold?.piattaforma };
    })
    .sort((a, b) => String(b.sold_at).localeCompare(String(a.sold_at)));
}

const shopInventory: Tool = {
  name: "shop_inventory",
  title: "FrogShop: inventory",
  description: "FrogShop inventory: counts by state (for sale, not listed, missing), containers, the total asking price of active listings, and items matching a search (title, container number or name).",
  input: schema({
    query: { type: "string", maxLength: 100 },
    state: { type: "string", enum: ["in_vendita", "non_listato", "introvabile", "venduto"] },
    container: { type: "integer", minimum: 0, maximum: 100000, description: "Container number" },
    in_trash: { type: "boolean", description: "List the trash instead (thrown away or sold items, which can be restored or deleted forever)" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const m = await mirror(ctx);
    const containers = new Map(m.recipiente.map((r) => [r.id, r]));
    const links = listingsByItem(m);
    const owners = itemsByListing(m);
    const live = m.oggetto.filter((o) => !o.cestinato_il && !o.assorbito_il);
    const byState: Record<string, number> = {};
    for (const o of live) byState[o.stato ?? "?"] = (byState[o.stato ?? "?"] ?? 0) + 1;
    // A sold item's listing stays "attivo" on the server until Delete Forever: not an active listing.
    const active = m.annuncio.filter((l) => isActiveListing(l, owners.get(l.id) ?? []));
    let asking = 0;
    for (const l of active) asking += num(l.prezzo) ?? 0;
    const pool = a.in_trash ? m.oggetto.filter((o) => o.cestinato_il && !o.assorbito_il)
      : a.state === "venduto" ? m.oggetto.filter((o) => o.stato === "venduto" && o.cestinato_il) : live;
    const items = pool.filter((o) => {
      const c = containers.get(o.recipiente_id);
      if (a.state && o.stato !== a.state) return false;
      if (a.container !== undefined && c?.numero !== a.container) return false;
      return matches(a.query, o.titolo, c?.nome, c?.numero, o.note);
    }).map((o) => {
      const c = containers.get(o.recipiente_id);
      const ls = (links.get(o.id) ?? []).map((l) => ({ listing_id: l.id, platform: l.piattaforma, price: num(l.prezzo), state: listingState(l, owners.get(l.id) ?? []), url: l.url }));
      return {
        id: o.id, title: o.titolo, state: o.stato, lego: o.e_lego ? true : undefined, container: c ? `${c.numero} ${c.nome ?? ""}`.trim() : undefined,
        listings: ls.length ? ls : undefined, trashed_at: o.cestinato_il ?? undefined,
      };
    });
    return {
      items_in_stock: live.length, by_state: byState, containers: m.recipiente.length, active_listings: active.length,
      active_asking_total_eur: Math.round(asking * 100) / 100, matching: items.length, items: items.slice(0, a.limit ?? 25),
    };
  },
};

const shopSales: Tool = {
  name: "shop_sales",
  title: "FrogShop: sales",
  description: "FrogShop items sold in the last N days (default 30) with amount and platform, newest first, and the total.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 3650 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const list = sales(await mirror(ctx), ctx.now.getTime() - (a.days ?? 30) * 86_400_000);
    const total = list.reduce((s, x) => s + (x.amount ?? 0), 0);
    return { days: a.days ?? 30, count: list.length, total_eur: Math.round(total * 100) / 100, sales: list.slice(0, a.limit ?? 25) };
  },
};

const shopItem: Tool = {
  name: "shop_item",
  title: "FrogShop: item details",
  description: "One FrogShop item with its notes and listings (platform, asking price, final price, link).",
  input: schema({ id: { type: "integer", minimum: 1, maximum: 1_000_000_000 } }, ["id"]),
  kind: "read",
  async run(ctx, a) {
    const r = await callService<any>(ctx, "frogshop", `api/oggetto/${a.id}`);
    const o = r?.oggetto;
    if (!o) throw new ToolError(`No item ${a.id}`);
    const annunci = (r.annunci ?? []) as any[];
    // Sold and in the trash: its listings still say "attivo" until Delete Forever. The mirror says whether another,
    // live item shares one of them (a lot that keeps selling).
    let owners = new Map<number, any[]>();
    if (isSoldItem(o) && annunci.some((l) => isOpenState(String(l.stato ?? "attivo")))) {
      owners = itemsByListing(await mirror(ctx));
    }
    const stateOf = (l: any) => listingState(l, owners.get(l.id) ?? (isSoldItem(o) ? [o] : []));
    return {
      id: o.id, title: o.titolo, state: o.stato, notes: o.note || undefined, created: o.creato_il, sold_or_trashed_at: o.cestinato_il ?? undefined,
      final_price: num(o.prezzo_finale), photos: Array.isArray(r.foto) ? r.foto.length : 0,
      listings: annunci.map((l) => ({ id: l.id, platform: l.piattaforma, title: l.titolo, price: num(l.prezzo), final_price: num(l.prezzo_finale), state: stateOf(l), url: l.url, sold_at: l.venduto_il ?? undefined })),
    };
  },
};

// MARK: ExploreIT

const explorePhotos: Tool = {
  name: "exploreit_photos",
  title: "ExploreIT: photos",
  description: "ExploreIT photo metadata (no images): filter by hashtag or text and minimum rating (5 = liked); newest first. Also returns the most used hashtags.",
  input: schema({ hashtag: { type: "string", maxLength: 80 }, min_rating: { type: "integer", minimum: 0, maximum: 5 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const list = await callService<any[]>(ctx, "exploreit", "api/photos");
    const photos = (Array.isArray(list) ? list : []).map((p) => ({
      id: p.id, filename: p.filename, hashtags: String(p.hashtags ?? "").split(/\s+/).filter((h) => h.startsWith("#")),
      rating: num(p.rating) ?? 0, date: new Date(num(p.created_at) ?? num(p.timestamp) ?? 0).toISOString().slice(0, 10),
    }));
    const counts = new Map<string, number>();
    for (const p of photos) for (const h of p.hashtags) counts.set(h.toLowerCase(), (counts.get(h.toLowerCase()) ?? 0) + 1);
    const tag = a.hashtag ? "#" + a.hashtag.replace(/^#/, "").toLowerCase() : null;
    const hits = photos.filter((p) => (!tag || p.hashtags.some((h) => h.toLowerCase() === tag)) && p.rating >= (a.min_rating ?? 0))
      .sort((x, y) => y.date.localeCompare(x.date));
    return {
      total_photos: photos.length, matching: hits.length, photos: hits.slice(0, a.limit ?? 25),
      top_hashtags: [...counts.entries()].sort((x, y) => y[1] - x[1]).slice(0, 25).map(([h, n]) => ({ hashtag: h, photos: n })),
    };
  },
};

// MARK: SmileAI

const smileLibrary: Tool = {
  name: "smileai_library",
  title: "SmileAI: library",
  description: "SmileAI library metadata (no media): the AI gallery (ai) and the Shorts feed (tiky), filtered by text (name, tag, model, prompt) or type; newest first, plus storage use.",
  input: schema({
    folder: { type: "string", enum: ["ai", "tiky", "both"] },
    type: { type: "string", enum: ["image", "video"] },
    query: { type: "string", maxLength: 100 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const folders = a.folder === "ai" ? ["ai"] : a.folder === "tiky" ? ["tiky"] : ["ai", "tiky"];
    const lists = await Promise.all(folders.map(async (f) => {
      const r = await callService<any>(ctx, "smileai", `api/${f}`);
      return ((r?.items ?? []) as any[]).map((i) => ({ folder: f, ...i }));
    }));
    const storage = await callService<any>(ctx, "smileai", "api/storage-info").catch(() => null);
    const items = lists.flat().filter((i) => (!a.type || i.type === a.type) && matches(a.query, i.name, i.tag, i.model, i.prompt))
      .sort((x, y) => String(y.date ?? "").localeCompare(String(x.date ?? "")));
    const byTag: Record<string, number> = {};
    for (const i of items) if (i.tag) byTag[i.tag] = (byTag[i.tag] ?? 0) + 1;
    return {
      total: items.length, by_tag: byTag,
      storage: storage ? { used_gb: Math.round((num(storage.usedBytes) ?? 0) / 1e7) / 100, max_gb: Math.round((num(storage.maxBytes) ?? 0) / 1e7) / 100 } : undefined,
      items: items.slice(0, a.limit ?? 25).map((i) => ({
        folder: i.folder, name: i.name, type: i.type, date: i.date, size_mb: Math.round((num(i.size) ?? 0) / 1e4) / 100, tag: i.tag ?? undefined, model: i.model ?? undefined,
        prompt: typeof i.prompt === "string" ? i.prompt.slice(0, 300) : undefined,
      })),
    };
  },
};

export const shopTools: Tool[] = [shopInventory, shopSales, shopItem, explorePhotos, smileLibrary];
