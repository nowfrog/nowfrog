import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import {
  cleanConfig, cleanPhoneReading, mergePapers, normalizeHandle, presence, mergeReadings, parseCount, parseInstagramEmbed, parseInstagramHTML, parseInstagramJSON, parseLinkedInHTML,
  parseScholarHTML, parseScholarPapers, parseScopusJSON, parseScopusSearch, parseTikTokHTML, parseYouTubeHTML, parseYouTubeJSON, profileId,
  runPresence, takeSnapshot, takeSnapshotWithPapers, type PapersRecord, type Snapshot,
} from "../src/presence";
import { SCHOLAR_PAGE, SCHOLAR_PAGE_EMPTY, SCHOLAR_PAGE_MORE, SCOPUS_SEARCH, SCOPUS_SEARCH_EMPTY } from "./fixtures/papers";
import { token } from "./helpers";

async function call(method: string, path: string, body?: unknown) {
  const headers: Record<string, string> = { Authorization: `Bearer ${await token()}` };
  if (body !== undefined) headers["Content-Type"] = "application/json";
  return SELF.fetch(`https://w${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
}

describe("presence parsers", () => {
  it("reads counts written by people", () => {
    expect(parseCount("1,234")).toBe(1234);
    expect(parseCount("1.2K")).toBe(1200);
    expect(parseCount("3,4M")).toBe(3_400_000);
    expect(parseCount("12k")).toBe(12000);
    expect(parseCount("1 234")).toBe(1234);
    expect(parseCount("500+")).toBe(500);
    expect(parseCount("abc")).toBeUndefined();
  });

  it("reads YouTube channel statistics", () => {
    const json = { items: [{ statistics: { viewCount: "98765", subscriberCount: "1234", hiddenSubscriberCount: false, videoCount: "56" } }] };
    expect(parseYouTubeJSON(json)).toEqual({ subscribers: 1234, views: 98765, videos: 56 });
    expect(parseYouTubeJSON({ items: [{ statistics: { viewCount: "5", hiddenSubscriberCount: true, videoCount: "1" } }] }))
      .toEqual({ views: 5, videos: 1 });
    expect(() => parseYouTubeJSON({ items: [] })).toThrow(/not found/i);
  });

  it("reads the YouTube channel page header without an API key, not the featured channels' counts", () => {
    const featured = `{"gridChannelRenderer":{"subscriberCountText":{"simpleText":"40 subscribers"}}}`;
    const header = `{"pageHeaderViewModel":{"title":{"dynamicTextViewModel":{"text":{"content":"me"}}},"metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"@me"}}]},{"metadataParts":[{"text":{"content":"1.2K subscribers"}},{"text":{"content":"54 videos","styleRuns":[]}}]}]}}}}`;
    const settings = `{"pageHeaderViewModel":"style"}${" ".repeat(9_000)}`;
    const html = `<script>var cfg = ${settings}; var ytInitialData = {"x":${featured},"header":${header}};</script>`;
    expect(parseYouTubeHTML(html)).toEqual({ subscribers: 1200, videos: 54 });
    expect(parseYouTubeHTML(`"pageHeaderViewModel":{"metadataParts":[{"text":{"content":"1 subscriber"}},{"text":{"content":"1 video"}}]}`))
      .toEqual({ subscribers: 1, videos: 1 });
    // The other page variant: one metadata part with icons, the numbers only in its accessibility label.
    expect(parseYouTubeHTML(`"pageHeaderViewModel":{"text":{"content":"20254","attachmentRuns":[]},"accessibilityLabel":"202 subscribers, 54 videos"}`))
      .toEqual({ subscribers: 202, videos: 54 });
    expect(() => parseYouTubeHTML(`<form action="https://consent.youtube.com/save">Before you continue</form>`)).toThrow(/consent/i);
    expect(() => parseYouTubeHTML(featured)).toThrow(/header/i);
  });

  it("reads Scopus author metrics in either response shape", () => {
    const item = { coredata: { "document-count": "42", "cited-by-count": "300", "citation-count": "512" }, "h-index": "11", "coauthor-count": "80" };
    expect(parseScopusJSON({ "author-retrieval-response": [item] }))
      .toEqual({ documents: 42, citations: 512, citedBy: 300, hIndex: 11, coauthors: 80 });
    expect(parseScopusJSON({ "author-retrieval-response": item })).toEqual({ documents: 42, citations: 512, citedBy: 300, hIndex: 11, coauthors: 80 });
    expect(() => parseScopusJSON({ "service-error": {} })).toThrow();
  });

  it("reads the Google Scholar citation table", () => {
    const html = `<table id="gsc_rsb_st"><tr><td class="gsc_rsb_sc1">Citations</td><td class="gsc_rsb_std">1520</td><td class="gsc_rsb_std">900</td></tr>
      <tr><td>h-index</td><td class="gsc_rsb_std">18</td><td class="gsc_rsb_std">14</td></tr>
      <tr><td>i10-index</td><td class="gsc_rsb_std">25</td><td class="gsc_rsb_std">20</td></tr></table>`;
    expect(parseScholarHTML(html)).toEqual({ citations: 1520, citations5y: 900, hIndex: 18, hIndex5y: 14, i10Index: 25, i10Index5y: 20 });
    expect(() => parseScholarHTML("<html>Please show you're not a robot gs_captcha</html>")).toThrow(/captcha/i);
    expect(() => parseScholarHTML("<html>changed</html>")).toThrow(/layout/i);
  });

  it("takes the profile id out of a pasted link", () => {
    expect(profileId("citations?user=12_cGREAAAAJ&hl=it&oi=ao", "user")).toBe("12_cGREAAAAJ");
    expect(profileId("https://scholar.google.com/citations?user=AbC-1_xyzAAAJ&hl=en", "user")).toBe("AbC-1_xyzAAAJ");
    expect(profileId(" 12_cGREAAAAJ ", "user")).toBe("12_cGREAAAAJ");
    expect(profileId("citations?user=sss_Ss9AAAAJ&hl=it", "user")).toBe("sss_Ss9AAAAJ");
    expect(profileId("https://www.scopus.com/authid/detail.uri?authorId=61032360100", "authorId")).toBe("61032360100");
    expect(profileId("61032360100", "authorId")).toBe("61032360100");
  });

  it("reads a Scholar profile that has no citations yet (Google omits the table)", () => {
    const row = `<tr class="gsc_a_tr"><td class="gsc_a_t"><a>Paper</a></td><td class="gsc_a_c"><a class="gsc_a_ac gs_ibl"></a></td></tr>`;
    const html = `<div id="gsc_prf_in">A. Researcher</div><table id="gsc_a_t"><tbody>${row}${row}${row}${row}</tbody></table>`;
    expect(parseScholarHTML(html)).toEqual({ citations: 0, hIndex: 0, i10Index: 0, publications: 4 });
    // Google's "There are no articles in this profile." placeholder row is not a paper.
    expect(parseScholarHTML(SCHOLAR_PAGE_EMPTY)).toEqual({ citations: 0, hIndex: 0, i10Index: 0, publications: 0 });
  });

  it("reads Instagram from the JSON endpoint and from the page description", () => {
    const json = { data: { user: { edge_followed_by: { count: 1500 }, edge_follow: { count: 300 }, edge_owner_to_timeline_media: { count: 77 } } } };
    expect(parseInstagramJSON(json)).toEqual({ followers: 1500, following: 300, posts: 77 });
    const html = `<meta property="og:description" content="1,234 Followers, 567 Following, 89 Posts - See Instagram photos and videos from X (@x)" />`;
    expect(parseInstagramHTML(html)).toEqual({ followers: 1234, following: 567, posts: 89 });
    expect(parseInstagramHTML(`<meta content="12.5K Followers, 10 Following, 1,001 Posts - See">`)).toEqual({ followers: 12500, following: 10, posts: 1001 });
    expect(() => parseInstagramHTML("<html>login</html>")).toThrow();
  });

  it("reads Instagram followers and posts from the profile embed page", () => {
    // As served on 2026-12-09: JSON escaped inside a script string.
    const html = String.raw`<script>s.handle(\"{\\\"user\\\":{\\\"followers_count\\\":601,\\\"posts_count\\\":0,\\\"has_public_story\\\":false}}\")</script>`;
    expect(parseInstagramEmbed(html)).toEqual({ followers: 601, posts: 0 });
    expect(parseInstagramEmbed(`{"followers_count":12500,"posts_count":3}`)).toEqual({ followers: 12500, posts: 3 });
    expect(() => parseInstagramEmbed("<html>Instagram</html>")).toThrow(/not found/i);
  });

  it("reads TikTok stats from the rehydration data, falling back to the raw page", () => {
    const data = { __DEFAULT_SCOPE__: { "webapp.user-detail": { userInfo: { stats: { followerCount: 4200, followingCount: 12, heartCount: 99000, videoCount: 31 } } } } };
    const html = `<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">${JSON.stringify(data)}</script>`;
    expect(parseTikTokHTML(html)).toEqual({ followers: 4200, following: 12, likes: 99000, videos: 31 });
    expect(parseTikTokHTML(`x "followerCount":10,"followingCount":2,"heartCount":3,"videoCount":4 y`))
      .toEqual({ followers: 10, following: 2, likes: 3, videos: 4 });
    expect(() => parseTikTokHTML("<html></html>")).toThrow();
  });

  it("reads LinkedIn followers and connections when the public page shows them", () => {
    expect(parseLinkedInHTML(`<meta name="description" content="Researcher · 2,345 followers · 500+ connections on LinkedIn.">`))
      .toEqual({ followers: 2345, connections: 500 });
    expect(() => parseLinkedInHTML("<html>authwall</html>")).toThrow();
  });
});

