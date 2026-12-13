import type { Command } from "../../commands";
import { ToolContent, ToolError, type Tool, type ToolCtx } from "../server";
import { schema, type PropSchema } from "../validate";
import { matches, norm } from "./backend";
import { changed } from "./life";
import { dateProp, pendingCommands, pinned, queue, resolve, stillThere, type Named } from "./life-common";
import { readDoc, requireSection } from "./phone";
import {
  albumNamesByPhoto, effectiveCluster, entryLabel, newestFirst, normalize, personName, photoLabels, searchPhotos,
  termTable, variants, type PhotoAlbum, type PhotoLibrary, type PhotoRec, type Rows, type VocabEntry,
} from "./photos-search";

/**
 * Library › Photos (only when Andrea switched Photos on in Settings › Claude). Reads come from what the PC pipeline
 * published to R2 `photos/v1/` (manifest, embeddings, vocabulary, thumbnail packs) and from the app's own
 * `Documents/Photos/library.json` in the backup, with the `photos.*` commands still waiting in the inbox applied on top
 * (an album Claude just created can be found and filled at once). Changes are queued for the phone like the other
 * phone-only sections. Photos are referenced by manifest id. photos_delete (confirmed) asks the phone to move originals to
 * the Google Drive trash; photos deleted in the app (library.json `deleted`, or a queued photos.delete) are hidden at once.
 * Edits (date, location, rotation; revert) are non-destructive recipes the phone keeps in `Documents/Photos/edits/<id>.json`;
 * photos_get shows them, with the still-queued edit commands on top.
 */

const PREFIX = "photos/v1/";
const LIBRARY = "Photos/library.json";
const PACK_NAME = /^p\d{4}\.bin$/;
const MAX_THUMB = 2_000_000;
const DEFAULT_DIM = 512;

// MARK: R2 data, cached per isolate by ETag

interface ManifestPhoto extends PhotoRec {
  path?: string;
  w?: number;
  h?: number;
  pack?: string | null;
  off?: number;
  len?: number;
  gps?: number[];
  faces?: { c: number; b?: number[] }[];
  /** Camera device "<Make> <Model>" and lens, when the file says (PC export). */
  cam?: string;
  lens?: string;
}

interface Category {
  t: string;
  n: number;
  cover?: string | null;
  group?: string;
}

interface Manifest {
  version?: number;
  generated?: string;
  photos: ManifestPhoto[];
  clusters?: { c: number; n?: number; cover?: string | null }[];
  /** Tags, colours and flags carried by at least 2 photos, most photos first (PC export). */
  categories?: Category[];
}

interface LoadedManifest {
  m: Manifest;
  /** lower-cased id → photo */
  byId: Map<string, ManifestPhoto>;
}

interface Vocab {
  entries: VocabEntry[];
  dim: number;
}

const memo = new Map<string, { etag: string; value: unknown }>();

/** An R2 object parsed once per version: `head` first, the body only when the ETag changed. */
async function cached<T>(ctx: ToolCtx, name: string, parse: (o: R2ObjectBody) => Promise<T | null>): Promise<T | null> {
  const key = PREFIX + name;
  const head = await ctx.env.BACKUP.head(key);
  if (!head) {
    memo.delete(key);
    return null;
  }
  const hit = memo.get(key);
  if (hit && hit.etag === head.httpEtag) return hit.value as T;
  const o = await ctx.env.BACKUP.get(key);
  if (!o) return null;
  let v: T | null;
  try {
    v = await parse(o);
  } catch {
    v = null;
  }
  if (v !== null) memo.set(key, { etag: o.httpEtag, value: v });
  return v;
}

async function f16Rows(o: R2ObjectBody): Promise<Uint16Array> {
  const buf = await o.arrayBuffer();
  return new Uint16Array(buf, 0, Math.floor(buf.byteLength / 2));
}

const loadManifest = (ctx: ToolCtx) => cached<LoadedManifest>(ctx, "manifest.json", async (o) => {
  const m = (await o.json()) as Manifest;
  if (!m || !Array.isArray(m.photos)) return null;
  m.photos = m.photos.filter((p) => p && typeof p.id === "string");
  return { m, byId: new Map(m.photos.map((p) => [p.id.toLowerCase(), p])) };
});

const loadEmbeddings = (ctx: ToolCtx) => cached<Uint16Array>(ctx, "embeddings.f16", f16Rows);
const loadVocabVectors = (ctx: ToolCtx) => cached<Uint16Array>(ctx, "vocab.f16", f16Rows);
const loadVocab = (ctx: ToolCtx) => cached<Vocab>(ctx, "vocab.json", async (o) => {
  const v = (await o.json()) as { dim?: number; entries?: VocabEntry[] };
  if (!v || !Array.isArray(v.entries)) return null;
  return { entries: v.entries, dim: typeof v.dim === "number" && v.dim > 0 ? v.dim : DEFAULT_DIM };
});

// MARK: library + queued commands

function cleanLibrary(raw: any): PhotoLibrary {
  const r = raw && typeof raw === "object" ? raw : {};
  const strings = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === "string") : []);
  const meta: Record<string, { title?: string; caption?: string }> = {};
  for (const [id, m] of Object.entries(r.meta && typeof r.meta === "object" ? r.meta : {})) {
    const x = m as { title?: unknown; caption?: unknown };
    const e: { title?: string; caption?: string } = {};
    if (typeof x?.title === "string" && x.title) e.title = x.title;
    if (typeof x?.caption === "string" && x.caption) e.caption = x.caption;
    if (e.title || e.caption) meta[id] = e;
  }
  const albums: PhotoAlbum[] = (Array.isArray(r.albums) ? r.albums : [])
    .filter((a: any) => a && typeof a.id === "string" && typeof a.name === "string")
    .map((a: any) => ({
      id: a.id, name: a.name, photos: strings(a.photos),
      cover: typeof a.cover === "string" ? a.cover : undefined, createdAt: typeof a.createdAt === "string" ? a.createdAt : undefined,
    }));
  const people: Record<string, string> = {};
  for (const [c, n] of Object.entries(r.people && typeof r.people === "object" ? r.people : {})) if (typeof n === "string" && n) people[c] = n;
  const merges: Record<string, number> = {};
  for (const [c, t] of Object.entries(r.merges && typeof r.merges === "object" ? r.merges : {})) if (typeof t === "number") merges[c] = t;
  return { version: 1, favorites: [...new Set(strings(r.favorites))], meta, albums, people, merges, deleted: [...new Set(strings(r.deleted))] };
}

