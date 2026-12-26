import { SELF, env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import {
  describeEbayFailure, dropOutliers, EbayError, estimate, isoSeconds, parseListings, parseMatch, parseWatchList, passes, quantile, readResults, resetEbayToken,
  runEbayWatch, searchListings, searchURL, stats, tokens, RESULTS_KEY, SCOPE, TOKEN_URL, WATCH_KEY, type Listing, type Match,
  type WatchResult,
} from "../src/inventory";
import { token } from "./helpers";

// Synthetic listings only (never real data).
const ID1 = "6F9619FF-8B86-D011-B42D-00C04FC964FF";
const ID2 = "7A9619FF-8B86-D011-B42D-00C04FC964AA";
const keys = { ...env, EBAY_CLIENT_ID: "test-id", EBAY_CLIENT_SECRET: "test-secret" }; // secrets-ok

function match(over: Partial<Match> = {}): Match {
  return { q: "camera", exclude: [], condition: "any", marketplace: "EBAY_IT", ...over };
}

function summary(id: string, title: string, price: number, extra: Record<string, unknown> = {}) {
  return { itemId: id, title, price: { value: String(price), currency: "EUR" }, leafCategoryIds: ["31388"], ...extra };
}

/** A fake eBay: the token endpoint and the Browse search, recording the search URLs and headers. */
function fakeEbay(items: unknown[], calls: { url: string; headers: Headers }[] = [], tokens: string[] = []): typeof fetch {
  return (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    if (url === TOKEN_URL) {
      const body = String(init?.body);
      tokens.push(body);
      expect(new Headers(init?.headers).get("Authorization")).toBe(`Basic ${btoa("test-id:test-secret")}`);
      expect(new URLSearchParams(body).get("scope")).toBe(SCOPE);
      expect(new URLSearchParams(body).get("grant_type")).toBe("client_credentials");
      return Response.json({ access_token: "tok-1", expires_in: 7200 });
    }
    calls.push({ url, headers: new Headers(init?.headers) });
    return Response.json({ itemSummaries: items });
  }) as typeof fetch;
}