describe("presence snapshot", () => {
  const now = new Date("2026-12-08T05:00:00Z");

  it("records every platform, unavailable ones included, without failing the snapshot", async () => {
    const fetcher = async (input: RequestInfo | URL): Promise<Response> => {
      const url = String(input);
      if (url.includes("googleapis.com")) {
        return Response.json({ items: [{ statistics: { viewCount: "10", subscriberCount: "2", videoCount: "1" } }] });
      }
      if (url.includes("scholar.google")) return new Response("blocked", { status: 429 });
      if (url.includes("tiktok")) throw new Error("network down");
      return new Response("<html></html>");
    };
    const snap = await takeSnapshot(
      { youtube: "@me", scholar: "abc", tiktok: "me", instagram: "me" },
      { YOUTUBE_API_KEY: "k" }, fetcher, now);
    expect(snap.date).toBe("2026-12-08");
    expect(snap.takenAt).toBe(now.toISOString());
    const by = Object.fromEntries(snap.readings.map((r) => [r.platform, r]));
    expect(by.youtube).toMatchObject({ status: "ok", metrics: { subscribers: 2, views: 10, videos: 1 } });
    expect(by.scholar.status).toBe("unavailable");
    expect(by.scholar.error).toMatch(/429/);
    expect(by.tiktok).toMatchObject({ status: "unavailable", error: expect.stringContaining("network down") });
    expect(by.instagram.status).toBe("unavailable");
    expect(by.scopus.status).toBe("skipped");
    expect(by.linkedin.status).toBe("skipped");
    expect(snap.readings.map((r) => r.platform)).toEqual(["youtube", "scopus", "linkedin", "tiktok", "instagram", "scholar"]);
  });

  it("says when an official API key is missing", async () => {
    const snap = await takeSnapshot({ youtube: "UCxxxxxxxxxxxxxxxxxxxxxx", scopus: "123" }, {}, async () => new Response(""), now);
    const by = Object.fromEntries(snap.readings.map((r) => [r.platform, r]));
    expect(by.youtube).toMatchObject({ status: "unavailable", error: expect.stringMatching(/YOUTUBE_API_KEY/) });
    expect(by.scopus).toMatchObject({ status: "unavailable", error: expect.stringMatching(/SCOPUS_API_KEY/) });
  });

  it("without a YouTube key reads the public channel page instead", async () => {
    const urls: string[] = [];
    const fetcher = async (input: RequestInfo | URL): Promise<Response> => {
      urls.push(String(input));
      return new Response(`"pageHeaderViewModel":{"metadataParts":[{"text":{"content":"202 subscribers"}},{"text":{"content":"54 videos"}}]}`);
    };
    const snap = await takeSnapshot({ youtube: "@me" }, {}, fetcher, now);
    expect(snap.readings.find((r) => r.platform === "youtube")).toMatchObject({ status: "ok", metrics: { subscribers: 202, videos: 54 } });
    expect(urls).toEqual(["https://www.youtube.com/@me"]);
    const byId = await takeSnapshot({ youtube: "UCIUM8sfUe-Cf8h2fLnaUvAw" }, {}, fetcher, now);
    expect(byId.readings[0].status).toBe("ok");
    expect(urls.at(-1)).toBe("https://www.youtube.com/channel/UCIUM8sfUe-Cf8h2fLnaUvAw");
  });

  it("reads Instagram from the profile embed, which Cloudflare's addresses still get", async () => {
    const seen: string[] = [];
    const fetcher = async (input: RequestInfo | URL): Promise<Response> => {
      seen.push(String(input));
      return new Response(`<script>{"followers_count":601,"posts_count":0}</script>`);
    };
    const snap = await takeSnapshot({ instagram: "@me" }, {}, fetcher, now);
    expect(snap.readings.find((r) => r.platform === "instagram")).toMatchObject({ status: "ok", metrics: { followers: 601, posts: 0 } });
    expect(seen).toEqual(["https://www.instagram.com/me/embed/"]);
  });

  it("falls back to the link-preview profile page, which a browser user agent no longer gets", async () => {
    const fetcher = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
      const url = String(input);
      const ua = new Headers(init?.headers).get("User-Agent") ?? "";
      if (url.endsWith("/embed/")) return new Response("<html>changed</html>");
      // A browser gets the app shell without counts; a link-preview crawler gets the og:description.
      if (!/facebookexternalhit/.test(ua)) return new Response("<html><title>Instagram</title></html>");
      return new Response(`<meta property="og:description" content="601 Followers, 477 Following, 0 Posts - See Instagram photos" />`);
    };
    const snap = await takeSnapshot({ instagram: "@me" }, {}, fetcher, now);
    expect(snap.readings.find((r) => r.platform === "instagram")).toMatchObject({ status: "ok", metrics: { followers: 601, following: 477, posts: 0 } });
  });

  it("an Instagram failure gives the reason of every way it tried", async () => {
    const fetcher = async (input: RequestInfo | URL): Promise<Response> =>
      String(input).endsWith("/embed/") ? new Response("<html>x</html>") : new Response("", { status: 429 });
    const snap = await takeSnapshot({ instagram: "me" }, {}, fetcher, now);
    const ig = snap.readings.find((r) => r.platform === "instagram")!;
    expect(ig.status).toBe("unavailable");
    expect(ig.error).toMatch(/Embed: .*not found/);
    expect(ig.error).toMatch(/Profile page: HTTP 429/);
  });

  it("a later run the same day keeps good readings that the new run could not get", () => {
    const old: Snapshot = { date: "2026-12-08", takenAt: "2026-12-08T05:00:00.000Z", readings: [
      { platform: "youtube", status: "ok", metrics: { subscribers: 5 } },
      { platform: "scholar", status: "ok", metrics: { citations: 9 } },
    ] };
    const fresh: Snapshot = { date: "2026-12-08", takenAt: "2026-12-08T09:00:00.000Z", readings: [
      { platform: "youtube", status: "ok", metrics: { subscribers: 6 } },
      { platform: "scholar", status: "unavailable", metrics: {}, error: "HTTP 429" },
    ] };
    const merged = mergeReadings(old, fresh);
    expect(merged.takenAt).toBe(fresh.takenAt);
    expect(merged.readings).toEqual([
      { platform: "youtube", status: "ok", metrics: { subscribers: 6 } },
      { platform: "scholar", status: "ok", metrics: { citations: 9 } },
    ]);
  });
});

