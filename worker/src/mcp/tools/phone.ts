import { ToolError, type Tool, type ToolCtx } from "../server";
import type { PhoneSection } from "../store";
import { listKeys } from "../util";
import { schema } from "../validate";
import { limitProp, matches, num } from "./backend";

/**
 * Phone-only sections, read from the latest backup the app uploads (R2 `documents/<Documents path>`).
 * Each section is off until Andrea switches it on in Settings → Claude. The Journal is never read: every key goes
 * through `docKey`, which refuses the Journal folder, and no tool lists the backup root.
 */

const DOCS = "documents/";
export const MAX_FILE = 4_000_000;
export const MAX_FILES = 300;

export class BlockedPath extends Error {}

/** The R2 key of a Documents path; refuses the Journal (any case, any Unicode form) and anything odd. */
export function docKey(path: string): string {
  const p = path.normalize("NFC");
  const parts = p.split("/");
  if (!p || parts.some((s) => s === "" || s === "." || s === "..") || p.includes("\\") || p.includes("\0")) throw new BlockedPath("Bad path");
  if (parts[0].trim().toLowerCase() === "journal") throw new BlockedPath("The Journal is private");
  return DOCS + p;
}

export async function readDoc<T>(ctx: ToolCtx, path: string): Promise<T | null> {
  const o = await ctx.env.BACKUP.get(docKey(path));
  if (!o) return null;
  if (o.size > MAX_FILE) {
    await o.body.cancel();
    return null;
  }
  try {
    return JSON.parse(await o.text()) as T;
  } catch {
    return null;
  }
}

export async function readText(ctx: ToolCtx, path: string, max: number): Promise<string | null> {
  const o = await ctx.env.BACKUP.get(docKey(path), { range: { offset: 0, length: max } });
  return o ? o.text() : null;
}

/** Keys under a Documents folder (never the root, never the Journal), skipping hidden files like `.deleted/`. */
export async function listDocs(ctx: ToolCtx, folder: string, max = 5000): Promise<string[]> {
  const prefix = docKey(folder.replace(/\/+$/, "")) + "/";
  return (await listKeys(ctx.env.BACKUP, prefix, max)).map((k) => k.slice(DOCS.length)).filter((p) => !p.split("/").some((s) => s.startsWith(".")));
}

const LABEL: Record<PhoneSection, string> = { voiceMemos: "Voice Memos", wardrobe: "Wardrobe", finance: "Finance", notes: "Notes", photos: "Photos", music: "Music" };

export function requireSection(ctx: ToolCtx, s: PhoneSection): void {
  if (!ctx.settings.sections[s]) {
    throw new ToolError(`${LABEL[s]} is not shared with Claude. Andrea can switch it on in nowfrog → Settings → Claude.`);
  }
}

// MARK: Voice Memos

interface MemoSidecar { id?: string; title?: string; recordedAt?: string; duration?: number; favorite?: boolean; deletedAt?: string }

export async function memos(ctx: ToolCtx) {
  const keys = await listDocs(ctx, "Voice Memos");
  const sidecars = keys.filter((k) => k.endsWith(".json") && !/(^|\/)settings\.json$/.test(k));
  const txt = new Set(keys.filter((k) => k.endsWith(".txt")));
  const out: { id: string; title: string; folder?: string; recorded_at?: string; minutes?: number; favorite?: boolean; has_transcript: boolean; path: string }[] = [];
  for (const k of sidecars.slice(0, MAX_FILES)) {
    const s = await readDoc<MemoSidecar>(ctx, k);
    if (!s || s.deletedAt) continue;
    const base = k.slice(0, -5);
    const rel = base.slice("Voice Memos/".length).split("/");
    out.push({
      id: s.id ?? base, title: s.title || rel[rel.length - 1], folder: rel.length > 1 ? rel.slice(0, -1).join("/") : undefined,
      recorded_at: s.recordedAt, minutes: typeof s.duration === "number" ? Math.round(s.duration / 6) / 10 : undefined,
      favorite: s.favorite || undefined, has_transcript: txt.has(base + ".txt"), path: base,
    });
  }
  return { list: out.sort((a, b) => String(b.recorded_at ?? "").localeCompare(String(a.recorded_at ?? ""))), truncated: sidecars.length > MAX_FILES };
}