/** Applies the waiting `photos.*` commands, oldest first, the way the phone will. Returns the ids of queued albums. */
function applyQueued(lib: PhotoLibrary, cmds: Command[]): Set<string> {
  const created = new Set<string>();
  const fav = new Set(lib.favorites);
  const album = (id: unknown) => lib.albums!.find((a) => a.id === id);
  const ids = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === "string") : []);
  for (const c of cmds) {
    const a = c.args as Record<string, any>;
    switch (c.type) {
      case "photos.set_title": {
        const m = { ...(lib.meta![a.photoId] ?? {}) };
        for (const k of ["title", "caption"] as const) {
          if (typeof a[k] !== "string") continue;
          if (a[k]) m[k] = a[k];
          else delete m[k];
        }
        if (m.title || m.caption) lib.meta![a.photoId] = m;
        else delete lib.meta![a.photoId];
        break;
      }
      case "photos.favorite":
        for (const id of ids(a.photoIds)) {
          if (a.favorite === false) fav.delete(id);
          else fav.add(id);
        }
        break;
      case "photos.album_create":
        if (typeof a.albumId === "string" && !album(a.albumId)) {
          lib.albums!.push({ id: a.albumId, name: String(a.name ?? ""), photos: [...new Set(ids(a.photoIds))], createdAt: c.addedAt });
          created.add(a.albumId);
        }
        break;
      case "photos.album_rename": {
        const x = album(a.albumId);
        if (x && typeof a.name === "string") x.name = a.name;
        break;
      }
      case "photos.album_delete":
        lib.albums = lib.albums!.filter((x) => x.id !== a.albumId);
        break;
      case "photos.album_add": {
        const x = album(a.albumId);
        if (x) for (const id of ids(a.photoIds)) if (!x.photos.includes(id)) x.photos.push(id);
        break;
      }
      case "photos.album_remove": {
        const x = album(a.albumId);
        if (x) {
          const drop = new Set(ids(a.photoIds));
          x.photos = x.photos.filter((id) => !drop.has(id));
        }
        break;
      }
      case "photos.album_cover": {
        const x = album(a.albumId);
        if (x && typeof a.photoId === "string") x.cover = a.photoId;
        break;
      }
      case "photos.delete": {
        const drop = new Set(ids(a.photoIds));
        const deleted = new Set(lib.deleted ?? []);
        for (const id of drop) {
          deleted.add(id);
          fav.delete(id);
          delete lib.meta![id];
        }
        lib.deleted = [...deleted];
        for (const x of lib.albums!) {
          x.photos = x.photos.filter((id) => !drop.has(id));
          if (x.cover && drop.has(x.cover)) x.cover = undefined;
        }
        break;
      }
      case "photos.person_name":
        if (typeof a.cluster === "number") {
          if (typeof a.name === "string" && a.name) lib.people![String(a.cluster)] = a.name;
          else delete lib.people![String(a.cluster)];
        }
        break;
    }
  }
  lib.favorites = [...fav];
  return created;
}

interface PhotoState {
  /** The manifest without the deleted photos (people and categories recounted). */
  m: Manifest;
  byId: Map<string, ManifestPhoto>;
  /** Every photo the manifest lists, in its order (embedding row i = photo i), and the hidden ids. */
  all: ManifestPhoto[];
  hidden: Set<string>;
  lib: PhotoLibrary;
  favorites: Set<string>;
  queuedAlbums: Set<string>;
  /** The `photos.*` commands still waiting, oldest first. */
  cmds: Command[];
}

async function state(ctx: ToolCtx): Promise<PhotoState> {
  requireSection(ctx, "photos");
  const man = await loadManifest(ctx);
  if (!man) throw new ToolError("The photo archive has not been published yet: run the Photos pipeline on the PC first.");
  const lib = cleanLibrary(await readDoc<unknown>(ctx, LIBRARY));
  const cmds = await pendingCommands(ctx, "photos.");
  const queuedAlbums = applyQueued(lib, cmds);
  const hidden = new Set(lib.deleted ?? []);
  const m = hiding(man.m, hidden);
  const byId = m === man.m ? man.byId : new Map(m.photos.map((p) => [p.id.toLowerCase(), p]));
  return { m, byId, all: man.m.photos, hidden, lib, favorites: new Set(lib.favorites), queuedAlbums, cmds };
}

/** The manifest without `ids` (a new object: the cached one is shared): clusters and categories recounted, a deleted
 * cover moved to the best remaining photo, emptied ones dropped. Cluster numbers never change. */
function hiding(m: Manifest, ids: Set<string>): Manifest {
  if (!ids.size || !m.photos.some((p) => ids.has(p.id))) return m;
  const gone = m.photos.filter((p) => ids.has(p.id));
  const kept = m.photos.filter((p) => !ids.has(p.id));
  const lost = new Map<number, number>();
  for (const p of gone) for (const f of p.faces ?? []) if (typeof f?.c === "number") lost.set(f.c, (lost.get(f.c) ?? 0) + 1);
  const largestFace = (c: number) => {
    let best: { a: number; id: string } | null = null;
    for (const p of kept) {
      for (const f of p.faces ?? []) {
        if (f?.c !== c) continue;
        const a = Array.isArray(f.b) && f.b.length === 4 ? f.b[2] * f.b[3] : 0;
        if (!best || a > best.a) best = { a, id: p.id };
      }
    }
    return best?.id ?? null;
  };
  const clusters = (m.clusters ?? []).flatMap((c) => {
    const n = (typeof c.n === "number" ? c.n : 0) - (lost.get(c.c) ?? 0);
    if (n <= 0) return [];
    return [{ ...c, n, cover: c.cover && ids.has(c.cover) ? largestFace(c.c) : c.cover }];
  });
  const has = (p: ManifestPhoto, label: string) => photoLabels(p).includes(normalize(label).join(" "));
  const score = (p: ManifestPhoto, label: string) => {
    const want = normalize(label).join(" ");
    const t = (Array.isArray(p.tags) ? p.tags : []).find((x) => typeof x?.t === "string" && normalize(x.t).join(" ") === want);
    return typeof t?.s === "number" ? t.s : 0;
  };
  const categories = Array.isArray(m.categories) ? m.categories.flatMap((c) => {
    const n = c.n - gone.filter((p) => has(p, c.t)).length;
    if (n <= 0) return [];
    if (!c.cover || !ids.has(c.cover)) return [{ ...c, n }];
    let cover: string | null = null;
    let best = -1;
    for (const p of kept) {
      if (!has(p, c.t)) continue;
      const s = score(p, c.t);
      if (s > best) [best, cover] = [s, p.id];
    }
    return [{ ...c, n, cover }];
  }) : m.categories;
  return { ...m, photos: kept, clusters, categories };
}