describe("presence routes", () => {
  it("needs a login", async () => {
    expect((await SELF.fetch("https://w/presence/snapshots")).status).toBe(401);
  });

  it("stores the handles, trimming and dropping empty and unknown ones", async () => {
    const put = await call("PUT", "/presence/config", { youtube: " @me ", tiktok: "", nope: "x", scholar: "abc" });
    expect(put.status).toBe(200);
    expect(await put.json()).toEqual({ youtube: "@me", scholar: "abc" });
    expect(await (await call("GET", "/presence/config")).json()).toEqual({ youtube: "@me", scholar: "abc" });
    expect((await call("PUT", "/presence/config", { youtube: 5 })).status).toBe(400);
    expect((await call("PUT", "/presence/config", ["x"])).status).toBe(400);
  });

  it("lists stored snapshots oldest first, from a date", async () => {
    for (const d of ["2026-11-01", "2026-12-01", "2026-12-02"]) {
      await env.BACKUP.put(`presence/snapshots/${d}.json`, JSON.stringify({ date: d, takenAt: `${d}T05:00:00.000Z`, readings: [] }));
    }
    const all = (await (await call("GET", "/presence/snapshots")).json()) as Snapshot[];
    expect(all.map((s) => s.date)).toEqual(["2026-11-01", "2026-12-01", "2026-12-02"]);
    const since = (await (await call("GET", "/presence/snapshots?since=2026-12-01")).json()) as Snapshot[];
    expect(since.map((s) => s.date)).toEqual(["2026-12-01", "2026-12-02"]);
    expect((await call("GET", "/presence/snapshots?since=yesterday")).status).toBe(400);
  });

  it("takes a snapshot on request and stores it under today's date", async () => {
    await call("PUT", "/presence/config", {});
    const r = await call("POST", "/presence/snapshot");
    expect(r.status).toBe(200);
    const snap = (await r.json()) as Snapshot;
    expect(snap.readings.every((x) => x.status === "skipped")).toBe(true);
    expect(await env.BACKUP.head(`presence/snapshots/${snap.date}.json`)).not.toBeNull();
  });
});