const voiceList: Tool = {
  name: "voice_memos_list",
  title: "Voice Memos: list and search",
  description: "Andrea's voice memos from the latest phone backup (only if he shared Voice Memos): title, folder, date, length, newest first. With `query`, also searches the transcripts.",
  input: schema({ query: { type: "string", maxLength: 100 }, days: { type: "integer", minimum: 1, maximum: 3650 }, favorites: { type: "boolean" }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "voiceMemos");
    const { list, truncated } = await memos(ctx);
    const since = a.days ? ctx.now.getTime() - a.days * 86_400_000 : 0;
    let hits = list.filter((m) => (!a.favorites || m.favorite) && (!since || Date.parse(m.recorded_at ?? "") >= since));
    if (a.query) {
      const out: typeof hits = [];
      let reads = 0;
      for (const m of hits) {
        if (matches(a.query, m.title, m.folder)) out.push(m);
        else if (m.has_transcript && reads < 100) {
          reads++;
          const t = await readText(ctx, m.path + ".txt", 200_000);
          if (t && matches(a.query, t)) out.push(m);
        }
      }
      hits = out;
    }
    return { total: hits.length, truncated: truncated || undefined, memos: hits.slice(0, a.limit ?? 25).map(({ path: _p, ...m }) => m) };
  },
};

const voiceTranscript: Tool = {
  name: "voice_memo_transcript",
  title: "Voice Memos: transcript",
  description: "The transcript of one voice memo (by id or title), if it was transcribed on the phone.",
  input: schema({ memo: { type: "string", maxLength: 200 } }, ["memo"]),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "voiceMemos");
    const { list } = await memos(ctx);
    const m = list.find((x) => x.id === a.memo) ?? list.find((x) => x.title.toLowerCase() === a.memo.toLowerCase()) ?? list.find((x) => matches(a.memo, x.title));
    if (!m) throw new ToolError(`No voice memo matching "${a.memo}"`);
    if (!m.has_transcript) return { memo: m.title, transcript: null, note: "Not transcribed yet" };
    const text = (await readText(ctx, m.path + ".txt", 40_000)) ?? "";
    return { memo: m.title, recorded_at: m.recorded_at, transcript: text, truncated: text.length >= 40_000 || undefined };
  },
};

// MARK: Wardrobe

export async function wardrobeItems(ctx: ToolCtx): Promise<any[]> {
  const keys = (await listDocs(ctx, "Wardrobe/Items")).filter((k) => k.endsWith(".json"));
  const out: any[] = [];
  for (const k of keys.slice(0, MAX_FILES)) {
    const i = await readDoc<any>(ctx, k);
    if (i?.id) out.push(i);
  }
  return out;
}

