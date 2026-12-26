import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema, type PropSchema } from "../validate";
import { limitProp, matches, norm, num } from "./backend";
import { photoProps, releaseStaged, stagePhoto } from "./file-input";
import { byName, changed, newId } from "./life";
import { dateProp, money, pendingCommands, pinned, queue, requireAmounts, stillThere, todayIn, zoneOf, type Named } from "./life-common";
import { readDoc, requireSection } from "./phone";

/**
 * Life › Inventory (`Documents/Inventory/inventory.json` in the latest phone backup): physical objects with their
 * category, place, quantity and prices. Reads come from the backup; changes are queued for the phone like the
 * Wardrobe's (`inventory.item_*`), photos staged privately for it. Prices appear only with the amounts permission,
 * as in Finance. Prices and values are per piece; an object is worth that times its quantity.
 */

export const INVENTORY_FILE = "Inventory/inventory.json";

interface Depreciation { firstYear?: number; annual?: number; floor?: number }
interface Category { id: string; name: string; depreciates?: boolean; depreciation?: Depreciation }
interface Place { id: string; name: string; parentId?: string }
export interface InventoryFile { items?: any[]; categories?: Category[]; places?: Place[] }

/** The app's shipped categories (used when the file has none yet). */
const DEFAULT_CATEGORIES: Category[] = [
  ["tech", "Tech"], ["furniture", "Furniture"], ["instruments", "Instruments"], ["collectibles", "Collectibles"],
  ["tools", "Tools"], ["sports", "Sports"], ["appliances", "Appliances"], ["other", "Other"],
].map(([id, name]) => ({ id, name }));

export async function inventoryFile(ctx: ToolCtx): Promise<InventoryFile | null> {
  return readDoc<InventoryFile>(ctx, INVENTORY_FILE);
}

function categories(f: InventoryFile | null): Category[] {
  const list = (f?.categories ?? []).filter((c) => typeof c?.id === "string");
  return list.length ? list : DEFAULT_CATEGORIES;
}

function places(f: InventoryFile | null): Place[] {
  return (f?.places ?? []).filter((p) => typeof p?.id === "string" && typeof p.name === "string");
}

/** "Home › Bedroom › Wardrobe" (a loop or a missing parent stops the path). */
function placePath(all: Place[], id: unknown): string | undefined {
  if (typeof id !== "string") return undefined;
  const byId = new Map(all.map((p) => [p.id.toLowerCase(), p]));
  const out: string[] = [];
  const seen = new Set<string>();
  let p = byId.get(id.toLowerCase());
  while (p && !seen.has(p.id)) {
    seen.add(p.id);
    out.unshift(p.name);
    p = p.parentId ? byId.get(p.parentId.toLowerCase()) : undefined;
  }
  return out.length ? out.join(" › ") : undefined;
}

const pathParts = (s: string) => s.split(/[›>/]/).map((x) => x.trim()).filter(Boolean);

/** The place and every place inside it. */
function subtree(all: Place[], id: string): Set<string> {
  const out = new Set([id.toLowerCase()]);
  let grew = true;
  while (grew) {
    grew = false;
    for (const p of all) {
      if (p.parentId && out.has(p.parentId.toLowerCase()) && !out.has(p.id.toLowerCase())) {
        out.add(p.id.toLowerCase());
        grew = true;
      }
    }
  }
  return out;
}

function findPlace(all: Place[], ref: string): Place {
  const byId = all.find((p) => p.id.toLowerCase() === ref.toLowerCase());
  if (byId) return byId;
  const key = (s: string) => pathParts(s).map(norm).join("›");
  const wanted = key(ref);
  const byPath = all.filter((p) => key(placePath(all, p.id) ?? "") === wanted);
  if (byPath.length === 1) return byPath[0];
  const byNameHits = all.filter((p) => norm(p.name) === norm(ref));
  if (byNameHits.length === 1) return byNameHits[0];
  const list = all.map((p) => placePath(all, p.id)).filter(Boolean).join("; ") || "(none)";
  if (byNameHits.length > 1) throw new ToolError(`Several places are called "${ref}": ${byNameHits.map((p) => placePath(all, p.id)).join("; ")}. Give the path.`);
  throw new ToolError(`No place "${ref}". Places: ${list}`);
}

function findCategory(list: Category[], ref: string): Category | undefined {
  return list.find((c) => norm(c.id) === norm(ref) || norm(c.name) === norm(ref));
}