// MARK: edits

/** The phone's edit recipe of one photo: `Documents/Photos/edits/<id>.json` in the backup (shared format, v1). */
const EDITS = "Photos/edits/";
const EDIT_ID = /^[A-Za-z0-9_-]{1,128}$/;
const WALL_CLOCK = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/;
const QUARTER_TURNS = [0, 90, 180, 270];

interface PhotoEdits {
  /** Local wall-clock time "YYYY-MM-DDTHH:MM:SS". */
  date?: string;
  location?: { lat: number; lon: number };
  /** Clockwise, 0/90/180/270. */
  rotate: number;
  /** A rendered image of pixel edits (crop, adjustments, filters, markup) exists. */
  pixels: boolean;
  videoTrim?: { start: number; end: number };
  /** Commands still waiting in the inbox changed this. */
  pending: boolean;
}

const finite = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x);

function coords(x: unknown): { lat: number; lon: number } | undefined {
  const l = x as { lat?: unknown; lon?: unknown } | null;
  if (!l || typeof l !== "object" || !finite(l.lat) || !finite(l.lon)) return undefined;
  if (Math.abs(l.lat) > 90 || Math.abs(l.lon) > 180) return undefined;
  return { lat: l.lat, lon: l.lon };
}

/** The backed-up edit recipe of a photo (missing or invalid: no edits), with the still-queued edit commands on top, oldest first. */
async function editsOf(ctx: ToolCtx, s: PhotoState, p: ManifestPhoto): Promise<PhotoEdits> {
  const e: PhotoEdits = { rotate: 0, pixels: false, pending: false };
  const raw = EDIT_ID.test(p.id) ? await readDoc<any>(ctx, `${EDITS}${p.id}.json`) : null;
  if (raw && typeof raw === "object" && !Array.isArray(raw) && (typeof raw.id !== "string" || raw.id.toLowerCase() === p.id.toLowerCase())) {
    if (typeof raw.date === "string" && WALL_CLOCK.test(raw.date)) e.date = raw.date;
    e.location = coords(raw.location);
    if (QUARTER_TURNS.includes(raw.rotate)) e.rotate = raw.rotate;
    e.pixels = typeof raw.render === "string" && !!raw.render;
    const t = raw.videoTrim;
    if (t && typeof t === "object" && finite(t.start) && finite(t.end)) e.videoTrim = { start: t.start, end: t.end };
  }
  const id = p.id.toLowerCase();
  for (const c of s.cmds) {
    const a = c.args as Record<string, any>;
    if (typeof a?.photoId !== "string" || a.photoId.toLowerCase() !== id) continue;
    switch (c.type) {
      case "photos.set_date":
        if (typeof a.date !== "string") continue;
        e.date = a.date;
        break;
      case "photos.set_location": {
        const l = coords(a);
        if (!l) continue;
        e.location = l;
        break;
      }
      case "photos.rotate":
        if (!QUARTER_TURNS.includes(a.degrees)) continue;
        e.rotate = (e.rotate + a.degrees) % 360;
        break;
      case "photos.revert":
        Object.assign(e, { date: undefined, location: undefined, rotate: 0, pixels: false, videoTrim: undefined });
        break;
      default:
        continue;
    }
    e.pending = true;
  }
  return e;
}

/** What photos_get shows of the edits, or undefined when the photo is not edited. */
function editedInfo(e: PhotoEdits) {
  if (!e.date && !e.location && !e.rotate && !e.pixels && !e.videoTrim) return undefined;
  return {
    date: e.date, location: e.location, rotate: e.rotate || undefined, pixels: e.pixels || undefined, videoTrim: e.videoTrim,
    pending: e.pending || undefined,
  };
}

/** "YYYY-MM-DDTHH:MM[:SS]" → "YYYY-MM-DDTHH:MM:SS", a real calendar date and time between 1826 and 2100. */
function wallClock(raw: string): string {
  const v = raw.trim();
  if (/^\d{4}-\d{2}-\d{2}$/.test(v)) throw new ToolError(`Give the time too: "${v}T12:00" (local time, YYYY-MM-DDTHH:MM).`);
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(v);
  if (!m) throw new ToolError(`"${v}" is not a date and time: use Andrea's local time as YYYY-MM-DDTHH:MM or YYYY-MM-DDTHH:MM:SS.`);
  const [y, mo, d, h, mi, se] = m.slice(1).map((x) => (x === undefined ? 0 : Number(x)));
  if (y < 1826 || y > 2100) throw new ToolError(`The year must be between 1826 and 2100 (got ${y}).`);
  const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (mo < 1 || mo > 12 || d < 1 || d > days[mo - 1] || h > 23 || mi > 59 || se > 59) throw new ToolError(`${v} is not a real date and time.`);
  return `${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6] ?? "00"}`;
}

const sixDecimals = (x: number) => Math.round(x * 1e6) / 1e6 + 0; // + 0 turns -0 into 0

// MARK: references

const SEARCH_HINT = "Use photos_search to find photo ids.";

function onePhoto(s: PhotoState, ref: string): ManifestPhoto {
  const p = s.byId.get(ref.trim().toLowerCase());
  if (!p) throw new ToolError(`Unknown photo id: ${ref}. ${SEARCH_HINT}`);
  return p;
}

/** Photo ids → manifest photos (each once, in the given order); unknown ids fail, listing them all. */
function photoList(s: PhotoState, refs: unknown): ManifestPhoto[] {
  const list = Array.isArray(refs) ? (refs as string[]) : [];
  const unknown: string[] = [];
  const out: ManifestPhoto[] = [];
  for (const r of list) {
    const p = s.byId.get(r.toLowerCase());
    if (!p) unknown.push(r);
    else if (!out.includes(p)) out.push(p);
  }
  if (unknown.length) throw new ToolError(`Unknown photo id${unknown.length > 1 ? "s" : ""}: ${unknown.slice(0, 30).join(", ")}. ${SEARCH_HINT}`);
  if (!out.length) throw new ToolError("Give at least one photo id.");
  return out;
}