const wardrobeItemsTool: Tool = {
  name: "wardrobe_items",
  title: "Wardrobe: items",
  description: "Clothes in Andrea's wardrobe from the latest phone backup (only if he shared Wardrobe): name, category, colours, seasons, brand, laundry state, wears. Filter by category, text, season or laundry.",
  input: schema({
    category: { type: "string", maxLength: 40 },
    query: { type: "string", maxLength: 100 },
    season: { type: "string", enum: ["spring", "summer", "autumn", "winter"] },
    laundry: { type: "string", enum: ["clean", "dirty", "washing"] },
    include_archived: { type: "boolean" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "wardrobe");
    const items = (await wardrobeItems(ctx)).filter((i) =>
      (a.include_archived || !i.archived) && (!a.category || String(i.category).toLowerCase() === a.category.toLowerCase())
      && (!a.season || (i.seasons ?? []).includes(a.season)) && (!a.laundry || i.laundry === a.laundry)
      && matches(a.query, i.name, i.brand, i.colors, i.tags, i.subcategory, i.notes));
    const byCategory: Record<string, number> = {};
    for (const i of items) byCategory[i.category ?? "other"] = (byCategory[i.category ?? "other"] ?? 0) + 1;
    return {
      total: items.length, by_category: byCategory,
      items: items.slice(0, a.limit ?? 25).map((i) => ({
        id: i.id, name: i.name, category: i.category, subcategory: i.subcategory, colors: i.colors, seasons: i.seasons, brand: i.brand,
        size: i.size, laundry: i.laundry, favorite: i.favorite || undefined, wears_since_wash: i.wearsSinceWash,
        price: ctx.settings.financeAmounts ? num(i.price) : undefined,
      })),
    };
  },
};

const wardrobeWorn: Tool = {
  name: "wardrobe_worn",
  title: "Wardrobe: what was worn",
  description: "What Andrea wore day by day (looks and items) in the last N days, from the latest phone backup (only if he shared Wardrobe). Each day has the id wardrobe_remove_worn takes.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 366 } }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "wardrobe");
    const worn = (await readDoc<any[]>(ctx, "Wardrobe/worn.json")) ?? [];
    const since = new Date(ctx.now.getTime() - (a.days ?? 14) * 86_400_000).toISOString().slice(0, 10);
    const recent = (Array.isArray(worn) ? worn : []).filter((w) => typeof w?.day === "string" && w.day >= since).sort((x, y) => y.day.localeCompare(x.day));
    const names = new Map((await wardrobeItems(ctx)).map((i) => [i.id, i.name]));
    const looks = new Map<string, string>();
    for (const id of new Set(recent.map((w) => w.lookId).filter((x) => typeof x === "string" && /^[\w-]{1,80}$/.test(x)))) {
      const l = await readDoc<any>(ctx, `Wardrobe/Looks/${id}.json`);
      if (l?.name) looks.set(id, l.name);
    }
    return {
      days: recent.map((w) => ({ id: typeof w.id === "string" ? w.id : undefined, day: w.day, look: w.lookId ? looks.get(w.lookId) ?? "(look)" : undefined, items: (w.itemIds ?? []).map((i: string) => names.get(i) ?? "(item)"), note: w.note || undefined })),
    };
  },
};

// MARK: Finance

export interface FinanceFile {
  accounts?: { id: string; name: string; kind: string; currency: string; openingBalance?: number; archived?: boolean }[];
  categories?: { name: string; income?: boolean }[];
  budgets?: { category: string; monthly: number }[];
}

export interface Tx { id: string; accountId: string; date: string; amount: number; payee?: string; category?: string; source?: string; notes?: string }

export async function transactions(ctx: ToolCtx, fromYear: number): Promise<Tx[]> {
  const out: Tx[] = [];
  const thisYear = ctx.now.getUTCFullYear();
  for (let y = Math.max(fromYear, thisYear - 15); y <= thisYear + 1; y++) {
    const f = await readDoc<{ transactions?: Tx[] }>(ctx, `Finance/Transactions/${y}.json`);
    if (Array.isArray(f?.transactions)) out.push(...f!.transactions!);
  }
  return out;
}

const MOVEMENT = new Set(["transfer", "adjustment"]);

