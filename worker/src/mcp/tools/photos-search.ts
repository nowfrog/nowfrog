/**
 * Photos search: the same rules as NowfrogCore.PhotoSearch (docs/superpowers/plans/2026-12-12-photos-p2-app.md,
 * "Search"), checked by the shared vectors in worker/test/fixtures/photo-search.json. Pure: no R2, no clock.
 *
 * 1. Normalise (lower-case, no diacritics, split on anything not a letter or digit).
 * 2. Dates first: years 1900–2100, month names (it/en), seasons. Years OR, months OR, year AND month.
 * 3. Terms: longest match over up to 4 tokens (stop words still in; the last token may match through a plural
 *    variant) against vocabulary terms, the labels photos carry (PC tags, colours, flags: English names), colour forms
 *    ("rossa", "rossi" → red) and flag words ("schermate" → screenshot). Italian terms ask for the English label.
 * 4. Stop words dropped; the rest are text words, each to be found in title, caption, OCR text, place, people names
 *    or album names.
 * 5. Every term must hold (AND): the photo carries one of its labels or shows its words in title/caption/OCR/albums
 *    (exact hit), or its vocabulary vector scores dot ≥ CONCEPT_MIN. Score = exact hits + dot with the normalised
 *    mean of the terms' vectors (exact hits first, then similarity); without terms, newest first.
 */

export const CONCEPT_MIN = 0.2;
const MAX_SPAN = 4;

// MARK: float16

let HALF: Float32Array | null = null;

/** binary16 → float for every one of the 65536 bit patterns, built once. */
function halfTable(): Float32Array {
  if (HALF) return HALF;
  const t = new Float32Array(65536);
  for (let h = 0; h < 65536; h++) {
    const sign = h & 0x8000 ? -1 : 1;
    const exp = (h >> 10) & 0x1f;
    const mant = h & 0x3ff;
    if (exp === 0) t[h] = sign * mant * 2 ** -24;
    else if (exp === 31) t[h] = mant ? NaN : sign * Infinity;
    else t[h] = sign * (1 + mant / 1024) * 2 ** (exp - 15);
  }
  HALF = t;
  return t;
}

export function halfToFloat(h: number): number {
  return halfTable()[h & 0xffff];
}

/** Float rows (tests, small data) or raw little-endian float16 rows as published by the PC pipeline. */
export type Rows = Uint16Array | Float32Array;

/** Row `row` of `rows` as floats (allocates: only for the few query rows, never per photo). */
function rowFloats(rows: Rows, row: number, dim: number): Float32Array {
  const out = new Float32Array(dim);
  const o = row * dim;
  if (rows instanceof Float32Array) out.set(rows.subarray(o, o + dim));
  else {
    const t = halfTable();
    for (let k = 0; k < dim; k++) out[k] = t[rows[o + k]];
  }
  return out;
}

function dotRow(rows: Rows, row: number, q: Float32Array, dim: number, t: Float32Array): number {
  const o = row * dim;
  let s = 0;
  if (rows instanceof Float32Array) {
    for (let k = 0; k < dim; k++) s += rows[o + k] * q[k];
  } else {
    for (let k = 0; k < dim; k++) s += t[rows[o + k]] * q[k];
  }
  return s;
}

// MARK: text

/** Lower-case, strip diacritics, split on anything that is not a letter or digit. */
export function normalize(text: unknown): string[] {
  if (typeof text !== "string" || !text) return [];
  return text.toLowerCase().normalize("NFD").replace(/\p{M}+/gu, "").split(/[^\p{L}\p{N}]+/u).filter(Boolean);
}

const RULES: [string, string[]][] = [
  ["chi", ["co"]], ["ghi", ["go"]], ["che", ["ca"]], ["ghe", ["ga"]], ["ge", ["gia"]], ["ce", ["cia"]],
  ["i", ["o", "e", "io"]], ["e", ["a"]], ["ies", ["y"]], ["es", [""]], ["s", [""]],
];