const categoriesHint = (list: Category[]) => `Categories: ${list.map((c) => c.name).join(", ")}`;

// MARK: Value (the app's PossessionValuation, per piece)

const round2 = (v: number) => Math.round(v * 100) / 100;

function dayNumber(d: string): number | undefined {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(d);
  return m ? Date.UTC(+m[1], +m[2] - 1, +m[3]) / 86_400_000 : undefined;
}

/** Whole years by anniversary plus the days since the last one / 365, as the app counts them. */
export function yearsBetween(start: string, end: string): number {
  const s = dayNumber(start), e = dayNumber(end);
  if (s === undefined || e === undefined || e <= s) return 0;
  const [sy, sm, sd] = start.slice(0, 10).split("-").map(Number);
  const [ey, em, ed] = end.slice(0, 10).split("-").map(Number);
  let whole = ey - sy;
  if (em < sm || (em === sm && ed < sd)) whole -= 1;
  const y = sy + whole;
  const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const day = sm === 2 && sd === 29 && !leap ? 28 : sd;
  const anniversary = Date.UTC(y, sm - 1, day) / 86_400_000;
  return whole + Math.max(0, e - anniversary) / 365;
}

const clamp01 = (v: unknown, d: number) => (typeof v === "number" && Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : d);

export function depreciated(price: number, rule: Depreciation, y: number): number {
  const annual = clamp01(rule.annual, 0);
  const first = clamp01(rule.firstYear, annual);
  const floor = clamp01(rule.floor, 0);
  if (price <= 0 || (first === 0 && annual === 0) || y <= 0) return price;
  let factor = Math.pow(1 - first, Math.min(y, 1));
  if (y > 1) factor *= Math.pow(1 - annual, y - 1);
  return round2(Math.max(price * factor, price * floor));
}

/** Files from before quantities are one piece each. */
export const quantityOf = (i: any) => (typeof i?.quantity === "number" && Number.isInteger(i.quantity) ? Math.min(99, Math.max(1, i.quantity)) : 1);

/** One piece's value and why: the manual or accepted eBay value, else the purchase price (depreciated when switched on). */
function unitValue(i: any, cat: Category | undefined, today: string): { amount: number; currency: string; basis: string } | undefined {
  const cv = i.currentValue;
  const amount = num(cv?.amount);
  if (cv && amount !== undefined) return { amount, currency: String(cv.currency ?? i.currency ?? "EUR"), basis: cv.source === "ebay" ? "ebay" : "manual" };
  const price = num(i.purchasePrice);
  if (price === undefined) return undefined;
  const currency = String(i.currency ?? "EUR");
  if (!cat?.depreciates) return { amount: price, currency, basis: "purchase" };
  const start = typeof i.purchaseDate === "string" ? i.purchaseDate : String(i.createdAt ?? today).slice(0, 10);
  const v = depreciated(price, cat.depreciation ?? { annual: 0.1, floor: 0.1 }, yearsBetween(start, today));
  return { amount: v, currency, basis: v === price ? "purchase" : "depreciated" };
}

// MARK: Items as the tools name them

interface IItem extends Named { raw: any }

/** The objects in the backup plus the ones Claude queued (not on the phone yet). */
async function items(ctx: ToolCtx, f?: InventoryFile | null): Promise<IItem[]> {
  const file = f === undefined ? await inventoryFile(ctx) : f;
  const out: IItem[] = (file?.items ?? []).filter((i) => typeof i?.id === "string").map((i) => ({ id: i.id, name: String(i.name ?? ""), raw: i }));
  for (const c of await pendingCommands(ctx, "inventory.item_create")) {
    out.push({ id: String(c.args.itemId), name: String(c.args.name ?? ""), pending: true, raw: { ...c.args, id: c.args.itemId } });
  }
  return out;
}

function itemLabel(i: IItem, all: Place[]): string {
  return [i.name, i.raw.brand, i.raw.model, placePath(all, i.raw.placeId)].filter((x) => typeof x === "string" && x).join(" · ");
}