const financeOverview: Tool = {
  name: "finance_overview",
  title: "Finance: overview",
  description: "Andrea's finances from the latest phone backup (only if he shared Finance): accounts, and transactions by category for the last N days. Amounts and balances appear only if he allowed \"Siri & Claude to read amounts\"; otherwise counts and categories only.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 366, description: "Window for the category totals (default 30)" } }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "finance");
    const amounts = ctx.settings.financeAmounts;
    const fin = (await readDoc<FinanceFile>(ctx, "Finance/finance.json")) ?? {};
    const since = new Date(ctx.now.getTime() - (a.days ?? 30) * 86_400_000).toISOString();
    const txs = await transactions(ctx, amounts ? 0 : Number(since.slice(0, 4)));
    const recent = txs.filter((t) => t.date >= since && !MOVEMENT.has(t.source ?? ""));
    const cats = new Map<string, { count: number; total: number }>();
    for (const t of recent) {
      const c = cats.get(t.category || "Uncategorised") ?? { count: 0, total: 0 };
      c.count++;
      c.total += num(t.amount) ?? 0;
      cats.set(t.category || "Uncategorised", c);
    }
    const accounts = (fin.accounts ?? []).filter((x) => !x.archived).map((x) => {
      const base = { name: x.name, kind: x.kind, currency: x.currency };
      if (!amounts) return base;
      const bal = (num(x.openingBalance) ?? 0) + txs.filter((t) => t.accountId === x.id).reduce((s, t) => s + (num(t.amount) ?? 0), 0);
      return { ...base, balance: Math.round(bal * 100) / 100 };
    });
    return {
      amounts_shown: amounts,
      note: amounts ? undefined : "Amounts are hidden: Andrea has not allowed Siri & Claude to read amounts.",
      accounts,
      window_days: a.days ?? 30,
      transactions_in_window: recent.length,
      by_category: [...cats.entries()].sort((x, y) => y[1].count - x[1].count).map(([name, c]) => (amounts
        ? { category: name, count: c.count, total: Math.round(c.total * 100) / 100 } : { category: name, count: c.count })),
      budgets: amounts ? fin.budgets : undefined,
    };
  },
};