interface AlbumRef extends Named {
  raw: PhotoAlbum;
}

function albumRefs(s: PhotoState): AlbumRef[] {
  return (s.lib.albums ?? []).map((a) => ({ id: a.id, name: a.name, pending: s.queuedAlbums.has(a.id) || undefined, raw: a }));
}

function findAlbum(s: PhotoState, ref: string): AlbumRef {
  const l = albumRefs(s);
  return resolve(l, ref, "album", `Albums: ${l.map((a) => a.name).join(", ") || "(none)"}. photos_albums lists them.`);
}

const albumFp = (a: AlbumRef) => JSON.stringify([a.raw.name, a.raw.photos.length]);

/** Every cluster the manifest knows (cluster list and faces). */
function knownClusters(s: PhotoState): Set<number> {
  const out = new Set<number>();
  for (const c of s.m.clusters ?? []) if (typeof c?.c === "number") out.add(c.c);
  for (const p of s.m.photos) for (const f of p.faces ?? []) if (typeof f?.c === "number") out.add(f.c);
  return out;
}

/** A person by cluster number or name → the effective (merge target) cluster. */
function findPerson(s: PhotoState, ref: string): number {
  const r = ref.trim();
  const known = knownClusters(s);
  if (/^\d+$/.test(r)) {
    const c = Number(r);
    if (!known.has(c)) throw new ToolError(`No person with cluster number ${c}. photos_people lists them.`);
    return effectiveCluster(c, s.lib.merges);
  }
  const named = new Map<number, string>();
  for (const c of known) {
    const t = effectiveCluster(c, s.lib.merges);
    const n = personName(t, s.lib);
    if (n) named.set(t, n);
  }
  const all = [...named.entries()];
  const exact = all.filter(([, n]) => norm(n) === norm(r));
  const hits = exact.length ? exact : all.filter(([, n]) => matches(r, n));
  if (!hits.length) throw new ToolError(`No person named "${r}". photos_people lists the people (unnamed ones by cluster number).`);
  if (hits.length > 1) throw new ToolError(`Several people match "${r}": ${hits.slice(0, 8).map(([c, n]) => `${n} (cluster ${c})`).join(", ")}. Pass the cluster number.`);
  return hits[0][0];
}

function peopleOf(s: PhotoState, p: ManifestPhoto): string[] {
  const out: string[] = [];
  for (const f of p.faces ?? []) {
    if (typeof f?.c !== "number") continue;
    const n = personName(f.c, s.lib) ?? `person ${effectiveCluster(f.c, s.lib.merges)}`;
    if (!out.includes(n)) out.push(n);
  }
  return out;
}

const strings = (x: unknown): string[] => (Array.isArray(x) ? x.filter((v): v is string => typeof v === "string" && !!v) : []);
const tagNames = (p: ManifestPhoto): string[] =>
  (Array.isArray(p.tags) ? p.tags : []).map((t) => t?.t).filter((t): t is string => typeof t === "string" && !!t);

function item(s: PhotoState, p: ManifestPhoto, albums: Map<string, string[]>, score?: number) {
  const meta = s.lib.meta?.[p.id];
  const people = peopleOf(s, p);
  const inAlbums = albums.get(p.id) ?? [];
  const tags = tagNames(p).slice(0, 10);
  const colors = strings(p.colors);
  const flags = strings(p.flags);
  return {
    id: p.id, taken: p.taken ?? undefined, kind: p.kind, place: p.place, camera: p.cam || undefined, title: meta?.title, caption: meta?.caption,
    people: people.length ? people : undefined, albums: inAlbums.length ? inAlbums : undefined,
    tags: tags.length ? tags : undefined, colors: colors.length ? colors : undefined, flags: flags.length ? flags : undefined,
    favorite: s.favorites.has(p.id), score: score === undefined ? undefined : Math.round(score * 1000) / 1000,
  };
}

const CATEGORY_GROUPS = ["things", "places", "colors", "types", "events", "activities", "food", "animals", "nature"];
// Flag → category group (the PC's FLAG_GROUPS); the Italian names of manifests from before the switch to English too.
const FLAG_GROUP: Record<string, string> = {
  food: "food", animal: "animals", landscape: "nature", night: "nature", cibo: "food", animale: "animals", paesaggio: "nature", notte: "nature",
};

/** The manifest's categories, or (an older manifest) the same list counted from the photos' labels. */
function categoriesOf(s: PhotoState, vocab: VocabEntry[] | null, min: number): Category[] {
  if (Array.isArray(s.m.categories) && min >= 2) {
    return s.m.categories.filter((c) => c && typeof c.t === "string" && typeof c.n === "number" && c.n >= min);
  }
  const groupOf = new Map<string, string>();
  for (const e of vocab ?? []) if (entryLabel(e) && typeof e.group === "string") groupOf.set(entryLabel(e), e.group);
  const acc = new Map<string, Category>();
  const add = (t: string, group: string, id: string) => {
    const c = acc.get(t);
    if (c) c.n++;
    else acc.set(t, { t, n: 1, cover: id, group });
  };
  for (const p of s.m.photos) {
    for (const t of tagNames(p)) add(t, groupOf.get(t) ?? "things", p.id);
    for (const c of strings(p.colors)) add(c, "colors", p.id);
    for (const f of strings(p.flags)) add(f, FLAG_GROUP[f] ?? "types", p.id);
  }
  return [...acc.values()].filter((c) => c.n >= min).sort((a, b) => b.n - a.n || (a.t < b.t ? -1 : a.t > b.t ? 1 : 0));
}

/**
 * The normalised labels a `category` argument stands for: the name itself (case, accents, plurals tolerated) and the
 * English label of a vocabulary term, colour form or flag word it matches ("spiaggia" → beach, "rossa" → red).
 */