/** The word itself, then every singular form the plural rules give (in rule order, no duplicates, never empty). */
export function variants(word: string): string[] {
  const out = [word];
  for (const [suffix, repl] of RULES) {
    if (!word.endsWith(suffix)) continue;
    const stem = word.slice(0, word.length - suffix.length);
    for (const r of repl) {
      const v = stem + r;
      if (v && !out.includes(v)) out.push(v);
    }
  }
  return out;
}

const MONTHS: Record<string, number[]> = {};
[
  ["gennaio", "january"], ["febbraio", "february"], ["marzo", "march"], ["aprile", "april"], ["maggio", "may"], ["giugno", "june"],
  ["luglio", "july"], ["agosto", "august"], ["settembre", "september"], ["ottobre", "october"], ["novembre", "november"], ["dicembre", "december"],
].forEach((names, i) => names.forEach((n) => (MONTHS[n] = [i + 1])));
for (const n of ["estate", "summer"]) MONTHS[n] = [6, 7, 8];
for (const n of ["autunno", "autumn", "fall"]) MONTHS[n] = [9, 10, 11];
for (const n of ["inverno", "winter"]) MONTHS[n] = [12, 1, 2];
for (const n of ["primavera", "spring"]) MONTHS[n] = [3, 4, 5];

export const STOP_WORDS = new Set(
  ("di a da in con su per tra fra il lo la i gli le l un uno una e ed o del dello della dei degli delle al allo alla ai agli alle " +
    "nel nello nella nei negli nelle col coi d foto photo photos picture of the an and with on at").split(" "),
);

// MARK: vocabulary and labels

export interface VocabEntry {
  it?: string[];
  en?: string[];
  prompt?: string;
  group?: string;
}

/** Colour names (the PC's palette, English) and every form a query may use: plurals, Italian gender and number. */
export const COLOR_FORMS: Record<string, string[]> = {
  red: ["red", "reds", "rosso", "rossa", "rossi", "rosse"],
  orange: ["orange", "arancione", "arancioni", "arancio"],
  yellow: ["yellow", "giallo", "gialla", "gialli", "gialle"],
  green: ["green", "greens", "verde", "verdi"],
  turquoise: ["turquoise", "teal", "turchese", "turchesi"],
  "light blue": ["light blue", "sky blue", "azzurro", "azzurra", "azzurri", "azzurre", "celeste", "celesti"],
  blue: ["blue", "blues", "blu"],
  purple: ["purple", "violet", "viola"],
  pink: ["pink", "rosa"],
  brown: ["brown", "marrone", "marroni"],
  beige: ["beige"],
  white: ["white", "whites", "bianco", "bianca", "bianchi", "bianche"],
  gray: ["gray", "grey", "grigio", "grigia", "grigi", "grigie"],
  black: ["black", "nero", "nera", "neri", "nere"],
};

/** Photo flags (set on the PC, English) and the words that ask for them, English and Italian. */
export const FLAG_TERMS: Record<string, string[]> = {
  selfie: ["selfie", "autoscatto"],
  screenshot: ["screenshot", "screen", "schermata"],
  document: ["document", "documento"],
  receipt: ["receipt", "scontrino"],
  portrait: ["portrait", "ritratto"],
  landscape: ["landscape", "paesaggio"],
  night: ["night", "notte", "notturna", "notturno"],
  "black and white": ["black and white", "b w", "bianco e nero", "b n", "bn"],
  food: ["food", "cibo"],
  animal: ["animal", "animale"],
  text: ["text", "testo", "scritta"],
  "short video": ["short video", "video breve"],
};

/** The name photos carry and the app shows: the entry's first English term (Italian in a vocabulary without English). */
export function entryLabel(e: VocabEntry | undefined): string {
  const en = Array.isArray(e?.en) ? e!.en.find((t) => typeof t === "string" && t) : undefined;
  const it = Array.isArray(e?.it) ? e!.it.find((t) => typeof t === "string" && t) : undefined;
  return en ?? it ?? "";
}

/** A matched span of the query: photo labels it asks for and the vocabulary entry behind it (if any). */
interface TermDef {
  labels: string[];
  entry: number;
}

interface VocabIndex {
  /** Normalised term (tokens joined by one space) → entry index; the first entry wins a duplicate term. */
  terms: Map<string, number>;
  /** Normalised terms of each entry, for the textual hit. */
  entryTerms: string[][];
}