async function api(method: string, path: string, body?: unknown, auth = true): Promise<Response> {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (auth) headers.Authorization = `Bearer ${await token()}`;
  return SELF.fetch(`https://w${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
}

beforeEach(async () => {
  resetEbayToken();
  await env.BACKUP.delete([WATCH_KEY, RESULTS_KEY]);
});

describe("eBay estimate rules", () => {
  it("interpolates quantiles like the app", () => {
    expect(quantile([10, 20, 30, 40], 0.5)).toBe(25);
    expect(quantile([10, 20, 30, 40], 0.25)).toBe(17.5);
    expect(stats([100, 200, 300], "EUR")).toEqual({ median: 200, p25: 150, p75: 250, count: 3, currency: "EUR" });
    expect(stats([], "EUR").median).toBeNull();
  });

  it("drops IQR outliers", () => {
    expect(dropOutliers([12, 150, 400, 410, 420, 430, 2000]).sort((a, b) => a - b)).toEqual([150, 400, 410, 420, 430]);
    expect(dropOutliers([1, 1000, 5])).toEqual([1, 1000, 5]);
  });

  it("filters by excludes, phrases, category and range", () => {
    const m = match({ exclude: ["Cover", "box only"], categoryId: "1", min: 50, max: 500 });
    const l = (title: string, price = 100, categoryId = "1"): Listing => ({ id: title, title, price, currency: "EUR", categoryId });
    expect(passes(l("Nice camera"), m)).toBe(true);
    expect(passes(l("Camera COVER blu"), m)).toBe(false);
    expect(passes(l("Camera box only"), m)).toBe(false);
    expect(passes(l("Camera box"), m)).toBe(true);
    expect(passes(l("Camera", 100, "2"), m)).toBe(false);
    expect(passes(l("Camera", 100, "2"), { ...m, epid: "9" })).toBe(true);
    expect(passes(l("Camera", 20), m)).toBe(false);
    expect(passes(l("Camera", 900), m)).toBe(false);
    expect(tokens("Città-Nuova 128GB")).toEqual(["citta", "nuova", "128gb"]);
  });

  it("estimates in the main currency only", () => {
    const ls: Listing[] = [
      { id: "1", title: "a", price: 100, currency: "EUR" }, { id: "2", title: "b", price: 200, currency: "EUR" },
      { id: "3", title: "c", price: 300, currency: "EUR" }, { id: "4", title: "d", price: 5, currency: "GBP" },
    ];
    expect(estimate(ls, match())).toEqual({ median: 200, p25: 150, p75: 250, count: 3, currency: "EUR" });
  });

  it("parses matches and refuses an empty one", () => {
    expect(parseMatch({ q: "  Leica   M6 ", exclude: "strap, ,case", condition: "used", marketplace: "EBAY_XX" })).toEqual({
      q: "Leica M6", epid: undefined, gtin: undefined, categoryId: undefined, exclude: ["strap", "case"], condition: "used",
      min: undefined, max: undefined, marketplace: "EBAY_IT",
    });
    expect(parseMatch({ q: "   " })).toBeNull();
    expect(parseMatch({ epid: "123" })?.epid).toBe("123");
    expect(parseMatch({ gtin: "12ab" })).toBeNull();
  });
});

describe("eBay Browse calls", () => {
  it("builds the search with q, category, condition and fixed price", () => {
    const u = new URL(searchURL(match({ q: "Fender Strat", categoryId: "33034", condition: "used" }), 50));
    expect(u.searchParams.get("q")).toBe("Fender Strat");
    expect(u.searchParams.get("category_ids")).toBe("33034");
    expect(u.searchParams.get("filter")).toBe("buyingOptions:{FIXED_PRICE},conditions:{USED}");
    expect(u.searchParams.get("limit")).toBe("50");
  });

  it("searches by eBay product id without the category", () => {
    const u = new URL(searchURL(match({ q: undefined, epid: "2311234", categoryId: "33034" }), 100));
    expect(u.searchParams.get("epid")).toBe("2311234");
    expect(u.searchParams.has("q")).toBe(false);
    expect(u.searchParams.has("category_ids")).toBe(false);
  });

  it("gets a token once, sends the marketplace and returns the listing shape", async () => {
    const calls: { url: string; headers: Headers }[] = [], toks: string[] = [];
    const f = fakeEbay([
      summary("v1|1|0", "Fender Stratocaster", 650, { epid: "77", thumbnailImages: [{ imageUrl: "https://i.ebayimg.com/a.jpg" }], condition: "Usato", itemWebUrl: "https://www.ebay.it/itm/1" }),
      summary("v1|2|0", "Broken price", NaN),
      { title: "no id", price: { value: "5" } },
    ], calls, toks);
    const a = await searchListings(keys, match({ q: "shape test" }), 50, { fetchImpl: f, cache: null });
    expect(a).toEqual([{
      id: "v1|1|0", title: "Fender Stratocaster", price: 650, currency: "EUR", condition: "Usato", epid: "77", categoryId: "31388",
      image: "https://i.ebayimg.com/a.jpg", url: "https://www.ebay.it/itm/1",
    }]);
    await searchListings(keys, match({ q: "shape test 2" }), 50, { fetchImpl: f, cache: null });
    expect(toks.length).toBe(1);
    expect(calls[0].headers.get("X-EBAY-C-MARKETPLACE-ID")).toBe("EBAY_IT");
    expect(calls[0].headers.get("Authorization")).toBe("Bearer tok-1");
  });

  it("reports eBay's own reason without the keys", async () => {
    const refusing = (async (input: RequestInfo | URL) => {
      if (String(input) === TOKEN_URL) {
        return Response.json({ error: "invalid_client", error_description: "client authentication failed for test-id" }, { status: 401 });
      }
      return Response.json({});
    }) as typeof fetch;
    const err = await searchListings(keys, match({ q: "refused" }), 50, { fetchImpl: refusing, cache: null }).catch((e) => e);
    expect(err).toBeInstanceOf(EbayError);
    expect(err.step).toBe("token");
    expect(err.status).toBe(401);
    expect(err.ebayMessage).toBe("client authentication failed for …");
    expect(describeEbayFailure(err)).toContain("eBay refused the nowfrog keys (token HTTP 401: client authentication failed for …)");
    expect(describeEbayFailure(err)).not.toContain("test-id");

    resetEbayToken();
    const limited = (async (input: RequestInfo | URL) => {
      if (String(input) === TOKEN_URL) return Response.json({ access_token: "tok-2", expires_in: 7200 });
      return Response.json({ errors: [{ errorId: 2001, message: "Too many requests." }] }, { status: 429 });
    }) as typeof fetch;
    const e2 = await searchListings(keys, match({ q: "limited" }), 50, { fetchImpl: limited, cache: null }).catch((e) => e);
    expect(e2.step).toBe("search");
    expect(describeEbayFailure(e2)).toBe("eBay's call limit for today was reached (search HTTP 429: Too many requests.). Try again tomorrow.");
    expect(describeEbayFailure(new TypeError("fetch failed"))).toBe("eBay could not be reached (fetch failed).");
  });

  it("ignores listings without a price", () => {
    expect(parseListings({ itemSummaries: [summary("x", "t", 0)] })).toEqual([]);
    expect(parseListings({})).toEqual([]);
  });
});

describe("eBay routes", () => {
  it("need the app token", async () => {
    expect((await api("GET", "/inventory/ebay-search?q=x", undefined, false)).status).toBe(401);
    expect((await api("PUT", "/inventory/ebay-watch", [], false)).status).toBe(401);
    expect((await api("GET", "/inventory/ebay-watch/results", undefined, false)).status).toBe(401);
  });

  it("say not_configured without the secrets", async () => {
    const r = await api("GET", "/inventory/ebay-search?q=camera");
    expect(r.status).toBe(503);
    expect(await r.json()).toEqual({ error: "not_configured" });
    expect((await api("GET", "/inventory/ebay-estimate?q=camera")).status).toBe(503);
  });

  it("store the full watch list and drop results of matches no longer watched", async () => {
    const old: WatchResult[] = [
      { id: ID1, median: 1, p25: 1, p75: 1, count: 5, currency: "EUR", checkedAt: "2026-12-21T04:00:00Z", sig: "s" },
      { id: ID2, median: 2, p25: 2, p75: 2, count: 5, currency: "EUR", checkedAt: "2026-12-21T04:00:00Z", sig: "s" },
    ];
    await env.BACKUP.put(RESULTS_KEY, JSON.stringify(old));
    const put = await api("PUT", "/inventory/ebay-watch", [
      { id: ID1.toLowerCase(), q: "Leica M6", exclude: ["strap"], condition: "used", min: 300, max: 3000, marketplace: "EBAY_IT", name: "ignored" },
      { id: ID1, q: "duplicate" },
    ]);
    expect(put.status).toBe(200);
    expect(await put.json()).toEqual({ ok: true, count: 1, configured: false });
    const stored = await (await env.BACKUP.get(WATCH_KEY))!.json();
    expect(stored).toEqual([{ id: ID1, q: "Leica M6", exclude: ["strap"], condition: "used", min: 300, max: 3000, marketplace: "EBAY_IT" }]);
    const r = await api("GET", "/inventory/ebay-watch/results");
    const body = (await r.json()) as { results: Record<string, unknown>[] };
    expect(body.results.map((x) => x.id)).toEqual([ID1]);
    expect(body.results[0].sig).toBeUndefined();
    // the same list again is a no-op
    expect((await api("PUT", "/inventory/ebay-watch", [{ id: ID1, q: "Leica M6", exclude: ["strap"], condition: "used", min: 300, max: 3000 }])).status).toBe(200);
  });

  it("refuse a malformed watch list", async () => {
    expect((await api("PUT", "/inventory/ebay-watch", { id: ID1 })).status).toBe(400);
    expect((await api("PUT", "/inventory/ebay-watch", [{ id: "not-a-uuid", q: "x" }])).status).toBe(400);
    expect(parseWatchList(Array.from({ length: 301 }, () => ({ id: ID1, q: "x" })))).toBeNull();
  });
});

describe("weekly eBay re-pricing", () => {
  const now = Date.UTC(2026, 11, 28, 4, 0, 0);
  const items = [
    summary("1", "Leica M6 body", 2000), summary("2", "Leica M6 nera", 2100), summary("3", "Leica M6 silver", 2200),
    summary("4", "Leica M6 strap", 2050), summary("5", "Leica M6", 9000), summary("6", "Leica M6 classic", 2150),
    summary("7", "Leica M6 vintage", 1950),
  ];

  it("does nothing without the secrets", async () => {
    expect(await runEbayWatch(env, { cache: null })).toEqual({ checked: 0, skipped: 0, failed: 0, configured: false });
  });

  it("refreshes due matches, applies excludes and IQR, and skips recent ones", async () => {
    await env.BACKUP.put(WATCH_KEY, JSON.stringify([
      { id: ID1, q: "Leica M6", exclude: ["strap"], condition: "used", marketplace: "EBAY_IT" },
      { id: ID2, q: "Leica M6", exclude: [], condition: "any", marketplace: "EBAY_IT", min: 100, max: 2100 },
    ]));
    const calls: { url: string; headers: Headers }[] = [];
    const r = await runEbayWatch(keys, { fetchImpl: fakeEbay(items, calls), cache: null, now });
    expect(r).toEqual({ checked: 2, skipped: 0, failed: 0, configured: true });
    let results = await readResults(env.BACKUP);
    const one = results.find((x) => x.id === ID1)!;
    // strap excluded; 9000 is an IQR outlier: 1950, 2000, 2100, 2150, 2200 remain
    expect(one).toMatchObject({ median: 2100, count: 5, currency: "EUR", checkedAt: isoSeconds(now) });
    expect(isoSeconds(now)).toBe("2026-12-28T04:00:00Z");
    const two = results.find((x) => x.id === ID2)!;
    expect(two).toMatchObject({ count: 4, median: 2025 });
    expect(calls.map((c) => new URL(c.url).searchParams.get("filter"))).toContain("buyingOptions:{FIXED_PRICE},conditions:{USED}");

    // Two days later: both are inside the six-day window, nothing is searched.
    const again: { url: string; headers: Headers }[] = [];
    const r2 = await runEbayWatch(keys, { fetchImpl: fakeEbay(items, again), cache: null, now: now + 2 * 86_400_000 });
    expect(r2).toMatchObject({ checked: 0, skipped: 2 });
    expect(again.length).toBe(0);

    // A changed match is searched again at once.
    await env.BACKUP.put(WATCH_KEY, JSON.stringify([{ id: ID1, q: "Leica M6", exclude: ["strap", "vintage"], condition: "used", marketplace: "EBAY_IT" }]));
    const r3 = await runEbayWatch(keys, { fetchImpl: fakeEbay(items), cache: null, now: now + 2 * 86_400_000 });
    expect(r3).toMatchObject({ checked: 1, skipped: 0 });
    results = await readResults(env.BACKUP);
    expect(results.map((x) => x.id)).toEqual([ID1]);
    expect(results[0].count).toBe(4);
  });

  it("keeps the previous reading when eBay fails", async () => {
    await env.BACKUP.put(WATCH_KEY, JSON.stringify([{ id: ID1, q: "Leica M6", exclude: [], condition: "any", marketplace: "EBAY_IT" }]));
    const prev: WatchResult = { id: ID1, median: 1000, p25: 900, p75: 1100, count: 8, currency: "EUR", checkedAt: "2026-12-01T04:00:00Z", sig: "old" };
    await env.BACKUP.put(RESULTS_KEY, JSON.stringify([prev]));
    const failing = (async (input: RequestInfo | URL) => String(input) === TOKEN_URL
      ? Response.json({ access_token: "t", expires_in: 7200 })
      : new Response("busy", { status: 500 })) as typeof fetch;
    const r = await runEbayWatch(keys, { fetchImpl: failing, cache: null, now });
    expect(r).toMatchObject({ checked: 0, failed: 1 });
    expect(await readResults(env.BACKUP)).toEqual([prev]);
  });
});