describe("presence pages, hostile bodies", () => {
  it("an endless page is cut off and recorded as unavailable", async () => {
    let cancelled = false;
    const endless = () => new ReadableStream<Uint8Array>({
      pull(c) { c.enqueue(new TextEncoder().encode("x".repeat(64 * 1024))); },
      cancel() { cancelled = true; },
    });
    const snap = await takeSnapshot({ tiktok: "me" }, {}, async () => new Response(endless()), new Date("2026-12-08T05:00:00Z"));
    const tiktok = snap.readings.find((r) => r.platform === "tiktok")!;
    expect(tiktok.status).toBe("unavailable");
    expect(tiktok.error).toMatch(/too large/i);
    expect(cancelled).toBe(true);
  });
});

describe("presence papers parsers", () => {
  it("reads the Scholar publications table: title, authors, venue, year, cited by, link", () => {
    const list = parseScholarPapers(SCHOLAR_PAGE);
    expect(list.complete).toBe(true);
    expect(list.total).toBe(3);
    expect(list.papers[0]).toEqual({
      title: `Urban heat islands & mobility: a "case" study`,
      authors: "A Rossi, B Bianchi, C Verdi",
      venue: "Journal of Urban Studies 12 (3), 45-60",
      year: 2021,
      citations: 31,
      url: "https://scholar.google.com/citations?view_op=view_citation&hl=en&user=TEST_ID00AAJ&pagesize=100&citation_for_view=TEST_ID00AAJ:x2021C",
    });
    expect(list.papers[1]).toMatchObject({ title: "Planning small towns in Sicily", venue: "Proceedings of the Planning Conference, 101-110", year: 2019, citations: 26 });
    // No venue, year or citations: those keys are left out, not zero.
    expect(list.papers[2]).toEqual({
      title: "Notes on demography",
      authors: "A Rossi, D Neri, E Gialli, F Blu, G Rosa, H Viola, ...",
      url: "https://scholar.google.com/citations?view_op=view_citation&hl=en&user=TEST_ID00AAJ&pagesize=100&citation_for_view=TEST_ID00AAJ:xC",
    });
    expect(parseScholarPapers(SCHOLAR_PAGE_MORE).complete).toBe(false);
    expect(parseScholarPapers(SCHOLAR_PAGE_EMPTY)).toEqual({ total: 0, complete: true, papers: [] });
  });

  it("counts the Scholar papers next to the citation table", () => {
    expect(parseScholarHTML(SCHOLAR_PAGE)).toEqual({ citations: 57, citations5y: 40, hIndex: 4, hIndex5y: 3, i10Index: 2, i10Index5y: 1, publications: 3 });
  });

  it("reads the Scopus search results as papers", () => {
    const list = parseScopusSearch(SCOPUS_SEARCH);
    expect(list.total).toBe(2);
    expect(list.complete).toBe(true);
    expect(list.papers[0]).toEqual({ title: "Urban heat islands", authors: "Rossi A.", venue: "Journal of Urban Studies", year: 2021, citations: 30,
      doi: "10.1000/xyz.2021.1", url: "https://www.scopus.com/record/1" });
    expect(list.papers[1]).toEqual({ title: "Planning small towns", authors: "Rossi A.", venue: "Planning Conference", year: 2019, citations: 20 });
    expect(parseScopusSearch(SCOPUS_SEARCH_EMPTY)).toEqual({ total: 0, complete: true, papers: [] });
  });
});