const indexes = new WeakMap<VocabEntry[], VocabIndex>();

function vocabIndex(vocab: VocabEntry[]): VocabIndex {
  const known = indexes.get(vocab);
  if (known) return known;
  const terms = new Map<string, number>();
  const entryTerms = vocab.map((e, i) => {
    const mine: string[] = [];
    for (const raw of [...(Array.isArray(e?.it) ? e.it : []), ...(Array.isArray(e?.en) ? e.en : [])]) {
      const key = normalize(raw).join(" ");
      if (!key) continue;
      if (!mine.includes(key)) mine.push(key);
      if (!terms.has(key)) terms.set(key, i);
    }
    return mine;
  });
  const ix = { terms, entryTerms };
  indexes.set(vocab, ix);
  return ix;
}

const norm = (s: string) => normalize(s).join(" ");

/**
 * Every key a query span can match: vocabulary terms, the labels photos carry, colour forms, flag words. Labels are
 * English (entryLabel); every Italian term of an entry asks for the same English label ("spiaggia" → beach).
 */
export function termTable(vocab: VocabEntry[] | null | undefined, photoLabels: Iterable<string>): Map<string, TermDef> {
  const table = new Map<string, TermDef>();
  const ix = vocab?.length ? vocabIndex(vocab) : null;
  const add = (key: string, label: string) => {
    if (!key || !label) return;
    let d = table.get(key);
    if (!d) {
      // A colour form or flag word without its own entry takes the entry of the label it stands for.
      d = { labels: [], entry: ix?.terms.get(key) ?? ix?.terms.get(label) ?? -1 };
      table.set(key, d);
    }
    if (!d.labels.includes(label)) d.labels.push(label);
  };
  if (ix && vocab) {
    for (const [key, e] of ix.terms) add(key, norm(entryLabel(vocab[e])));
  }
  for (const l of photoLabels) add(norm(l), norm(l));
  for (const [c, forms] of Object.entries(COLOR_FORMS)) for (const f of forms) add(norm(f), c);
  for (const [flag, words] of Object.entries(FLAG_TERMS)) for (const w of words) add(norm(w), flag);
  return table;
}

/** A query term: a matched span (labels / vocabulary entry) or a plain text word. */
export interface QueryTerm {
  /** Normalised labels (tags, colours, flags) that satisfy it. Empty for a text word. */
  labels: string[];
  /** Vocabulary entry, -1 when none. */
  entry: number;
  /** The span or word as typed (normalised). */
  text: string;
}

export interface ParsedQuery {
  years: number[];
  months: number[];
  /** Matched vocabulary entries, in query order, each once. */
  conceptEntries: number[];
  /** Matched spans (vocabulary, labels, colours, flags), in query order. */
  terms: QueryTerm[];
  textWords: string[];
}

export function parseQuery(q: string, vocab: VocabEntry[] | null | undefined, photoLabels: Iterable<string> = []): ParsedQuery {
  const years: number[] = [];
  const months: number[] = [];
  const rest: string[] = [];
  for (const t of normalize(q)) {
    if (/^\d{4}$/.test(t) && Number(t) >= 1900 && Number(t) <= 2100) {
      if (!years.includes(Number(t))) years.push(Number(t));
    } else if (MONTHS[t]) {
      for (const m of MONTHS[t]) if (!months.includes(m)) months.push(m);
    } else rest.push(t);
  }
  const table = termTable(vocab, photoLabels);
  const conceptEntries: number[] = [];
  const terms: QueryTerm[] = [];
  const left: string[] = [];
  for (let i = 0; i < rest.length;) {
    let hit: TermDef | undefined;
    let span = 0;
    for (let n = Math.min(MAX_SPAN, rest.length - i); n >= 1 && !hit; n--) {
      const head = rest.slice(i, i + n - 1).join(" ");
      for (const v of variants(rest[i + n - 1])) {
        const d = table.get(head ? `${head} ${v}` : v);
        if (d) {
          hit = d;
          span = n;
          break;
        }
      }
    }
    if (hit) {
      const text = rest.slice(i, i + span).join(" ");
      const same = terms.find((t) => t.entry === hit!.entry && t.labels.join("|") === hit!.labels.join("|"));
      if (!same) terms.push({ labels: [...hit.labels], entry: hit.entry, text });
      if (hit.entry >= 0 && !conceptEntries.includes(hit.entry)) conceptEntries.push(hit.entry);
      i += span;
    } else {
      left.push(rest[i]);
      i++;
    }
  }
  const textWords: string[] = [];
  for (const w of left) if (!STOP_WORDS.has(w) && !textWords.includes(w)) textWords.push(w);
  return { years, months, conceptEntries, terms, textWords };
}

