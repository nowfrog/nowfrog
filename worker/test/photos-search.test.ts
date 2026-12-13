import { describe, expect, it } from "vitest";
import fixture from "./fixtures/photo-search.json";
import {
  CONCEPT_MIN, effectiveCluster, entryLabel, halfToFloat, normalize, parseQuery, personName, searchPhotos, variants,
  type PhotoLibrary, type PhotoRec, type VocabEntry,
} from "../src/mcp/tools/photos-search";

/** The shared vectors: 4-d floats, one row per photo / vocabulary entry. */
function fixtureInput() {
  const dim = 4;
  const photos = fixture.photos as unknown as (PhotoRec & { v: number[] })[];
  const vocab = fixture.vocab as unknown as (VocabEntry & { v: number[] })[];
  const vectors = new Float32Array(photos.length * dim);
  photos.forEach((p, i) => vectors.set(p.v, i * dim));
  const vocabVectors = new Float32Array(vocab.length * dim);
  vocab.forEach((e, i) => vocabVectors.set(e.v, i * dim));
  return { photos, library: fixture.library as unknown as PhotoLibrary, vectors, vocab, vocabVectors, dim, conceptMin: fixture.conceptMin };
}

describe("shared search vectors (photo-search.json)", () => {
  const input = fixtureInput();
  it("uses the shared threshold", () => {
    expect(fixture.conceptMin).toBe(CONCEPT_MIN);
  });
  for (const c of fixture.cases) {
    it(`"${c.q}" → ${JSON.stringify(c.ids)}`, () => {
      expect(searchPhotos(input, c.q).map((r) => r.id)).toEqual(c.ids);
    });
  }
  it("scores terms (+1 per exact label or textual hit, then similarity) and leaves plain queries unscored", () => {
    const r = searchPhotos(input, "barca");
    expect(r[0].id).toBe("p5");
    expect(r[0].score!).toBeGreaterThan(1);
    expect(r[1].score!).toBeCloseTo(0.95, 5);
    expect(searchPhotos(input, "agosto").every((x) => x.score === undefined)).toBe(true);
  });
  it("works on f16 rows as on floats", () => {
    const f16 = (a: Float32Array) => Uint16Array.from(a, toHalf);
    const half = { ...input, vectors: f16(input.vectors), vocabVectors: f16(input.vocabVectors) };
    for (const c of fixture.cases) expect(searchPhotos(half, c.q).map((r) => r.id), c.q).toEqual(c.ids);
  });
  it("without vocabulary or embeddings, concept words only match text and labels", () => {
    expect(searchPhotos({ ...input, vocab: null, vocabVectors: null }, "barca").map((r) => r.id)).toEqual(["p5"]);
    expect(searchPhotos({ ...input, vectors: null }, "barca").map((r) => r.id)).toEqual(["p5"]);
    expect(searchPhotos({ ...input, vocab: null, vocabVectors: null }, "rosse").map((r) => r.id)).toEqual(["p6", "p2", "p5"]);
    expect(searchPhotos({ ...input, vectors: null }, "cane").map((r) => r.id)).toEqual(["p4"]);
  });
  it("exact hits come before vector-only matches", () => {
    const r = searchPhotos(input, "auto rossa");
    expect(r.map((x) => x.id)).toEqual(["p6", "p4"]);
    expect(r[0].score!).toBeGreaterThanOrEqual(2);
    expect(r[1].score!).toBeLessThan(2);
  });
});

describe("normalize", () => {
  it("lower-cases, strips accents and splits on anything but letters and digits", () => {
    expect(normalize("Forlì, IT")).toEqual(["forli", "it"]);
    expect(normalize("fuochi d'artificio")).toEqual(["fuochi", "d", "artificio"]);
    expect(normalize("  CAFÉ-2019!! ")).toEqual(["cafe", "2019"]);
    expect(normalize("")).toEqual([]);
  });
});