const financeTransactions: Tool = {
  name: "finance_transactions",
  title: "Finance: transactions",
  description: "Transactions from the latest phone backup (only if Andrea shared Finance AND allowed amounts): date, amount, payee, category, account; filter by text, category or account. Without the amounts permission it returns only counts per category and day.",
  input: schema({
    days: { type: "integer", minimum: 1, maximum: 3650 },
    category: { type: "string", maxLength: 60 },
    account: { type: "string", maxLength: 60 },
    query: { type: "string", maxLength: 100 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "finance");
    const fin = (await readDoc<FinanceFile>(ctx, "Finance/finance.json")) ?? {};
    const since = new Date(ctx.now.getTime() - (a.days ?? 30) * 86_400_000).toISOString();
    const names = new Map((fin.accounts ?? []).map((x) => [x.id, x.name]));
    const txs = (await transactions(ctx, Number(since.slice(0, 4)))).filter((t) => t.date >= since
      && (!a.category || (t.category ?? "").toLowerCase() === a.category.toLowerCase())
      && (!a.account || (names.get(t.accountId) ?? "").toLowerCase() === a.account.toLowerCase()))
      .sort((x, y) => y.date.localeCompare(x.date));
    if (!ctx.settings.financeAmounts) {
      const byDay: Record<string, number> = {};
      const byCat: Record<string, number> = {};
      for (const t of txs) {
        byDay[t.date.slice(0, 10)] = (byDay[t.date.slice(0, 10)] ?? 0) + 1;
        byCat[t.category || "Uncategorised"] = (byCat[t.category || "Uncategorised"] ?? 0) + 1;
      }
      return { amounts_shown: false, note: "Amounts and payees are hidden: Andrea has not allowed Siri & Claude to read amounts.", count: txs.length, by_category: byCat, by_day: byDay };
    }
    const hits = txs.filter((t) => matches(a.query, t.payee, t.category, t.notes));
    return {
      amounts_shown: true, count: hits.length,
      transactions: hits.slice(0, a.limit ?? 25).map((t) => ({ id: t.id, date: t.date.slice(0, 10), amount: num(t.amount), payee: t.payee, category: t.category, account: names.get(t.accountId), source: t.source })),
    };
  },
};

// MARK: Activity

/** Section folders whose activity logs may be summarised. The Journal is not among them, on purpose. */
const ACTIVITY_FOLDERS: { folder: string; gate?: PhoneSection; money?: boolean }[] = [
  { folder: "TV Shows" }, { folder: "Movies" }, { folder: "Books" }, { folder: "Games" }, { folder: "Music", gate: "music" }, { folder: "Shop" },
  { folder: "Social" }, { folder: "Presence" }, { folder: "RSS" }, { folder: "ExploreIT" }, { folder: "SmileAI" },
  { folder: "Reminders" }, { folder: "Calendar" }, { folder: "Counters" }, { folder: "Subscriptions", money: true },
  { folder: "Voice Memos", gate: "voiceMemos" }, { folder: "Wardrobe", gate: "wardrobe" }, { folder: "Finance", gate: "finance", money: true },
  { folder: "Notes", gate: "notes" },
];

export interface ActivityEvent { id?: string; at: string; kind: string; section: string; itemId?: string; title?: string; value?: number; removes?: string }

export interface ActivityFile {
  /** In the order they were logged, without the ones removed since (NowfrogCore's `ActivityLog.read`). */
  events: ActivityEvent[];
  /** When the phone last uploaded this file. */
  savedAt: Date;
  /** Only the last `max` bytes were read. */
  truncated: boolean;
}

/** A section's activity log from the backup, or null when there is none. */
export async function activityFile(ctx: ToolCtx, folder: string, max = 1_000_000): Promise<ActivityFile | null> {
  const key = docKey(`${folder}/activity.jsonl`);
  const head = await ctx.env.BACKUP.head(key);
  if (!head || head.size === 0) return null;
  const len = Math.min(head.size, max);
  const o = await ctx.env.BACKUP.get(key, { range: { offset: head.size - len, length: len } });
  if (!o) return null;
  const lines = (await o.text()).split("\n");
  if (len < head.size) lines.shift(); // partial first line
  const out: ActivityEvent[] = [];
  const removed = new Set<string>();
  for (const l of lines) {
    try {
      const e = JSON.parse(l) as ActivityEvent;
      if (e?.kind === "removed") {
        // Always written after the event it takes back, so the tail of a long log that holds the event holds this too.
        if (typeof e.removes === "string") removed.add(e.removes.toLowerCase());
      } else if (e && typeof e.at === "string" && typeof e.kind === "string" && typeof e.section === "string" && e.section !== "journal") out.push(e);
    } catch {
      // skip
    }
  }
  return { events: out.filter((e) => !e.id || !removed.has(String(e.id).toLowerCase())), savedAt: o.uploaded, truncated: len < head.size };
}

const activitySummary: Tool = {
  name: "activity_summary",
  title: "Activity summary",
  description: "What Andrea did in nowfrog over the last N days (default 7), by section: episodes watched, pages read, games played, counters, items sold… with the most recent events. Phone-only sections appear only if shared; money values only if amounts are allowed.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 366 }, recent: { type: "integer", minimum: 0, maximum: 50 } }),
  kind: "read",
  async run(ctx, a) {
    const since = new Date(ctx.now.getTime() - (a.days ?? 7) * 86_400_000).toISOString();
    const sections: Record<string, Record<string, { count: number; value?: number }>> = {};
    const recent: { at: string; section: string; kind: string; title?: string; value?: number }[] = [];
    for (const f of ACTIVITY_FOLDERS) {
      if (f.gate && !ctx.settings.sections[f.gate]) continue;
      const hideValue = f.money && !ctx.settings.financeAmounts;
      // Notes events carry note titles, which could belong to a locked note: counts only.
      const hideTitle = (f.gate === "finance" && !ctx.settings.financeAmounts) || f.gate === "notes";
      for (const e of (await activityFile(ctx, f.folder))?.events ?? []) {
        if (e.at < since) continue;
        const s = (sections[e.section] ??= {});
        const k = (s[e.kind] ??= { count: 0 });
        k.count++;
        const v = num(e.value);
        if (v !== undefined && !hideValue) k.value = Math.round(((k.value ?? 0) + v) * 100) / 100;
        recent.push({ at: e.at, section: e.section, kind: e.kind, title: hideTitle ? undefined : e.title, value: hideValue ? undefined : v });
      }
    }
    recent.sort((x, y) => y.at.localeCompare(x.at));
    return { days: a.days ?? 7, sections, recent: recent.slice(0, a.recent ?? 15) };
  },
};

export const phoneTools: Tool[] = [voiceList, voiceTranscript, wardrobeItemsTool, wardrobeWorn, financeOverview, financeTransactions, activitySummary];