// MARK: library

export interface PhotoRec {
  id: string;
  taken?: string | null;
  kind?: string;
  place?: string;
  text?: string;
  faces?: { c: number }[];
  /** PC labels (manifest): concept tags best first, dominant colours, flags. */
  tags?: { t: string; s?: number }[];
  colors?: string[];
  flags?: string[];
}

/** The normalised labels a photo carries (tags, colours, flags). */
export function photoLabels(p: PhotoRec): string[] {
  const out: string[] = [];
  for (const t of Array.isArray(p.tags) ? p.tags : []) if (typeof t?.t === "string") out.push(norm(t.t));
  for (const c of Array.isArray(p.colors) ? p.colors : []) if (typeof c === "string") out.push(norm(c));
  for (const f of Array.isArray(p.flags) ? p.flags : []) if (typeof f === "string") out.push(norm(f));
  return out.filter(Boolean);
}

export interface PhotoAlbum {
  id: string;
  name: string;
  photos: string[];
  cover?: string;
  createdAt?: string;
}

/** `Documents/Photos/library.json`, the app's own data keyed by manifest photo id. */
export interface PhotoLibrary {
  version?: number;
  favorites?: string[];
  meta?: Record<string, { title?: string; caption?: string }>;
  albums?: PhotoAlbum[];
  people?: Record<string, string>;
  merges?: Record<string, number>;
  /** Photos deleted in the app (originals in the Google Drive trash) that the manifest still lists: hidden. */
  deleted?: string[];
}

/** The cluster a cluster was merged into, followed transitively; a cycle leaves the cluster as it is. */
export function effectiveCluster(c: number, merges: Record<string, number> | undefined): number {
  if (!merges) return c;
  const seen = new Set<number>([c]);
  let cur = c;
  for (;;) {
    const next = merges[String(cur)];
    if (typeof next !== "number" || !Number.isInteger(next) || next === cur) return cur;
    if (seen.has(next)) return c;
    seen.add(next);
    cur = next;
  }
}

/** The name of a cluster's person (its merge target's name), or undefined. */
export function personName(c: number, library: PhotoLibrary): string | undefined {
  const n = library.people?.[String(effectiveCluster(c, library.merges))];
  return typeof n === "string" && n.trim() ? n : undefined;
}

/** photo id → names of the albums containing it. */
export function albumNamesByPhoto(library: PhotoLibrary): Map<string, string[]> {
  const out = new Map<string, string[]>();
  for (const a of library.albums ?? []) {
    if (!a || typeof a.name !== "string" || !Array.isArray(a.photos)) continue;
    for (const id of a.photos) {
      const l = out.get(id) ?? [];
      if (!l.includes(a.name)) l.push(a.name);
      out.set(id, l);
    }
  }
  return out;
}

// MARK: search

export interface SearchInput {
  /** Manifest order: photo i ↔ row i of `vectors`. */
  photos: PhotoRec[];
  library: PhotoLibrary;
  vectors?: Rows | null;
  vocab?: VocabEntry[] | null;
  vocabVectors?: Rows | null;
  dim: number;
  conceptMin?: number;
}

export interface SearchHit {
  id: string;
  /** Only for queries with concept words: dot product, +1 for a textual hit. */
  score?: number;
}

const joinNorm = (fields: unknown[]) => fields.map((f) => normalize(f).join(" ")).filter(Boolean).join("\n");