describe("presence papers in the snapshot", () => {
  const now = new Date("2026-12-09T05:00:00Z");

  it("reads Scholar's first 100 papers with the snapshot", async () => {
    const urls: string[] = [];
    const { snapshot, papers } = await takeSnapshotWithPapers({ scholar: "TEST_ID00AAJ" }, {}, async (input) => {
      urls.push(String(input));
      return new Response(SCHOLAR_PAGE);
    }, now);
    expect(snapshot.readings.find((r) => r.platform === "scholar")).toMatchObject({ status: "ok", metrics: { citations: 57, publications: 3 } });
    expect(urls).toEqual(["https://scholar.google.com/citations?user=TEST_ID00AAJ&hl=en&cstart=0&pagesize=100"]);
    expect(papers).toEqual([{ platform: "scholar", handle: "TEST_ID00AAJ", takenAt: now.toISOString(), total: 3, complete: true,
      papers: parseScholarPapers(SCHOLAR_PAGE).papers }]);
  });

  it("reads the Scopus papers when the Worker's Scopus key works", async () => {
    const urls: string[] = [];
    const fetcher = async (input: RequestInfo | URL): Promise<Response> => {
      const u = String(input);
      urls.push(u);
      if (u.includes("/content/author/")) return Response.json({ "author-retrieval-response": [{ coredata: { "document-count": "2", "citation-count": "50" }, "h-index": "2" }] });
      return Response.json(SCOPUS_SEARCH);
    };
    const { papers } = await takeSnapshotWithPapers({ scopus: "61032360100" }, { SCOPUS_API_KEY: "k" }, fetcher, now);
    expect(urls.find((u) => u.includes("/content/search/scopus"))).toContain("query=AU-ID(61032360100)");
    expect(papers).toHaveLength(1);
    expect(papers[0]).toMatchObject({ platform: "scopus", total: 2 });
  });

  it("explains a Scopus 401 from the server's address", async () => {
    const snap = await takeSnapshot({ scopus: "61032360100" }, { SCOPUS_API_KEY: "k" }, async () => new Response("", { status: 401 }), now);
    expect(snap.readings.find((r) => r.platform === "scopus")).toMatchObject({ status: "unavailable", error: expect.stringMatching(/^HTTP 401: .*university network/) });
  });

  it("keeps a list while its source fails, drops it when the profile changes or goes", () => {
    const list = (platform: "scholar" | "scopus", handle: string, title: string) =>
      ({ platform, handle, takenAt: "2026-12-08T05:00:00.000Z", total: 1, complete: true, papers: [{ title }] });
    const old: PapersRecord = { updatedAt: "2026-12-08T05:00:00.000Z", lists: [list("scopus", "1", "old scopus"), list("scholar", "S1", "old scholar")] };
    // Scopus failed today (no new list), Scholar read again.
    const kept = mergePapers(old, [list("scholar", "S1", "new scholar")], { scholar: "S1", scopus: "1" }, now);
    expect(kept.updatedAt).toBe(now.toISOString());
    expect(kept.lists.map((l) => `${l.platform}:${l.papers[0].title}`)).toEqual(["scopus:old scopus", "scholar:new scholar"]);
    // Scholar profile changed, Scopus removed.
    expect(mergePapers(old, [], { scholar: "S2" }, now).lists).toEqual([]);
    expect(mergePapers(null, [list("scholar", "S1", "x")], { scholar: "S1" }, now).lists).toHaveLength(1);
  });
});

