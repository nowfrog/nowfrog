import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import {
  cleanEntries, cleanRun, daily, dailyTotals, emptyImport, fillDurations, importStatus, importViews, isShort, localDay,
  mergeMonth, nextImport, parseDuration, recordImport, viewSeconds, CAP_SECONDS, MAX_ENTRIES, RUN_WINDOW_S, YT_PREFIX,
} from "../src/youtube";
import { token } from "./helpers";

// Synthetic ids only (never real watch history).
const A = "AAAAAAAAAA1", B = "BBBBBBBBBB2", C = "CCCCCCCCCC3", D = "dddddddddd4";
const T0 = Date.UTC(2026, 11, 20, 10, 0, 0) / 1000; // 2026-12-20 11:00 in Rome

async function api(method: string, path: string, body?: unknown, auth = true): Promise<Response> {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (auth) headers.Authorization = `Bearer ${await token()}`;
  return SELF.fetch(`https://w${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
}

/** A fake videos.list: durations by id; ids it does not know are left out (deleted/private). */
function youtubeAPI(durations: Record<string, string>, calls: string[][] = []): typeof fetch {
  return (async (input: RequestInfo | URL) => {
    const url = new URL(String(input));
    expect(url.hostname).toBe("www.googleapis.com");
    expect(url.searchParams.get("part")).toBe("contentDetails");
    const ids = (url.searchParams.get("id") ?? "").split(",");
    calls.push(ids);
    return Response.json({ items: ids.filter((id) => durations[id]).map((id) => ({ id, contentDetails: { duration: durations[id] } })) });
  }) as typeof fetch;
}

describe("YouTube estimate rules", () => {
  it("counts the full duration capped at 60 minutes, and 0 when unknown", () => {
    expect(viewSeconds(300)).toBe(300);
    expect(viewSeconds(5 * 3600)).toBe(CAP_SECONDS);
    expect(viewSeconds(null)).toBe(0);
    expect(viewSeconds(-1)).toBe(0);
  });

  it("marks Shorts by the URL hint or a duration of 60 s or less", () => {
    expect(isShort(0, 45)).toBe(true);
    expect(isShort(0, 60)).toBe(true);
    expect(isShort(0, 61)).toBe(false);
    expect(isShort(1, 170)).toBe(true);
    expect(isShort(0, null)).toBe(false);
    expect(isShort(0, -1)).toBe(false);
  });

  it("parses ISO 8601 durations", () => {
    expect(parseDuration("PT1H2M3S")).toBe(3723);
    expect(parseDuration("PT45S")).toBe(45);
    expect(parseDuration("P1DT2H")).toBe(26 * 3600);
    expect(parseDuration("P0D")).toBe(0);
    expect(parseDuration("nonsense")).toBeNull();
  });

  it("keeps valid rows only, in either shape", () => {
    const now = Date.UTC(2026, 11, 25);
    const r = cleanEntries([[A, T0, 1], { v: B, t: T0 + 1.9 }, ["short", T0], [C, 1_000], [D, now / 1000 + 10 * 86_400], "x"], now);
    expect(r.entries).toEqual([[A, T0, 1], [B, T0 + 1, 0]]);
    expect(r.skipped).toBe(4);
  });

  it("merges one row per video and second, sorted, keeping a later Shorts hint", () => {
    const m = { e: [] as any[] };
    expect(mergeMonth(m, [[B, T0 + 5, 0], [A, T0, 0]])).toHaveLength(2);
    expect(mergeMonth(m, [[A, T0, 1], [A, T0 + 60, 0]])).toEqual([[A, T0 + 60, 0]]);
    expect(m.e).toEqual([[A, T0, 1, null], [B, T0 + 5, 0, null], [A, T0 + 60, 0, null]]);
  });

  it("puts views on the local day, across daylight saving changes", () => {
    const rome = localDay("Europe/Rome");
    expect(rome(Date.UTC(2026, 11, 20, 23, 30) / 1000)).toBe("2026-12-21"); // 00:30 CET
    expect(rome(Date.UTC(2026, 11, 20, 22, 59) / 1000)).toBe("2026-12-20");
    expect(rome(Date.UTC(2026, 6, 1, 22, 30) / 1000)).toBe("2026-07-02"); // 00:30 CEST
    // 29 March 2026: clocks go forward at 01:00 UTC
    expect(rome(Date.UTC(2026, 2, 29, 0, 30) / 1000)).toBe("2026-03-29");
    expect(rome(Date.UTC(2026, 2, 28, 22, 59) / 1000)).toBe("2026-03-28");
    expect(rome(Date.UTC(2026, 2, 29, 22, 30) / 1000)).toBe("2026-03-30");
    expect(localDay("UTC")(Date.UTC(2026, 2, 29, 23, 59) / 1000)).toBe("2026-03-29");
  });

  it("sums the days with the shorts/normal split", () => {
    const t = dailyTotals([{ e: [[A, T0, 0, 600], [B, T0 + 10, 0, 30], [C, T0 + 20, 1, 120], [D, T0 + 30, 0, null], [A, T0 + 40, 0, 9000]] }], "Europe/Rome");
    expect(t.days["2026-12-20"]).toEqual({ seconds: 600 + 30 + 120 + 3600, shorts: 150, normal: 4200, views: 5 });
    expect(t.videos).toBe(4);
    expect(t.views).toBe(5);
  });
});

describe("YouTube history in R2", () => {
  it("imports, dedupes across exports, fills durations once and answers daily totals", async () => {
    const r1 = await importViews(env.BACKUP, [[A, T0, 0], [B, T0 + 100, 1], [C, T0 + 200, 0]]);
    expect(r1).toEqual({ added: 3, views: 3, pending: 3 });
    // the next export holds the whole history again, plus a new view in another month
    const r2 = await importViews(env.BACKUP, [[A, T0, 0], [B, T0 + 100, 1], [C, T0 + 200, 0], [A, T0 + 40 * 86_400, 0]]);
    expect(r2).toEqual({ added: 1, views: 4, pending: 3 });

    const calls: string[][] = [];
    const f = await fillDurations(env.BACKUP, "key", youtubeAPI({ [A]: "PT10M", [B]: "PT2M50S" }, calls));
    expect(f).toEqual({ looked: 3, pending: 0 });
    // A appears in two months but is looked up once
    expect(calls.flat().sort()).toEqual([A, B, C]);
    expect(await (await env.BACKUP.get(`${YT_PREFIX}durations/UC.json`))?.json()).toEqual({ CCCCCCCCCC3: -1 });

    // a later import of a known video takes the cached duration, with no lookup
    const r3 = await importViews(env.BACKUP, [[B, T0 + 3 * 86_400, 0]]);
    expect(r3.pending).toBe(0);
    expect(await fillDurations(env.BACKUP, "key", youtubeAPI({}, calls))).toEqual({ looked: 0, pending: 0 });
    expect(calls).toHaveLength(1);

    const d = await daily(env.BACKUP, "Europe/Rome");
    expect(d.days["2026-12-20"]).toEqual({ seconds: 600 + 170, shorts: 170, normal: 600, views: 3 });
    expect(d.days["2026-12-23"]).toEqual({ seconds: 170, shorts: 0, normal: 170, views: 1 });
    expect(Object.keys(d.days).sort()).toEqual(["2026-12-20", "2026-12-23", "2027-01-29"]);
    expect(d).toMatchObject({ videos: 3, views: 5, pending: 0, capMinutes: 60, tz: "Europe/Rome" });
    expect(d.rule).toMatch(/capped at 60 minutes per view/);
  });

  it("keeps durations pending without the API key, and on API errors", async () => {
    await importViews(env.BACKUP, [[A, T0, 0]]);
    expect(await fillDurations(env.BACKUP, undefined)).toMatchObject({ looked: 0, pending: 1, error: expect.stringMatching(/YOUTUBE_API_KEY/) });
    const failing = (async () => new Response("quota", { status: 403 })) as unknown as typeof fetch;
    expect(await fillDurations(env.BACKUP, "key", failing)).toMatchObject({ looked: 0, pending: 1, error: "YouTube API 403" });
    expect((await daily(env.BACKUP, "UTC")).days["2026-12-20"]).toEqual({ seconds: 0, shorts: 0, normal: 0, views: 1 });
  });

  it("stops at the call budget and goes on next time", async () => {
    const ids = Array.from({ length: 120 }, (_, i) => `v${String(i).padStart(10, "0")}`);
    await importViews(env.BACKUP, ids.map((id, i) => [id, T0 + i, 0] as [string, number, number]));
    const calls: string[][] = [];
    const all = Object.fromEntries(ids.map((id) => [id, "PT1M"]));
    expect(await fillDurations(env.BACKUP, "key", youtubeAPI(all, calls), 2)).toEqual({ looked: 100, pending: 20 });
    expect(await fillDurations(env.BACKUP, "key", youtubeAPI(all, calls), 2)).toEqual({ looked: 20, pending: 0 });
    expect(calls.map((c) => c.length)).toEqual([50, 50, 20]);
    expect((await daily(env.BACKUP, "UTC")).days["2026-12-20"].shorts).toBe(120 * 60);
  });
});

describe("YouTube import status", () => {
  const at = (s: number) => new Date(Date.UTC(2026, 11, 25, 9, 0, s));

  it("adds up the chunks of one run, starts again on the next run, ignores empty POSTs", () => {
    let r = nextImport(emptyImport(), 0, "run-1", at(0));
    expect(r).toEqual(emptyImport());
    r = nextImport(r, 4000, "run-1", at(0));
    r = nextImport(r, 12, "run-1", at(30));
    expect(r).toEqual({ lastImportAt: at(30).toISOString(), newViews: 4012, run: "run-1", imports: 1 });
    expect(nextImport(r, 0, "run-2", at(60))).toBe(r);
    r = nextImport(r, 5, "run-2", at(60));
    expect(r).toMatchObject({ newViews: 5, run: "run-2", imports: 2 });
  });

  it("without a run id, chunks close together are one import", () => {
    let r = nextImport(emptyImport(), 10, null, at(0));
    r = nextImport(r, 3, null, new Date(at(0).getTime() + (RUN_WINDOW_S - 1) * 1000));
    expect(r).toMatchObject({ newViews: 13, imports: 1 });
    r = nextImport(r, 2, null, new Date(at(0).getTime() + 2 * RUN_WINDOW_S * 1000));
    expect(r).toMatchObject({ newViews: 2, imports: 2 });
  });

  it("accepts only short plain run ids", () => {
    expect(cleanRun("20261225T090000Z-1234")).toBe("20261225T090000Z-1234");
    expect(cleanRun("x".repeat(65))).toBeNull();
    expect(cleanRun("a b")).toBeNull();
    expect(cleanRun(7)).toBeNull();
  });

  it("is kept in R2 with the history's totals", async () => {
    expect(await importStatus(env.BACKUP)).toEqual({ lastImportAt: null, newViews: 0, imports: 0, views: 0, pending: 0, historyUpdatedAt: null });
    const r = await importViews(env.BACKUP, [[A, T0, 0], [B, T0 + 1, 0]]);
    await recordImport(env.BACKUP, r.added, "run-1", at(0));
    expect(await importStatus(env.BACKUP)).toMatchObject({ lastImportAt: at(0).toISOString(), newViews: 2, imports: 1, views: 2, pending: 2 });
  });
});

describe("YouTube routes", () => {
  it("need the app's token", async () => {
    expect((await api("GET", "/youtube/import-status", undefined, false)).status).toBe(401);
    expect((await api("GET", "/youtube/daily", undefined, false)).status).toBe(401);
    expect((await api("POST", "/youtube/history", { entries: [] }, false)).status).toBe(401);
    expect((await api("POST", "/youtube/fill", undefined, false)).status).toBe(401);
  });

  it("import, fill and read daily totals over HTTP", async () => {
    const r = await api("POST", "/youtube/history", { entries: [[A, T0, 0], [A, T0, 0], ["bad", T0, 0]] });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ added: 1, views: 1, pending: 1, received: 3, skipped: 1 });
    // no YOUTUBE_API_KEY in the test Worker
    expect(await (await api("POST", "/youtube/fill")).json()).toMatchObject({ pending: 1, error: expect.any(String) });
    const d = (await (await api("GET", "/youtube/daily?tz=Europe/Rome")).json()) as any;
    expect(d.days["2026-12-20"].views).toBe(1);
    expect(d).not.toHaveProperty("entries");
    expect(JSON.stringify(d)).not.toContain(A);
  });

  it("record each run's new views for the import status", async () => {
    await api("POST", "/youtube/history", { entries: [[A, T0, 0], [B, T0 + 1, 0]], run: "run-a" });
    await api("POST", "/youtube/history", { entries: [[C, T0 + 2, 0]], run: "run-a" });
    let s = (await (await api("GET", "/youtube/import-status")).json()) as any;
    expect(s).toMatchObject({ newViews: 3, imports: 1, views: 3, pending: 3 });
    expect(Date.parse(s.lastImportAt)).toBeGreaterThan(0);
    // the next run resends everything (the PC lost its state): nothing new, the status stays
    await api("POST", "/youtube/history", { entries: [[A, T0, 0], [B, T0 + 1, 0], [C, T0 + 2, 0]], run: "run-b" });
    s = (await (await api("GET", "/youtube/import-status")).json()) as any;
    expect(s).toMatchObject({ newViews: 3, imports: 1 });
    await api("POST", "/youtube/history", { entries: [[D, T0 + 3, 0]], run: "run-c" });
    s = (await (await api("GET", "/youtube/import-status")).json()) as any;
    expect(s).toMatchObject({ newViews: 1, imports: 2, views: 4 });
    expect(JSON.stringify(s)).not.toContain(D);
  });

  it("refuse bad input", async () => {
    expect((await api("POST", "/youtube/history", { nope: 1 })).status).toBe(400);
    expect((await api("POST", "/youtube/history", { entries: Array(MAX_ENTRIES + 1).fill([A, T0, 0]) })).status).toBe(413);
    expect((await api("GET", "/youtube/daily?tz=Mars/Base")).status).toBe(400);
  });
});