describe("variants", () => {
  it("starts with the word itself", () => {
    expect(variants("lido")).toEqual(["lido"]);
  });
  it("Italian plurals", () => {
    expect(variants("barche")).toContain("barca");
    expect(variants("laghi")).toContain("lago");
    expect(variants("parchi")).toContain("parco");
    expect(variants("alghe")).toContain("alga");
    expect(variants("pesci")).toEqual(expect.arrayContaining(["pesci", "pesco", "pesce", "pescio"]));
    expect(variants("case")).toContain("casa");
    expect(variants("spiagge")).toContain("spiaggia");
    expect(variants("arance")).toContain("arancia");
  });
  it("English plurals", () => {
    expect(variants("boats")).toContain("boat");
    expect(variants("cities")).toContain("city");
    expect(variants("buses")).toContain("bus");
  });
  it("never yields an empty variant", () => {
    expect(variants("s")).toEqual(["s"]);
    expect(variants("es")).toEqual(["es", "e"]);
  });
});

describe("parseQuery", () => {
  const vocab = fixture.vocab as unknown as VocabEntry[];
  it("years and Italian / English months", () => {
    expect(parseQuery("agosto 2019", vocab)).toEqual({ years: [2019], months: [8], conceptEntries: [], terms: [], textWords: [] });
    expect(parseQuery("August", null).months).toEqual([8]);
    expect(parseQuery("dicembre january", null).months.sort((a, b) => a - b)).toEqual([1, 12]);
    expect(parseQuery("2018 2020", null).years).toEqual([2018, 2020]);
  });
  it("seasons", () => {
    expect(parseQuery("estate", null).months).toEqual([6, 7, 8]);
    expect(parseQuery("summer", null).months).toEqual([6, 7, 8]);
    expect(parseQuery("autunno", null).months).toEqual([9, 10, 11]);
    expect(parseQuery("fall", null).months).toEqual([9, 10, 11]);
    expect(parseQuery("inverno", null).months).toEqual([12, 1, 2]);
    expect(parseQuery("primavera", null).months).toEqual([3, 4, 5]);
  });
  it("years outside 1900–2100 stay text", () => {
    expect(parseQuery("1899", null)).toEqual({ years: [], months: [], conceptEntries: [], terms: [], textWords: ["1899"] });
  });
  it("longest vocabulary match with stop words still in, then stop words dropped", () => {
    expect(parseQuery("foto della torta di compleanno a Messina", vocab)).toEqual({
      years: [], months: [], conceptEntries: [2],
      terms: [{ labels: ["birthday cake"], entry: 2, text: "torta di compleanno" }], textWords: ["messina"],
    });
    expect(parseQuery("barche e mare", vocab).conceptEntries).toEqual([0, 1]);
  });
  it("colour adjectives agree in gender and number and keep the colour's vocabulary entry", () => {
    const red = vocab.findIndex((e) => e.it?.[0] === "rosso");
    for (const w of ["rosso", "rossa", "rossi", "rosse", "Red", "reds"]) {
      expect(parseQuery(w, vocab).terms, w).toEqual([{ labels: ["red"], entry: red, text: w.toLowerCase() }]);
    }
    expect(parseQuery("auto bianche", null).terms.map((t) => t.labels)).toEqual([["white"]]);
    expect(parseQuery("auto bianche", null).textWords).toEqual(["auto"]);
  });
  it("flag phrases win over their words", () => {
    expect(parseQuery("foto in bianco e nero", null).terms.map((t) => t.labels)).toEqual([["black and white"]]);
    expect(parseQuery("black and white photos", null).terms.map((t) => t.labels)).toEqual([["black and white"]]);
    expect(parseQuery("schermate", null).terms.map((t) => t.labels)).toEqual([["screenshot"]]);
    expect(parseQuery("screenshots", null).terms.map((t) => t.labels)).toEqual([["screenshot"]]);
    expect(parseQuery("scontrini", null).terms.map((t) => t.labels)).toEqual([["receipt"]]);
    expect(parseQuery("video brevi", null).terms.map((t) => t.labels)).toEqual([["short video"]]);
  });
  it("labels carried by photos are terms even outside the vocabulary", () => {
    expect(parseQuery("sunsets", null, ["sunset"]).terms).toEqual([{ labels: ["sunset"], entry: -1, text: "sunsets" }]);
    // a manifest from before the switch to English: its Italian labels still match
    expect(parseQuery("tramonti", null, ["tramonto"]).terms).toEqual([{ labels: ["tramonto"], entry: -1, text: "tramonti" }]);
  });
  it("Italian terms ask for the entry's English label", () => {
    const v = [{ it: ["tramonto", "tramonti"], en: ["sunset", "sunsets"] }, { it: ["gruppo di amici"], en: ["group of friends"] },
      { it: ["spiaggia", "spiagge"], en: ["beach", "beaches"] }];
    expect(v.map(entryLabel)).toEqual(["sunset", "group of friends", "beach"]);
    expect(entryLabel({ it: ["solo italiano"] })).toBe("solo italiano");
    for (const [q, label, entry] of [["tramonti", "sunset", 0], ["Sunsets", "sunset", 0], ["gruppo di amici", "group of friends", 1],
      ["group of friends", "group of friends", 1], ["spiagge", "beach", 2], ["beaches", "beach", 2]] as const) {
      const got = parseQuery(q, v);
      expect(got.terms.map((t) => t.labels), q).toEqual([[label]]);
      expect(got.conceptEntries, q).toEqual([entry]);
    }
  });
});