/** Newer `taken` first (no date last), then id. */
export function newestFirst(a: { id: string; taken?: string | null }, b: { id: string; taken?: string | null }): number {
  const ta = a.taken ?? "";
  const tb = b.taken ?? "";
  if (ta !== tb) return ta < tb ? 1 : -1;
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
}

export function searchPhotos(input: SearchInput, query: string): SearchHit[] {
  const labelsOf = input.photos.map(photoLabels);
  const all = new Set<string>();
  for (const l of labelsOf) for (const x of l) all.add(x);
  const p = parseQuery(query, input.vocab, all);
  if (!p.years.length && !p.months.length && !p.terms.length && !p.textWords.length) return [];
  const lib = input.library ?? {};
  const albums = albumNamesByPhoto(lib);
  const wordVariants = p.textWords.map(variants);
  const ix = input.vocab?.length ? vocabIndex(input.vocab) : null;
  // Textual evidence of each term: its entry's terms, or the span itself.
  const termTexts = p.terms.map((t) => (t.entry >= 0 && ix ? ix.entryTerms[t.entry] ?? [t.text] : [t.text]));

  const dim = input.dim;
  const vv = input.vocabVectors;
  const t = halfTable();
  const nRows = input.vectors ? Math.floor(input.vectors.length / dim) : 0;
  const entryRow = (e: number) => (vv && e >= 0 && (e + 1) * dim <= vv.length ? rowFloats(vv, e, dim) : null);
  const termRows = p.terms.map((term) => (input.vectors ? entryRow(term.entry) : null));
  // The ranking vector: normalised mean of the terms' entry vectors.
  let q: Float32Array | null = null;
  const used = termRows.filter((r): r is Float32Array => !!r);
  if (used.length) {
    q = new Float32Array(dim);
    for (const r of used) for (let k = 0; k < dim; k++) q[k] += r[k];
    let n = 0;
    for (let k = 0; k < dim; k++) n += q[k] * q[k];
    n = Math.sqrt(n);
    if (!n) q = null;
    else for (let k = 0; k < dim; k++) q[k] /= n;
  }
  const min = input.conceptMin ?? CONCEPT_MIN;

  const out: (SearchHit & { taken?: string | null })[] = [];
  input.photos.forEach((ph, i) => {
    if (p.years.length || p.months.length) {
      const taken = typeof ph.taken === "string" ? ph.taken : "";
      const y = Number(taken.slice(0, 4));
      const m = Number(taken.slice(5, 7));
      if (p.years.length && !p.years.includes(y)) return;
      if (p.months.length && !p.months.includes(m)) return;
    }
    const meta = lib.meta?.[ph.id];
    const albumNames = albums.get(ph.id) ?? [];
    if (wordVariants.length) {
      const people = (ph.faces ?? []).map((f) => personName(f.c, lib));
      const hay = joinNorm([meta?.title, meta?.caption, ph.text, ph.place, ...people, ...albumNames]);
      if (!wordVariants.every((vs) => vs.some((v) => hay.includes(v)))) return;
    }
    if (!p.terms.length) {
      out.push({ id: ph.id, taken: ph.taken });
      return;
    }
    const mine = labelsOf[i];
    const textHay = joinNorm([meta?.title, meta?.caption, ph.text, ...albumNames]);
    const hasRow = !!input.vectors && i < nRows;
    let exact = 0;
    for (let k = 0; k < p.terms.length; k++) {
      const term = p.terms[k];
      if (term.labels.some((l) => mine.includes(l)) || termTexts[k].some((x) => x && textHay.includes(x))) {
        exact++;
        continue;
      }
      const r = termRows[k];
      if (!(r && hasRow && dotRow(input.vectors!, i, r, dim, t) >= min)) return;
    }
    const dot = q && hasRow ? dotRow(input.vectors!, i, q, dim, t) : 0;
    out.push({ id: ph.id, taken: ph.taken, score: exact + dot });
  });
  out.sort((a, b) => (a.score !== undefined && b.score !== undefined && a.score !== b.score ? b.score - a.score : newestFirst(a, b)));
  return out.map((h) => (h.score === undefined ? { id: h.id } : { id: h.id, score: h.score }));
}
