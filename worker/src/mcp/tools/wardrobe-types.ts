/**
 * The Wardrobe's types per category, as the app's `WardrobeTypes` (NowfrogCore/Wardrobe/WardrobeTypes.swift):
 * keep the two lists the same. An item is shown by its type ("T-shirt"), its old free-text name only when it
 * has none; any other type is accepted as a custom one.
 */
export const WARDROBE_TYPES: Record<string, string[]> = {
  tops: ["T-shirt", "Long-sleeve", "Shirt", "Polo", "Tank top", "Sweater", "Cardigan", "Hoodie", "Sweatshirt", "Turtleneck", "Blouse"],
  bottoms: ["Jeans", "Trousers", "Chinos", "Shorts", "Joggers", "Skirt", "Leggings"],
  dresses: ["Dress", "Mini dress", "Midi dress", "Maxi dress", "Shirt dress", "Jumpsuit", "Playsuit"],
  outerwear: ["Jacket", "Coat", "Blazer", "Puffer", "Raincoat", "Gilet", "Denim jacket", "Leather jacket", "Trench coat", "Parka"],
  shoes: ["Sneakers", "Boots", "Loafers", "Dress shoes", "Sandals", "Slides", "Espadrilles", "Slippers"],
  bags: ["Backpack", "Tote", "Shoulder bag", "Crossbody bag", "Belt bag", "Clutch", "Duffel bag"],
  accessories: ["Belt", "Hat", "Cap", "Beanie", "Scarf", "Gloves", "Watch", "Sunglasses", "Tie", "Wallet", "Jewellery"],
  activewear: ["Training top", "Running shorts", "Leggings", "Track pants", "Track jacket", "Tracksuit", "Sports bra", "Jersey"],
  sleepwear: ["Pyjamas", "Pyjama top", "Pyjama bottoms", "Nightshirt", "Nightdress", "Robe", "Lounge pants"],
  swimwear: ["Swim shorts", "Swim trunks", "Swimsuit", "Bikini", "Rash guard", "Cover-up"],
  underwear: ["Boxers", "Briefs", "Trunks", "Undershirt", "Socks", "Bra", "Thermals"],
  other: ["Suit", "Uniform", "Costume", "Umbrella"],
};

const CATEGORY_TITLES: Record<string, string> = {
  tops: "Tops", bottoms: "Bottoms", dresses: "Dresses", outerwear: "Outerwear", shoes: "Shoes", bags: "Bags",
  accessories: "Accessories", activewear: "Activewear", sleepwear: "Sleepwear", swimwear: "Swimwear", underwear: "Underwear", other: "Other",
};

/** As the app stores it: trimmed, lowercased, empty → "other". */
export function categoryKey(c: unknown): string {
  const t = typeof c === "string" ? c.trim().toLowerCase() : "";
  return t || "other";
}

export function categoryTitle(c: unknown): string {
  const k = categoryKey(c);
  return CATEGORY_TITLES[k] ?? k.charAt(0).toUpperCase() + k.slice(1);
}

function text(v: unknown): string | undefined {
  return typeof v === "string" && v.trim() ? v.trim() : undefined;
}

const same = (a: string, b: string) => a.trim().toLowerCase() === b.trim().toLowerCase();

/** The type items of the category use, most used first (ties: the catalogue's order, then alphabetical). */
function usage(category: string, items: any[]): string[] {
  const builtIn = WARDROBE_TYPES[category] ?? [];
  const counts = new Map<string, { type: string; n: number }>();
  for (const i of items) {
    const t = text(i?.subcategory);
    if (!t || categoryKey(i.category) !== category) continue;
    const spelled = builtIn.find((b) => same(b, t)) ?? t;
    const key = spelled.toLowerCase();
    counts.set(key, { type: counts.get(key)?.type ?? spelled, n: (counts.get(key)?.n ?? 0) + 1 });
  }
  const order = (t: string) => { const i = builtIn.findIndex((b) => same(b, t)); return i < 0 ? builtIn.length : i; };
  return [...counts.values()].sort((a, b) => b.n - a.n || order(a.type) - order(b.type) || a.type.localeCompare(b.type)).map((x) => x.type);
}

/** The spelling kept: the catalogue's, else the one the category already uses, else the text (a custom type). */
export function canonicalType(raw: unknown, category: unknown, items: any[] = []): string | undefined {
  const t = text(raw);
  if (!t) return undefined;
  const c = categoryKey(category);
  return (WARDROBE_TYPES[c] ?? []).find((b) => same(b, t))
    ?? items.map((i) => text(i?.subcategory)).find((s, k) => s !== undefined && categoryKey(items[k].category) === c && same(s, t))
    ?? t;
}

/** The type a new item starts with: the most used in the category, else the catalogue's first. */
export function defaultType(category: unknown, items: any[]): string | undefined {
  const c = categoryKey(category);
  return usage(c, items)[0] ?? WARDROBE_TYPES[c]?.[0];
}

const fold = (s: string) => s.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();

/** The catalogue type a free-text name mentions ("Grey hoodie" → "Hoodie"), the longest when several do. */
export function inferType(name: unknown, category: unknown): string | undefined {
  const n = text(name);
  if (!n) return undefined;
  const words = ` ${fold(n)} `;
  return (WARDROBE_TYPES[categoryKey(category)] ?? [])
    .filter((t) => words.includes(` ${fold(t)} `))
    .sort((a, b) => fold(b).length - fold(a).length)[0];
}

/** What the app shows as the item's title: its type, else its old name, else its category. */
export function displayName(item: any): string {
  return text(item?.subcategory) ?? text(item?.name) ?? categoryTitle(item?.category);
}

/** "tops: T-shirt, Long-sleeve, …; bottoms: …", for the tools' descriptions. */
export function typesHelp(): string {
  return Object.entries(WARDROBE_TYPES).map(([c, ts]) => `${c}: ${ts.join(", ")}`).join("; ");
}