describe("presence readings posted by the app", () => {
  const good = {
    handle: "61032360100",
    metrics: { citations: 50, hIndex: 3, documents: 2, followers: 7 },
    papers: { total: 2, complete: true, papers: [{ title: "Urban heat islands", authors: "Rossi A., Bianchi B.", venue: "J", year: 2021, citations: 30,
      doi: "10.1000/x", url: "https://www.scopus.com/record/1", extra: "dropped" }] },
  };

  it("keeps only the platform's known metrics and the known paper fields", () => {
    expect(cleanPhoneReading("scopus", good)).toEqual({
      handle: "61032360100",
      metrics: { citations: 50, hIndex: 3, documents: 2 },
      papers: { total: 2, complete: true, papers: [{ title: "Urban heat islands", authors: "Rossi A., Bianchi B.", venue: "J", year: 2021, citations: 30,
        doi: "10.1000/x", url: "https://www.scopus.com/record/1" }] },
    });
  });

  it("refuses bad readings with the reason", () => {
    expect(() => cleanPhoneReading("instagram", good)).toThrow(/not measured by the app/);
    expect(() => cleanPhoneReading("scopus", { ...good, handle: "" })).toThrow(/handle/);
    expect(() => cleanPhoneReading("scopus", { ...good, metrics: { followers: 1 } })).toThrow(/at least one/);
    expect(() => cleanPhoneReading("scopus", { ...good, metrics: { citations: -1 } })).toThrow(/citations/);
    expect(() => cleanPhoneReading("scopus", { ...good, metrics: { citations: "5" } })).toThrow(/citations/);
    expect(() => cleanPhoneReading("scopus", { ...good, papers: { papers: [{ title: "" }] } })).toThrow(/title/);
    expect(() => cleanPhoneReading("scopus", { ...good, papers: { papers: [{ title: "x", url: "javascript:alert(1)" }] } })).toThrow(/url/);
    expect(() => cleanPhoneReading("scopus", { ...good, papers: { papers: [{ title: "x", year: 20.5 }] } })).toThrow(/year/);
    expect(() => cleanPhoneReading("scopus", { ...good, papers: { papers: Array.from({ length: 2001 }, () => ({ title: "x" })) } })).toThrow(/2000/);
    expect(() => cleanPhoneReading("scopus", { ...good, papers: { papers: [{ title: "x".repeat(1001) }] } })).toThrow(/title/);
  });

  it("stores the phone's Scopus reading as today's value and its papers, and serves them", async () => {
    await env.BACKUP.delete("presence/papers.json");
    const today = new Date().toISOString().slice(0, 10);
    await env.BACKUP.put(`presence/snapshots/${today}.json`, JSON.stringify({ date: today, takenAt: `${today}T00:00:00.000Z`, readings: [
      { platform: "scopus", status: "unavailable", metrics: {}, error: "HTTP 401" },
      { platform: "scholar", status: "ok", metrics: { citations: 9 } }] }));
    const r = await call("POST", "/presence/readings/scopus", good);
    expect(r.status).toBe(200);
    const snap = (await r.json()) as Snapshot;
    expect(snap.date).toBe(today);
    expect(snap.takenAt > `${today}T00:00:00.000Z`).toBe(true);
    expect(snap.readings).toEqual([
      { platform: "scopus", status: "ok", metrics: { citations: 50, hIndex: 3, documents: 2 }, source: "phone" },
      { platform: "scholar", status: "ok", metrics: { citations: 9 } },
    ]);
    const papers = (await (await call("GET", "/presence/papers")).json()) as PapersRecord;
    expect(papers.lists).toHaveLength(1);
    expect(papers.lists[0]).toMatchObject({ platform: "scopus", handle: "61032360100", total: 2, complete: true });
    expect(papers.lists[0].papers[0].title).toBe("Urban heat islands");
  });

  it("the Worker's own 401 later the same day does not replace the phone's reading, nor its papers", async () => {
    await env.BACKUP.delete("presence/papers.json");
    const now = new Date();
    const today = now.toISOString().slice(0, 10);
    await env.BACKUP.delete(`presence/snapshots/${today}.json`);
    await call("PUT", "/presence/config", { scopus: "61032360100" });
    expect((await call("POST", "/presence/readings/scopus", good)).status).toBe(200);
    const later = new Date(now.getTime() + 1000);
    const snap = await runPresence({ BACKUP: env.BACKUP, SCOPUS_API_KEY: "k" }, async () => new Response("", { status: 401 }), later);
    expect(snap.readings.find((r) => r.platform === "scopus")).toEqual(
      { platform: "scopus", status: "ok", metrics: { citations: 50, hIndex: 3, documents: 2 }, source: "phone" });
    const papers = (await (await call("GET", "/presence/papers")).json()) as PapersRecord;
    expect(papers.lists.map((l) => l.platform)).toEqual(["scopus"]);
  });

  it("validates the route", async () => {
    expect((await SELF.fetch("https://w/presence/readings/scopus", { method: "POST", body: "{}" })).status).toBe(401);
    expect((await call("POST", "/presence/readings/youtube", good)).status).toBe(404);
    expect((await call("POST", "/presence/readings/scopus", { handle: "1", metrics: {} })).status).toBe(400);
    const headers = { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" };
    expect((await SELF.fetch("https://w/presence/readings/scopus", { method: "POST", headers, body: "not json" })).status).toBe(400);
    const huge = JSON.stringify({ ...good, pad: "x".repeat(2_100_000) });
    expect((await SELF.fetch("https://w/presence/readings/scopus", { method: "POST", headers, body: huge })).status).toBe(413);
  });
});

describe("presence papers routes", () => {
  it("serves an empty record before any run", async () => {
    await env.BACKUP.delete("presence/papers.json");
    expect(await (await call("GET", "/presence/papers")).json()).toEqual({ updatedAt: null, lists: [] });
  });

  it("drops a stored list when its profile is removed", async () => {
    const record: PapersRecord = { updatedAt: "2026-12-09T05:00:00.000Z", lists: [
      { platform: "scholar", handle: "S1", takenAt: "2026-12-09T05:00:00.000Z", total: 1, complete: true, papers: [{ title: "P" }] }] };
    await env.BACKUP.put("presence/papers.json", JSON.stringify(record));
    expect(await (await call("GET", "/presence/papers")).json()).toEqual(record);
    await call("PUT", "/presence/config", {});
    await call("POST", "/presence/snapshot");
    expect(await (await call("GET", "/presence/papers")).json()).toMatchObject({ lists: [] });
  });
});

describe("TikTok and LinkedIn", () => {
  it("keeps only the profile name of a pasted LinkedIn or TikTok link", () => {
    expect(normalizeHandle("linkedin", "https://www.linkedin.com/in/andrea-morana-167615363?utm_source=share_via&utm_content=profile&utm_medium=member_ios"))
      .toBe("andrea-morana-167615363");
    expect(normalizeHandle("linkedin", "linkedin.com/in/some-one/")).toBe("some-one");
    expect(normalizeHandle("linkedin", "some-one")).toBe("some-one");
    expect(normalizeHandle("tiktok", "https://www.tiktok.com/@nowfrog_?lang=en")).toBe("nowfrog_");
    expect(normalizeHandle("tiktok", "@nowfrog_")).toBe("@nowfrog_");
  });

  it("reads TikTok from the profile embed, which still carries the counts", async () => {
    const urls: string[] = [];
    const embed = `<script>{"user":{"uniqueId":"me","followingCount":14,"followerCount":18,"heartCount":76,"code":200}}</script>`;
    const snap = await takeSnapshot({ tiktok: "@me" }, {}, async (u) => {
      urls.push(String(u));
      return new Response(String(u).includes("/embed/@me") ? embed : "<html></html>");
    }, new Date("2026-12-24T05:00:00Z"));
    expect(urls[0]).toBe("https://www.tiktok.com/embed/@me");
    expect(snap.readings.find((r) => r.platform === "tiktok")).toMatchObject({ status: "ok", metrics: { followers: 18, following: 14, likes: 76 } });
  });

  it("accepts LinkedIn followers and connections read by the phone, and nothing else", () => {
    expect(cleanPhoneReading("linkedin", { handle: "some-one", metrics: { followers: 1234, connections: 500, citations: 3 } }))
      .toEqual({ handle: "some-one", metrics: { followers: 1234, connections: 500 } });
    expect(() => cleanPhoneReading("linkedin", { handle: "some-one", metrics: { citations: 3 } })).toThrow(/followers, connections/);
    expect(() => cleanPhoneReading("tiktok", { handle: "me", metrics: { followers: 1 } })).toThrow(/not measured by the app/);
  });

  it("stores the phone's LinkedIn reading, and the Worker's block later the same day keeps it", async () => {
    const now = new Date();
    const today = now.toISOString().slice(0, 10);
    await env.BACKUP.delete(`presence/snapshots/${today}.json`);
    await call("PUT", "/presence/config", { linkedin: "https://www.linkedin.com/in/some-one?utm_source=share" });
    const r = await call("POST", "/presence/readings/linkedin", { handle: "some-one", metrics: { followers: 1234, connections: 500 } });
    expect(r.status).toBe(200);
    const phone = { platform: "linkedin", status: "ok", metrics: { followers: 1234, connections: 500 }, source: "phone" };
    expect(((await r.json()) as Snapshot).readings).toContainEqual(phone);
    const later = new Date(now.getTime() + 1000);
    const snap = await runPresence({ BACKUP: env.BACKUP }, async () => ({ status: 999, ok: false }) as Response, later);
    expect(snap.readings.find((x) => x.platform === "linkedin")).toEqual(phone);
  });

  it("says plainly when LinkedIn refuses the request", async () => {
    const snap = await takeSnapshot({ linkedin: "me" }, {}, async () => ({ status: 999, ok: false }) as Response, new Date("2026-12-24T05:00:00Z"));
    expect(snap.readings.find((r) => r.platform === "linkedin")!.error).toMatch(/LinkedIn blocks/);
  });
});

describe("Scholar handles", () => {
  it("keeps only the bare id of a pasted Scholar or Scopus link, other platforms as typed", () => {
    expect(normalizeHandle("scholar", "citations?user=12_cGREAAAAJ&hl=it&oi=ao")).toBe("12_cGREAAAAJ");
    expect(normalizeHandle("scholar", "https://scholar.google.com/citations?hl=en&user=AbC-1_xyzAAAJ")).toBe("AbC-1_xyzAAAJ");
    expect(normalizeHandle("scholar", " 12_cGREAAAAJ ")).toBe("12_cGREAAAAJ");
    expect(normalizeHandle("scopus", "https://www.scopus.com/authid/detail.uri?authorId=61032360100")).toBe("61032360100");
    expect(normalizeHandle("instagram", "@me?x=1")).toBe("@me?x=1");
    expect(cleanConfig({ scholar: "citations?user=12_cGREAAAAJ&hl=it&oi=ao", youtube: "@me" })).toEqual({ scholar: "12_cGREAAAAJ", youtube: "@me" });
  });

  it("the config route saves the bare id and an old stored link is read as the bare id", async () => {
    await env.BACKUP.put("presence/config.json", JSON.stringify({ scholar: "citations?user=12_cGREAAAAJ&hl=it&oi=ao" }));
    expect(await (await call("GET", "/presence/config")).json()).toEqual({ scholar: "12_cGREAAAAJ" });
    const put = await call("PUT", "/presence/config", { scholar: "https://scholar.google.com/citations?user=12_cGREAAAAJ&hl=it" });
    expect(await put.json()).toEqual({ scholar: "12_cGREAAAAJ" });
    expect(await (await env.BACKUP.get("presence/config.json"))!.json()).toEqual({ scholar: "12_cGREAAAAJ" });
  });

  it("a papers list stored under the pasted link still belongs to the bare id", async () => {
    const list = { platform: "scholar" as const, handle: "citations?user=S1&hl=it", takenAt: "2026-12-08T05:00:00.000Z", total: 1, complete: true,
      papers: [{ title: "old" }] };
    const merged = mergePapers({ updatedAt: null, lists: [list] }, [], { scholar: "S1" }, new Date("2026-12-09T05:00:00Z"));
    expect(merged.lists).toEqual([{ ...list, handle: "S1" }]);
    await env.BACKUP.put("presence/papers.json", JSON.stringify({ updatedAt: null, lists: [list] }));
    expect(((await (await call("GET", "/presence/papers")).json()) as PapersRecord).lists[0].handle).toBe("S1");
  });
});

describe("Scholar measured on the phone", () => {
  const today = () => new Date().toISOString().slice(0, 10);
  const postHTML = async (html: string, query = "?user=TEST_ID00AAJ") =>
    SELF.fetch(`https://w/presence/readings/scholar${query}`, {
      method: "POST", headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "text/html; charset=utf-8" }, body: html });
  const reset = async () => {
    await env.BACKUP.delete("presence/papers.json");
    await env.BACKUP.delete(`presence/snapshots/${today()}.json`);
    await env.BACKUP.put("presence/config.json", JSON.stringify({ scholar: "citations?user=TEST_ID00AAJ&hl=it&oi=ao" }));
  };
  const phoneMetrics = { citations: 57, citations5y: 40, hIndex: 4, hIndex5y: 3, i10Index: 2, i10Index5y: 1, publications: 3 };

  it("parses the page the phone fetched and stores today's reading and the papers as the Worker would", async () => {
    await reset();
    await env.BACKUP.put(`presence/snapshots/${today()}.json`, JSON.stringify({ date: today(), takenAt: `${today()}T00:00:00.000Z`, readings: [
      { platform: "youtube", status: "ok", metrics: { subscribers: 5 } },
      { platform: "scholar", status: "unavailable", metrics: {}, error: "HTTP 403" }] }));
    const r = await postHTML(SCHOLAR_PAGE);
    expect(r.status).toBe(200);
    const snap = (await r.json()) as Snapshot;
    expect(snap.date).toBe(today());
    expect(snap.readings).toEqual([
      { platform: "youtube", status: "ok", metrics: { subscribers: 5 } },
      { platform: "scholar", status: "ok", metrics: phoneMetrics, source: "phone" },
    ]);
    const papers = (await (await call("GET", "/presence/papers")).json()) as PapersRecord;
    expect(papers.lists).toHaveLength(1);
    expect(papers.lists[0]).toMatchObject({ platform: "scholar", handle: "TEST_ID00AAJ", total: 3, complete: true });
    expect(papers.lists[0].papers).toEqual(parseScholarPapers(SCHOLAR_PAGE).papers);
  });

  it("takes the profile from the stored config when the app does not name it", async () => {
    await reset();
    const r = await postHTML(SCHOLAR_PAGE, "");
    expect(r.status).toBe(200);
    const papers = (await (await call("GET", "/presence/papers")).json()) as PapersRecord;
    expect(papers.lists[0].handle).toBe("TEST_ID00AAJ");
  });

  it("the Worker's own 403 later the same day keeps the phone's reading and papers", async () => {
    await reset();
    expect((await postHTML(SCHOLAR_PAGE)).status).toBe(200);
    const later = new Date(Date.now() + 1000);
    const snap = await runPresence({ BACKUP: env.BACKUP }, async () => new Response("Forbidden", { status: 403 }), later);
    expect(snap.readings.find((r) => r.platform === "scholar")).toEqual({ platform: "scholar", status: "ok", metrics: phoneMetrics, source: "phone" });
    const papers = (await (await call("GET", "/presence/papers")).json()) as PapersRecord;
    expect(papers.lists.map((l) => `${l.platform}:${l.handle}:${l.papers.length}`)).toEqual(["scholar:TEST_ID00AAJ:3"]);
  });

  it("explains the Worker's 403: Google blocks the server, the iPhone reads Scholar", async () => {
    const snap = await takeSnapshot({ scholar: "TEST_ID00AAJ" }, {}, async () => new Response("", { status: 403 }));
    expect(snap.readings.find((r) => r.platform === "scholar")).toMatchObject(
      { status: "unavailable", error: expect.stringMatching(/^HTTP 403: .*iPhone/) });
  });

  it("a captcha page is refused with its own code and changes nothing", async () => {
    await reset();
    expect((await postHTML(SCHOLAR_PAGE)).status).toBe(200);
    const before = await (await env.BACKUP.get(`presence/snapshots/${today()}.json`))!.text();
    const r = await postHTML(`<html><form id="gs_captcha_f">Please show you're not a robot</form></html>`);
    expect(r.status).toBe(422);
    expect(await r.json()).toMatchObject({ code: "captcha", error: expect.stringMatching(/captcha/i) });
    expect(await (await env.BACKUP.get(`presence/snapshots/${today()}.json`))!.text()).toBe(before);
  });

  it("refuses a page of another profile, a changed layout, a missing profile and a body too large", async () => {
    await reset();
    const other = SCHOLAR_PAGE.replaceAll("TEST_ID00AAJ", "OTHER_ID0AAJ");
    expect((await postHTML(other)).status).toBe(422);
    const changed = await postHTML(`<html><a href="/citations?user=TEST_ID00AAJ">changed</a></html>`);
    expect(changed.status).toBe(422);
    expect(await changed.json()).toMatchObject({ code: "layout" });
    await env.BACKUP.put("presence/config.json", JSON.stringify({}));
    expect((await postHTML(SCHOLAR_PAGE, "")).status).toBe(400);
    expect((await postHTML(SCHOLAR_PAGE + " ".repeat(1_600_000))).status).toBe(413);
    expect((await SELF.fetch("https://w/presence/readings/scholar", { method: "POST", body: SCHOLAR_PAGE })).status).toBe(401);
    expect(await env.BACKUP.get(`presence/snapshots/${today()}.json`)).toBeNull();
  });
});

describe("Scopus key for the phone", () => {
  it("needs the app's login", async () => {
    expect((await SELF.fetch("https://w/presence/scopus-key")).status).toBe(401);
    expect((await SELF.fetch("https://w/presence/scopus-key", { headers: { Authorization: "Bearer nope" } })).status).toBe(401);
  });

  it("answers 404 when the Worker has no Scopus key", async () => {
    const r = await call("GET", "/presence/scopus-key");
    expect(r.status).toBe(404);
    expect(r.headers.get("Cache-Control")).toBe("no-store");
    expect(JSON.stringify(await r.json())).not.toMatch(/"key"/);
  });

  it("hands the Worker's Scopus key to the app, never cached", async () => {
    const r = await presence.request("/scopus-key", {}, { BACKUP: env.BACKUP, SCOPUS_API_KEY: " test-scopus-key " }); // secrets-ok
    expect(r.status).toBe(200);
    expect(r.headers.get("Cache-Control")).toBe("no-store");
    expect(await r.json()).toEqual({ key: "test-scopus-key" }); // secrets-ok
  });
});