function categoryLabels(label: string, vocab: VocabEntry[] | null): Set<string> {
  const want = normalize(label);
  if (!want.length) return new Set();
  const head = want.slice(0, -1).join(" ");
  const keys = new Set(variants(want[want.length - 1]).map((v) => (head ? `${head} ${v}` : v)));
  const table = termTable(vocab, []);
  for (const k of [...keys]) for (const l of table.get(k)?.labels ?? []) keys.add(l);
  return keys;
}

const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;
const photoProp: PropSchema = { type: "string", maxLength: 100, description: "Photo id (from photos_search)" };
const photosProp = (max: number): PropSchema => ({ type: "array", maxItems: max, items: { type: "string", maxLength: 100 }, description: `Photo ids (1–${max})` });
const albumProp: PropSchema = { type: "string", maxLength: 200, description: "Album name or id" };

// MARK: read tools

const photosSearch: Tool = {
  name: "photos_search",
  title: "Photos: search",
  description:
    "Searches Andrea's photo archive (only if he shared Photos). `query` understands English and Italian: years, months and seasons " +
    "(\"August 2019\", \"agosto\", \"summer\"), things in the picture (\"boat\", \"torta di compleanno\"), the PC's labels (English names; " +
    "Italian words map to them): concept tags, dominant colours (\"red car\", \"auto rossa\") and flags (selfie, screenshot, document, receipt, " +
    "portrait, landscape, night, black and white, food, animal, text, short video), and words in titles, captions, text in the photo, places, " +
    "people's names and album names. Every word must match (\"dog beach\" = both); exact label/text hits rank first, then visual similarity. " +
    "`category` keeps photos carrying that " +
    "tag/colour/flag (photos_categories lists them). The other filters AND on top (camera: part of the device name, e.g. \"iPhone 15\"; " +
    "undated: files without a date); without a query, newest first. Returns photo ids (with their tags, colours, flags) for the other photos_ tools.",
  input: schema({
    query: { type: "string", maxLength: 200 },
    title: { type: "string", maxLength: 200, description: "Words in the title or caption" },
    place: { type: "string", maxLength: 100 },
    person: { type: "string", maxLength: 100, description: "Person name or cluster number (photos_people)" },
    album: albumProp,
    from: dateProp("Taken on or after, YYYY-MM-DD"),
    to: dateProp("Taken on or before, YYYY-MM-DD"),
    favorites: { type: "boolean", description: "true: favorites only" },
    kind: { type: "string", enum: ["photo", "video"] },
    year: { type: "integer", minimum: 1900, maximum: 2100 },
    undated: { type: "boolean", description: "true: only files without a capture date" },
    camera: { type: "string", maxLength: 100, description: "Camera device, or part of it (\"iPhone 15 Pro\", \"LG-H870\")" },
    category: { type: "string", maxLength: 100, description: "A tag, colour or flag the photo must carry (\"beach\", \"red\", \"selfie\"; Italian works too)" },
    limit: { type: "integer", minimum: 1, maximum: 100, description: "Max results (default 25)" },
  }),
  kind: "read",
  async run(ctx, a) {
    const s = await state(ctx);
    const notes: string[] = [];
    let voc0: Promise<Awaited<ReturnType<typeof loadVocab>>> | null = null;
    const vocab = () => (voc0 ??= loadVocab(ctx));
    // The category's English label(s): an Italian name ("spiaggia") finds the photos labelled "beach".
    const wanted = a.category ? categoryLabels(a.category, (await vocab())?.entries ?? null) : null;
    let list: { p: ManifestPhoto; score?: number }[];
    if (a.query) {
      const [emb, voc, vv] = await Promise.all([loadEmbeddings(ctx), vocab(), loadVocabVectors(ctx)]);
      if (!voc || !vv) notes.push("The search vocabulary is not published yet: words for things in the picture only match titles, captions, text in photos, places, people and albums.");
      else if (!emb) notes.push("Image embeddings are not published yet: words for things in the picture only match titles, captions, text in photos and albums.");
      const hits = searchPhotos({
        photos: s.all, library: s.lib, vectors: emb as Rows | null, vocab: voc && vv ? voc.entries : null, vocabVectors: vv, dim: voc?.dim ?? DEFAULT_DIM,
      }, a.query);
      list = hits.filter((h) => !s.hidden.has(h.id)).map((h) => ({ p: s.byId.get(h.id.toLowerCase())!, score: h.score }));
    } else {
      list = [...s.m.photos].sort(newestFirst).map((p) => ({ p }));
    }
    const inAlbum = a.album ? new Set(findAlbum(s, a.album).raw.photos) : null;
    const person = a.person ? findPerson(s, a.person) : null;
    list = list.filter(({ p }) => {
      const meta = s.lib.meta?.[p.id];
      const day = (p.taken ?? "").slice(0, 10);
      return (!a.title || matches(a.title, meta?.title, meta?.caption))
        && (!a.place || matches(a.place, p.place))
        && (person === null || (p.faces ?? []).some((f) => effectiveCluster(f.c, s.lib.merges) === person))
        && (!inAlbum || inAlbum.has(p.id))
        && (!a.from || (!!day && day >= a.from))
        && (!a.to || (!!day && day <= a.to))
        && (a.favorites !== true || s.favorites.has(p.id))
        && (!a.kind || p.kind === a.kind)
        && (!a.year || (p.taken ?? "").slice(0, 4) === String(a.year))
        && (a.undated !== true || !p.taken)
        && (!a.camera || (!!p.cam && matches(a.camera, p.cam)))
        && (!wanted || photoLabels(p).some((l) => wanted.has(l)));
    });
    const albums = albumNamesByPhoto(s.lib);
    return {
      total: list.length,
      items: list.slice(0, a.limit ?? 25).map(({ p, score }) => item(s, p, albums, score)),
      note: notes.length ? notes.join(" ") : undefined,
      // A camera that matched nothing: the devices the archive knows, to retry with.
      cameras: a.camera && !list.length ? [...new Set(s.m.photos.map((p) => p.cam).filter((c): c is string => !!c))].sort() : undefined,
    };
  },
};