/** By id, by the exact name when only one object has it, else by every word (name, brand, model, barcode). */
function resolveItem(list: IItem[], ref: string, all: Place[]): IItem {
  const byId = list.find((i) => i.id.toLowerCase() === ref.toLowerCase());
  if (byId) return byId;
  const exact = list.filter((i) => norm(i.name) === norm(ref));
  if (exact.length === 1) return exact[0];
  const hits = exact.length > 1 ? exact : list.filter((i) => matches(ref, i.name, i.raw.brand, i.raw.model, i.raw.barcode));
  if (hits.length === 0) throw new ToolError(`No object matching "${ref}". Use inventory_items.`);
  if (hits.length > 1) throw new ToolError(`Several objects match "${ref}": ${hits.slice(0, 8).map((i) => `${itemLabel(i, all)} (id ${i.id})`).join(", ")}. Pass the id.`);
  return hits[0];
}

// MARK: Read

const inventoryItems: Tool = {
  name: "inventory_items",
  title: "Inventory: objects",
  description:
    "Andrea's physical objects in Life › Inventory from the latest phone backup (only if he shared Inventory): name, brand, model, category, place (path), " +
    "quantity (identical pieces; total counts objects, pieces counts every piece), barcode, purchase date and photo count. With \"Allow Siri & Claude to read amounts\" also " +
    "the purchase price and current value of one piece and the object's value (one piece × quantity). Filter by text, place (its sub-places included) or category. " +
    "Physical books are in Books (books_list), clothes in Wardrobe.",
  input: schema({
    query: { type: "string", maxLength: 100, description: "Words to find in the name, brand, model, notes, serial number or barcode" },
    place: { type: "string", maxLength: 200, description: "A place's name, path (Home › Bedroom) or id" },
    category: { type: "string", maxLength: 60, description: "Category name or id" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "inventory");
    const file = await inventoryFile(ctx);
    const cats = categories(file);
    const all = places(file);
    const cat = a.category ? findCategory(cats, a.category) : undefined;
    if (a.category && !cat) throw new ToolError(`No category "${a.category}". ${categoriesHint(cats)}`);
    const within = a.place ? subtree(all, findPlace(all, a.place).id) : undefined;
    const catOf = (id: unknown) => cats.find((c) => c.id === id) ?? cats.find((c) => c.id === "other");
    const today = todayIn(await zoneOf(ctx), ctx.now);
    const amounts = ctx.settings.financeAmounts;
    const list = (await items(ctx, file)).filter(({ raw: i }) =>
      (!cat || (catOf(i.category)?.id ?? "other") === cat.id)
      && (!within || (typeof i.placeId === "string" && within.has(i.placeId.toLowerCase())))
      && matches(a.query, i.name, i.brand, i.model, i.notes, i.serial, i.barcode, i.store, catOf(i.category)?.name, placePath(all, i.placeId)))
      .sort((x, y) => x.name.localeCompare(y.name, "it", { sensitivity: "base" }));
    const byCategory: Record<string, number> = {};
    const value: Record<string, number> = {};
    for (const { raw: i } of list) {
      const name = catOf(i.category)?.name ?? "Other";
      byCategory[name] = (byCategory[name] ?? 0) + quantityOf(i);
      const u = unitValue(i, catOf(i.category), today);
      if (amounts && u && i.includeInNetWorth !== false) value[u.currency] = round2((value[u.currency] ?? 0) + u.amount * quantityOf(i));
    }
    return {
      amounts_shown: amounts,
      note: amounts ? undefined : "Prices are hidden: Andrea has not allowed Siri & Claude to read amounts.",
      total: list.length, pieces: list.reduce((n, i) => n + quantityOf(i.raw), 0), by_category: byCategory,
      value_by_currency: amounts ? value : undefined,
      items: list.slice(0, a.limit ?? 25).map(({ raw: i, pending }) => {
        const u = unitValue(i, catOf(i.category), today);
        const q = quantityOf(i);
        return {
          id: i.id, name: i.name, brand: i.brand, model: i.model, category: catOf(i.category)?.name,
          place: placePath(all, i.placeId), quantity: q, condition: i.condition, barcode: i.barcode, serial: i.serial,
          purchase_date: i.purchaseDate ?? i.purchaseDay, store: i.store, notes: typeof i.notes === "string" && i.notes ? i.notes.slice(0, 500) : undefined,
          photos: Array.isArray(i.photos) ? i.photos.length : undefined, in_net_worth: i.includeInNetWorth === false ? false : undefined,
          ebay_tracked: i.ebayTracking ? true : undefined, pending: pending || undefined,
          ...(amounts ? {
            currency: i.currency ?? "EUR", purchase_price: num(i.purchasePrice),
            current_value: num(i.currentValue?.amount) !== undefined ? { amount: num(i.currentValue.amount), currency: i.currentValue.currency, source: i.currentValue.source, at: i.currentValue.at } : undefined,
            value_each: u?.amount, value: u ? round2(u.amount * q) : undefined, value_basis: u?.basis,
          } : {}),
        };
      }),
    };
  },
};

// MARK: Write

const itemFields: Record<string, PropSchema> = {
  name: { type: "string", minLength: 1, maxLength: 100 },
  brand: { type: "string", maxLength: 60, description: "\"\" clears it" },
  model: { type: "string", maxLength: 80, description: "\"\" clears it" },
  category: { type: "string", maxLength: 60, description: "Category name or id (Tech, Furniture, Instruments, Collectibles, Tools, Sports, Appliances, Other, or one Andrea added). Default Other" },
  place: { type: "string", maxLength: 200, description: "Where it is: a place's name or path (Home › Bedroom › Wardrobe) or id; a place that doesn't exist yet is added. \"\" leaves it with no place" },
  purchase_price: { type: "number", minimum: 0, maximum: 100_000_000, description: "Price of ONE piece. Needs the amounts permission" },
  currency: { type: "string", maxLength: 3, pattern: "^[A-Z]{3}$", description: "Default EUR" },
  purchase_date: dateProp("Day it was bought"),
  quantity: { type: "integer", minimum: 1, maximum: 99, description: "How many identical pieces the object stands for (default 1); prices are per piece" },
  barcode: { type: "string", maxLength: 32, pattern: "^[0-9A-Za-z -]*$", description: "EAN/UPC (eBay searches start from it); \"\" clears it" },
  notes: { type: "string", maxLength: 2000 },
};

const photoFields = photoProps("A photo of the object, prepared on the phone as New Object does (background removed on the device for the grid; the photo as sent is kept too)");

function itemArgs(ctx: ToolCtx, a: Record<string, any>) {
  if (a.purchase_price !== undefined) requireAmounts(ctx, "Setting a price");
  return {
    name: a.name, brand: a.brand, model: a.model, category: a.category, place: a.place,
    purchasePrice: a.purchase_price !== undefined ? money(a.purchase_price) : undefined, currency: a.currency,
    purchaseDay: a.purchase_date, quantity: a.quantity, barcode: a.barcode, notes: a.notes,
  };
}

/** A category the backup does not have fails here with the list (the phone checks again). */
function checkCategory(file: InventoryFile | null, ref: unknown): string | undefined {
  if (typeof ref !== "string") return undefined;
  if (!file) return ref; // no backup yet: the phone decides
  const cats = categories(file);
  const c = findCategory(cats, ref);
  if (!c) throw new ToolError(`No category "${ref}". ${categoriesHint(cats)}`);
  return c.id;
}

const inventoryAdd: Tool = {
  name: "inventory_add_item",
  title: "Inventory: add an object",
  description:
    "Adds a physical object to Life › Inventory (only if Andrea shared Inventory): name, brand, model, category, place, purchase price of one piece and currency " +
    "(amounts permission), purchase date, quantity of identical pieces, barcode, notes. Optionally its photo (photo_base64 or photo_url: JPEG, PNG or HEIC, at most 10 MB): " +
    "its location data is removed, it waits privately for the phone, which prepares it as New Object does, and is deleted once applied.",
  input: schema({ ...itemFields, ...photoFields }, ["name"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    requireSection(ctx, "inventory");
    const file = await inventoryFile(ctx);
    const args = { ...itemArgs(ctx, a), category: checkCategory(file, a.category) };
    if (a.place === "") args.place = undefined;
    const id = newId();
    const photo = await stagePhoto(ctx, a, "inventory_add_item", { section: "inventory", ref: id });
    const q = a.quantity > 1 ? ` ×${a.quantity}` : "";
    return releaseStaged(ctx, photo, () => queue(ctx, "inventory.item_create", { itemId: id, ...args, photo },
      `Add “${a.name}”${q} to the Inventory${args.place ? ` in ${args.place}` : ""}${photo ? " with its photo" : ""}`, { item_id: id, photo: photo ? true : undefined }));
  },
};

/**
 * The photo `remove_photo` names, by its file in the backup (the phone removes exactly that one, never whichever
 * now sits at the same position). Only photos the phone already has can be removed.
 */
function photoToRemove(it: IItem, index: number | undefined): { name: string; index: number; count: number } {
  const photos: any[] = Array.isArray(it.raw.photos) ? it.raw.photos.filter((p: any) => typeof p?.original === "string") : [];
  if (it.pending || photos.length === 0) throw new ToolError(`“${it.name}” has no photo to remove${it.pending ? " yet (it is still waiting for the phone)" : ""}.`);
  if (index === undefined && photos.length > 1) throw new ToolError(`“${it.name}” has ${photos.length} photos: give photo_index (1 = the cover).`);
  const i = index ?? 1;
  if (i > photos.length) throw new ToolError(`“${it.name}” has ${photos.length === 1 ? "1 photo" : `${photos.length} photos`}; photo_index ${i} is not one of them.`);
  return { name: photos[i - 1].original, index: i, count: photos.length };
}

const inventoryUpdate: Tool = {
  name: "inventory_update_item",
  title: "Inventory: edit an object",
  description:
    "Edits an object of the Inventory by its id (from inventory_items) or its name: any of the fields of inventory_add_item. A photo (photo_base64 or photo_url: JPEG, PNG or HEIC, " +
    "at most 10 MB) is added after the object's photos (the first stays the cover), prepared on the phone as New Object does. remove_photo: true deletes one of its photos " +
    "(photo_index, 1 = the cover, as counted in inventory_items; not needed when it has only one) with its files on the phone; with a new photo too, the removal goes first. " +
    "Its current value (manual or from eBay) is kept.",
  input: schema({
    id: { type: "string", maxLength: 100, description: "Object id, or its name when only one object has it" }, ...itemFields, ...photoFields,
    remove_photo: { type: "boolean", description: "true: delete one of the object's photos (see photo_index)" },
    photo_index: { type: "integer", minimum: 1, maximum: 100, description: "With remove_photo: which photo, 1 = the cover (the first). Required when the object has several" },
  }, ["id"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    requireSection(ctx, "inventory");
    if (a.photo_index !== undefined && a.remove_photo !== true) throw new ToolError("photo_index goes with remove_photo: true.");
    if (a.remove_photo === false) delete a.remove_photo;
    changed(a, Object.keys(itemFields).concat(["photo_base64", "photo_url", "remove_photo"]));
    const file = await inventoryFile(ctx);
    const it = resolveItem(await items(ctx, file), a.id, places(file));
    const args = { ...itemArgs(ctx, a), category: checkCategory(file, a.category) };
    const removal = a.remove_photo ? photoToRemove(it, a.photo_index) : undefined;
    const photo = await stagePhoto(ctx, a, "inventory_update_item", { section: "inventory", ref: it.id });
    return releaseStaged(ctx, photo, async () => {
      const out: unknown[] = [];
      if (Object.values(args).some((v) => v !== undefined)) out.push(await queue(ctx, "inventory.item_update", { itemId: it.id, ...args }, `Edit object “${it.name}”`));
      if (removal) {
        out.push(await queue(ctx, "inventory.item_photo_remove", { itemId: it.id, photoName: removal.name },
          `Remove photo ${removal.index} of ${removal.count} from object “${it.name}”`));
      }
      if (photo) out.push(await queue(ctx, "inventory.item_photo", { itemId: it.id, photo }, `Add a photo to object “${it.name}”`));
      return out.length === 1 ? out[0] : { queued: out };
    });
  },
};

const inventoryDelete: Tool = {
  name: "inventory_delete_item",
  title: "Inventory: delete an object",
  description: "Prepares deleting an object of the Inventory (with its photos and its weekly eBay check). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ id: { type: "string", maxLength: 100, description: "Object id, or its name when only one object has it" } }, ["id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireSection(ctx, "inventory");
    const file = await inventoryFile(ctx);
    const it = resolveItem(await items(ctx, file), a.id, places(file));
    const n = Array.isArray(it.raw.photos) ? it.raw.photos.length : 0;
    const q = quantityOf(it.raw) > 1 ? ` (×${quantityOf(it.raw)})` : "";
    return pinned(`Delete “${it.name}”${q} from the Inventory${n ? ` with its ${n === 1 ? "photo" : `${n} photos`}` : ""}`, { id: it.id, fp: byName(it) });
  },
  async run(ctx, a) {
    requireSection(ctx, "inventory");
    const it = stillThere(await items(ctx), a.target, byName, "object");
    return queue(ctx, "inventory.item_delete", { itemId: it.id }, `Delete object “${it.name}”`);
  },
};

export const inventoryTools: Tool[] = [inventoryItems, inventoryAdd, inventoryUpdate, inventoryDelete];