describe("people", () => {
  const lib: PhotoLibrary = { people: { "1": "Maria", "5": "Luca" }, merges: { "2": 1, "3": 2, "7": 8, "8": 7 } };
  it("follows merges transitively and ignores cycles", () => {
    expect(effectiveCluster(2, lib.merges)).toBe(1);
    expect(effectiveCluster(3, lib.merges)).toBe(1);
    expect(effectiveCluster(5, lib.merges)).toBe(5);
    expect(effectiveCluster(7, lib.merges)).toBe(7);
    expect(personName(3, lib)).toBe("Maria");
    expect(personName(9, lib)).toBeUndefined();
  });
});

describe("halfToFloat", () => {
  it("decodes IEEE 754 binary16", () => {
    expect(halfToFloat(0x0000)).toBe(0);
    expect(Object.is(halfToFloat(0x8000), -0)).toBe(true);
    expect(halfToFloat(0x3c00)).toBe(1);
    expect(halfToFloat(0xc000)).toBe(-2);
    expect(halfToFloat(0x7bff)).toBe(65504);
    expect(halfToFloat(0x3555)).toBeCloseTo(0.333251953125, 12);
    expect(halfToFloat(0x0001)).toBe(2 ** -24);
    expect(halfToFloat(0x03ff)).toBe(1023 * 2 ** -24);
    expect(halfToFloat(0x7c00)).toBe(Infinity);
    expect(halfToFloat(0xfc00)).toBe(-Infinity);
    expect(halfToFloat(0x7e00)).toBeNaN();
  });
});

describe("speed", () => {
  it("searches 10,000 × 512 f16 rows well under a second", () => {
    const n = 10_000;
    const dim = 512;
    // Random small halves: sign bit + exponent 0..13 (|x| < 0.5) + random mantissa.
    const vectors = new Uint16Array(n * dim);
    for (let i = 0; i < vectors.length; i++) vectors[i] = (Math.random() < 0.5 ? 0x8000 : 0) | ((Math.random() * 14) << 10) | ((Math.random() * 1024) | 0);
    const vocabVectors = new Uint16Array(dim);
    for (let k = 0; k < dim; k++) vocabVectors[k] = toHalf(1 / Math.sqrt(dim));
    const photos: PhotoRec[] = Array.from({ length: n }, (_, i) => ({ id: `x${i}`, taken: `20${String(10 + (i % 15))}-0${1 + (i % 9)}-01T10:00:00`, kind: "photo", faces: [] }));
    const input = { photos, library: {}, vectors, vocab: [{ it: ["barca"], en: ["boat"] }], vocabVectors, dim };
    searchPhotos(input, "barca"); // warm-up
    const t0 = performance.now();
    const r = searchPhotos(input, "barche 2019");
    const ms = performance.now() - t0;
    expect(Array.isArray(r)).toBe(true);
    expect(ms).toBeLessThan(1000);
  }, 30_000);
});

/** float → binary16 (round to nearest), for building test rows. */
const F32 = new Float32Array(1);
const U32 = new Uint32Array(F32.buffer);
function toHalf(v: number): number {
  F32[0] = v;
  const x = U32[0];
  const sign = (x >>> 16) & 0x8000;
  const exp = ((x >>> 23) & 0xff) - 127 + 15;
  let mant = x & 0x7fffff;
  if (exp <= 0) {
    if (exp < -10) return sign;
    mant |= 0x800000;
    return sign + Math.round(mant / 2 ** (14 - exp));
  }
  if (exp >= 31) return sign | 0x7c00;
  return Math.min(sign + (exp << 10) + Math.round(mant / 8192), sign + 0x7c00);
}