function base64(bytes: Uint8Array): string {
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

const photosGet: Tool = {
  name: "photos_get",
  title: "Photos: see a photo",
  description:
    "Shows one photo (by id) as its thumbnail image, with its details: date, kind, size, place, GPS, text found in it, title, caption, people, " +
    "albums, favorite and archive path. A photo edited in nowfrog also gets `edited`: the new date and time, location, rotation (clockwise), " +
    "pixels: true for pixel edits (crop, adjustments, filters, markup), videoTrim, and pending: true while queued edits are not applied yet. " +
    "The thumbnail is the original.",
  input: schema({ photo: photoProp }, ["photo"]),
  kind: "read",
  async run(ctx, a) {
    const s = await state(ctx);
    const p = onePhoto(s, a.photo);
    const albums = albumNamesByPhoto(s.lib);
    const { score: _s, ...base } = item(s, p, albums);
    const info: Record<string, unknown> = {
      ...base, size: p.w && p.h ? `${p.w}×${p.h}` : undefined, gps: p.gps, text: p.text, path: p.path, lens: p.lens || undefined,
      edited: editedInfo(await editsOf(ctx, s, p)),
    };
    let thumb: Uint8Array | null = null;
    if (typeof p.pack === "string" && PACK_NAME.test(p.pack) && typeof p.len === "number" && p.len > 0 && p.len <= MAX_THUMB) {
      const o = await ctx.env.BACKUP.get(PREFIX + "packs/" + p.pack, { range: { offset: Math.max(0, p.off ?? 0), length: p.len } });
      if (o) thumb = new Uint8Array(await o.arrayBuffer());
    }
    if (!thumb) info.note = "No thumbnail is published for this photo yet.";
    const text = { type: "text" as const, text: JSON.stringify(info) };
    return new ToolContent(thumb ? [{ type: "image", data: base64(thumb), mimeType: "image/jpeg" }, text] : [text]);
  },
};

const photosCategories: Tool = {
  name: "photos_categories",
  title: "Photos: categories",
  description:
    "The categories of Andrea's photo archive, as the PC labelled them (English names): concept tags (\"beach\", \"dog\"), dominant colours " +
    "and flags (selfie, screenshot, document, …), each with its number of photos, a cover photo id and its group (things, places, colors, types, events, " +
    "activities, food, animals, nature). Most photos first. Pass a name as photos_search `category` (or `query`) to get the photos.",
  input: schema({
    group: { type: "string", enum: CATEGORY_GROUPS },
    min: { type: "integer", minimum: 1, maximum: 1000, description: "Fewest photos a category needs (default 2)" },
    limit: { type: "integer", minimum: 1, maximum: 500, description: "Max categories (default 100)" },
  }),
  kind: "read",
  async run(ctx, a) {
    const s = await state(ctx);
    const voc = Array.isArray(s.m.categories) && (a.min ?? 2) >= 2 ? null : await loadVocab(ctx);
    let list = categoriesOf(s, voc?.entries ?? null, a.min ?? 2);
    if (a.group) list = list.filter((c) => c.group === a.group);
    return { total: list.length, categories: list.slice(0, a.limit ?? 100) };
  },
};

const photosPeople: Tool = {
  name: "photos_people",
  title: "Photos: people",
  description: "The people recognised in Andrea's photos: cluster number, name (if he gave one), number of photos and a cover photo id. Merged clusters are folded into the one they were merged into.",
  input: schema({ limit: { type: "integer", minimum: 1, maximum: 200, description: "Max people (default 50)" } }),
  kind: "read",
  async run(ctx, a) {
    const s = await state(ctx);
    const groups = new Map<number, { photos: Set<string>; merged: Set<number>; first?: string }>();
    const group = (c: number) => {
      const t = effectiveCluster(c, s.lib.merges);
      let g = groups.get(t);
      if (!g) groups.set(t, (g = { photos: new Set(), merged: new Set() }));
      if (c !== t) g.merged.add(c);
      return g;
    };
    for (const c of knownClusters(s)) group(c);
    for (const p of s.m.photos) {
      for (const f of p.faces ?? []) {
        if (typeof f?.c !== "number") continue;
        const g = group(f.c);
        g.photos.add(p.id);
        g.first ??= p.id;
      }
    }
    const covers = new Map((s.m.clusters ?? []).map((c) => [c.c, c.cover ?? undefined]));
    const people = [...groups.entries()].map(([c, g]) => ({
      cluster: c, name: personName(c, s.lib), photos: g.photos.size,
      cover: covers.get(c) ?? [...g.merged].map((m) => covers.get(m)).find(Boolean) ?? g.first,
      merged: g.merged.size ? [...g.merged].sort((x, y) => x - y) : undefined,
    })).sort((x, y) => y.photos - x.photos || x.cluster - y.cluster);
    return { total: people.length, people: people.slice(0, a.limit ?? 50) };
  },
};

const photosAlbums: Tool = {
  name: "photos_albums",
  title: "Photos: albums",
  description: "Andrea's photo albums: id, name, number of photos, cover photo id, creation date. Albums Claude created that the phone has not applied yet show with pending: true.",
  input: schema({}),
  kind: "read",
  async run(ctx) {
    const s = await state(ctx);
    const albums = albumRefs(s).map((a) => ({ id: a.id, name: a.name, count: a.raw.photos.length, cover: a.raw.cover, created: a.raw.createdAt, pending: a.pending }));
    return { total: albums.length, albums };
  },
};

// MARK: write tools

const photosSetTitle: Tool = {
  name: "photos_set_title",
  title: "Photos: title and caption",
  description: "Sets the title and/or caption of one photo; \"\" clears it. Applied on the phone the next time nowfrog opens.",
  input: schema({ photo: photoProp, title: { type: "string", maxLength: 200 }, caption: { type: "string", maxLength: 2000 } }, ["photo"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    changed(a, ["title", "caption"]);
    const p = onePhoto(s, a.photo);
    const what = [a.title !== undefined ? (a.title ? `title “${a.title}”` : "clear the title") : "", a.caption !== undefined ? (a.caption ? "set the caption" : "clear the caption") : ""].filter(Boolean).join(", ");
    return queue(ctx, "photos.set_title", { photoId: p.id, title: a.title, caption: a.caption }, `Photo ${p.id}: ${what}`);
  },
};

const photosFavorite: Tool = {
  name: "photos_favorite",
  title: "Photos: favorite",
  description: "Marks photos as favorites (favorite: false removes them from Favorites).",
  input: schema({ photos: photosProp(200), favorite: { type: "boolean", description: "Default true" } }, ["photos"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const list = photoList(s, a.photos);
    const fav = a.favorite !== false;
    return queue(ctx, "photos.favorite", { photoIds: list.map((p) => p.id), favorite: fav }, `${fav ? "Add" : "Remove"} ${plural(list.length, "photo")} ${fav ? "to" : "from"} Favorites`);
  },
};

const photosCreateAlbum: Tool = {
  name: "photos_create_album",
  title: "Photos: new album",
  description: "Creates a photo album, optionally with photos. Returns its album_id, usable at once by the other album tools.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 100 }, photos: photosProp(200) }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const list = a.photos?.length ? photoList(s, a.photos) : [];
    const id = crypto.randomUUID();
    return queue(ctx, "photos.album_create", { albumId: id, name: a.name, photoIds: list.length ? list.map((p) => p.id) : undefined },
      `Create album “${a.name}”${list.length ? ` with ${plural(list.length, "photo")}` : ""}`, { album_id: id });
  },
};

const photosRenameAlbum: Tool = {
  name: "photos_rename_album",
  title: "Photos: rename album",
  description: "Renames a photo album (by name or id).",
  input: schema({ album: albumProp, name: { type: "string", minLength: 1, maxLength: 100 } }, ["album", "name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const al = findAlbum(s, a.album);
    return queue(ctx, "photos.album_rename", { albumId: al.id, name: a.name }, `Rename album “${al.name}” to “${a.name}”`);
  },
};

const photosSetCover: Tool = {
  name: "photos_set_album_cover",
  title: "Photos: album cover",
  description: "Sets which photo is the cover of an album.",
  input: schema({ album: albumProp, photo: photoProp }, ["album", "photo"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const al = findAlbum(s, a.album);
    const p = onePhoto(s, a.photo);
    return queue(ctx, "photos.album_cover", { albumId: al.id, photoId: p.id }, `Album “${al.name}”: cover photo ${p.id}`,
      al.raw.photos.includes(p.id) ? {} : { warning: "That photo is not in the album (as of the last backup)." });
  },
};

const photosDeleteAlbum: Tool = {
  name: "photos_delete_album",
  title: "Photos: delete album",
  description: "Prepares deleting a photo album. The photos themselves are never deleted: they stay in the library. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ album: albumProp }, ["album"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await state(ctx);
    const al = findAlbum(s, a.album);
    return pinned(`Delete the album “${al.name}” (${plural(al.raw.photos.length, "photo")}); the photos themselves stay in the library`, { id: al.id, fp: albumFp(al) });
  },
  async run(ctx, a) {
    const s = await state(ctx);
    const al = stillThere(albumRefs(s), a.target, albumFp, "album");
    return queue(ctx, "photos.album_delete", { albumId: al.id }, `Delete album “${al.name}” (the photos stay)`);
  },
};

const photosAddToAlbum: Tool = {
  name: "photos_add_to_album",
  title: "Photos: add to album",
  description: "Adds photos to an album (by album name or id; an album Claude just created works too).",
  input: schema({ album: albumProp, photos: photosProp(200) }, ["album", "photos"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const al = findAlbum(s, a.album);
    const list = photoList(s, a.photos);
    return queue(ctx, "photos.album_add", { albumId: al.id, photoIds: list.map((p) => p.id) }, `Add ${plural(list.length, "photo")} to album “${al.name}”`);
  },
};

const photosRemoveFromAlbum: Tool = {
  name: "photos_remove_from_album",
  title: "Photos: remove from album",
  description: "Takes photos out of an album. The photos stay in the library.",
  input: schema({ album: albumProp, photos: photosProp(200) }, ["album", "photos"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const al = findAlbum(s, a.album);
    const list = photoList(s, a.photos);
    const outside = list.filter((p) => !al.raw.photos.includes(p.id)).map((p) => p.id);
    return queue(ctx, "photos.album_remove", { albumId: al.id, photoIds: list.map((p) => p.id) }, `Remove ${plural(list.length, "photo")} from album “${al.name}”`,
      outside.length ? { not_in_album: outside } : {});
  },
};

const photosNamePerson: Tool = {
  name: "photos_name_person",
  title: "Photos: name a person",
  description: "Names a person recognised in the photos (by cluster number from photos_people, or current name); \"\" clears the name. A merged cluster names the person it was merged into.",
  input: schema({
    person: { type: "string", maxLength: 100, description: "Cluster number (e.g. \"12\") or current name" },
    name: { type: "string", maxLength: 100, description: "New name; \"\" clears" },
  }, ["person"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    if (typeof a.name !== "string") throw new ToolError("Give the new name (\"\" clears it).");
    const c = findPerson(s, a.person);
    return queue(ctx, "photos.person_name", { cluster: c, name: a.name }, a.name ? `Name person ${c} “${a.name}”` : `Clear the name of person ${c}`);
  },
};

const TARGETS: Record<string, string> = { exploreit: "ExploreIT", smileai: "SmileAI", social: "a Social draft", saved: "Saved" };

const photosSendTo: Tool = {
  name: "photos_send_to",
  title: "Photos: send to ExploreIT / SmileAI / Social / Saved",
  description:
    "Sends photos to ExploreIT, SmileAI, a new Social draft (with optional text, social only) or Library › Saved (the original " +
    "photo or video kept on the phone, one item each). The phone sends the originals from Google Drive the next time nowfrog " +
    "opens; nothing is published (a Social draft stays a draft).",
  input: schema({
    photos: photosProp(20),
    target: { type: "string", enum: ["exploreit", "smileai", "social", "saved"] },
    text: { type: "string", maxLength: 5000, description: "Draft text (social only)" },
  }, ["photos", "target"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    if (a.text !== undefined && a.target !== "social") throw new ToolError("text is only for a Social draft (target social).");
    const list = photoList(s, a.photos);
    return queue(ctx, "photos.send", { target: a.target, photoIds: list.map((p) => p.id), text: a.text || undefined },
      `Send ${plural(list.length, "photo")} to ${TARGETS[a.target]}`,
      { sends: "The phone uploads the originals from Google Drive; it fails with a reason if Drive is not connected." });
  },
};

const deleteFp = (list: ManifestPhoto[]) => list.map((p) => p.id).sort().join(",");

const photosDelete: Tool = {
  name: "photos_delete",
  title: "Photos: delete photos",
  description:
    "Prepares deleting photos (1–50, by id from photos_search): the phone moves each original to the Google Drive trash, where Andrea " +
    "can restore it for 30 days, and the photos leave the library, albums, favorites and search at once. Returns a pending action; it " +
    "runs only through confirm_action after Andrea says yes. The phone reports per photo (command_status); it needs Google Drive " +
    "connected with permission to delete.",
  input: schema({ photos: photosProp(50) }, ["photos"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await state(ctx);
    const list = photoList(s, a.photos);
    const first = list.slice(0, 5).map((p) => `${p.id}${p.taken ? ` (${p.taken.slice(0, 10)})` : ""}`).join(", ");
    return {
      summary: `Delete ${plural(list.length, "photo")}: ${first}${list.length > 5 ? ", …" : ""}. The originals move to the Google Drive trash ` +
        "(restorable from Drive for 30 days) and leave the library, albums and favorites",
      args: { target: { ids: list.map((p) => p.id), fp: deleteFp(list) } },
    };
  },
  async run(ctx, a) {
    const s = await state(ctx);
    const t = a.target as { ids?: unknown; fp?: unknown } | undefined;
    const want = Array.isArray(t?.ids) ? t!.ids.filter((x): x is string => typeof x === "string") : [];
    const list = want.map((id) => s.byId.get(id.toLowerCase())).filter((p): p is ManifestPhoto => !!p);
    if (!want.length || list.length !== want.length || deleteFp(list) !== t?.fp) {
      throw new ToolError("One of those photos changed or no longer exists since Andrea confirmed. Ask again.");
    }
    return queue(ctx, "photos.delete", { photoIds: list.map((p) => p.id) },
      `Delete ${plural(list.length, "photo")} (originals to the Google Drive trash)`,
      { deletes: "The phone moves the originals to the Google Drive trash the next time nowfrog opens; command_status says which went." });
  },
};

// MARK: edits (non-destructive, applied by the phone)

const photosSetDate: Tool = {
  name: "photos_set_date",
  title: "Photos: change date and time",
  description:
    "Changes when a photo or video was taken, as Andrea's local wall-clock time (YYYY-MM-DDTHH:MM or YYYY-MM-DDTHH:MM:SS; a bare date is " +
    "refused, give a time too). Non-destructive: the phone keeps it as an edit, nowfrog shows the new date at once and the PC pipeline " +
    "writes it into the original file on its next run. photos_revert (Revert in the app) restores the original date.",
  input: schema({ photo: photoProp, date: { type: "string", maxLength: 30, description: "Local time, YYYY-MM-DDTHH:MM[:SS]" } }, ["photo", "date"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const p = onePhoto(s, a.photo);
    const date = wallClock(a.date);
    return queue(ctx, "photos.set_date", { photoId: p.id, date }, `Photo ${p.id}: date and time ${date}`);
  },
};

const photosSetLocation: Tool = {
  name: "photos_set_location",
  title: "Photos: change location",
  description:
    "Sets where a photo or video was taken, as latitude and longitude in decimal degrees. Non-destructive: the phone keeps it as an edit " +
    "and looks up the place name itself; nowfrog shows it at once. photos_revert (Revert in the app) restores the original location.",
  input: schema({
    photo: photoProp,
    lat: { type: "number", minimum: -90, maximum: 90, description: "Latitude, -90 to 90" },
    lon: { type: "number", minimum: -180, maximum: 180, description: "Longitude, -180 to 180" },
  }, ["photo", "lat", "lon"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    const p = onePhoto(s, a.photo);
    const lat = sixDecimals(a.lat);
    const lon = sixDecimals(a.lon);
    return queue(ctx, "photos.set_location", { photoId: p.id, lat, lon }, `Photo ${p.id}: location ${lat}, ${lon}`);
  },
};

const photosRotate: Tool = {
  name: "photos_rotate",
  title: "Photos: rotate",
  description:
    "Rotates a photo by quarter turns relative to how it looks now: degrees 90, 180 or 270 clockwise, -90 counterclockwise. " +
    "Non-destructive: the phone keeps it as an edit; photos_revert (Revert in the app) undoes it. Videos are not rotated here.",
  input: schema({ photo: photoProp, degrees: { type: "integer", minimum: -90, maximum: 270, description: "90, 180, 270 (clockwise) or -90 (counterclockwise)" } }, ["photo", "degrees"]),
  kind: "write",
  async run(ctx, a) {
    const s = await state(ctx);
    if (![90, 180, 270, -90].includes(a.degrees)) throw new ToolError("degrees must be 90, 180 or 270 (clockwise) or -90 (counterclockwise).");
    const p = onePhoto(s, a.photo);
    if (p.kind === "video") throw new ToolError(`${p.id} is a video: only photos can be rotated.`);
    const degrees = (a.degrees + 360) % 360;
    return queue(ctx, "photos.rotate", { photoId: p.id, degrees }, `Photo ${p.id}: rotate ${degrees}° clockwise`);
  },
};

const revertFp = (p: ManifestPhoto) => JSON.stringify([p.path ?? "", p.kind ?? ""]);

const photosRevert: Tool = {
  name: "photos_revert",
  title: "Photos: revert to original",
  description:
    "Prepares reverting one photo or video to its original: removes every edit made in nowfrog (crop, adjustments, filters, markup, trim, " +
    "rotation) and restores the original date and location. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ photo: photoProp }, ["photo"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await state(ctx);
    const p = onePhoto(s, a.photo);
    return {
      summary: `Revert photo ${p.id} to the original: removes all edits (crop, adjustments, filters, markup, trim, rotation) and restores the original date and location`,
      args: { target: { id: p.id, fp: revertFp(p) } },
    };
  },
  async run(ctx, a) {
    const s = await state(ctx);
    const p = stillThere(s.m.photos, a.target, revertFp, "photo");
    return queue(ctx, "photos.revert", { photoId: p.id }, `Revert photo ${p.id} to the original`);
  },
};

export const photosTools: Tool[] = [
  photosSearch, photosGet, photosCategories, photosPeople, photosAlbums, photosSetTitle, photosFavorite, photosCreateAlbum, photosRenameAlbum,
  photosSetCover, photosDeleteAlbum, photosAddToAlbum, photosRemoveFromAlbum, photosNamePerson, photosSendTo, photosDelete,
  photosSetDate, photosSetLocation, photosRotate, photosRevert,
];
