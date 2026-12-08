import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import {
  mergeReadings, parseCount, parseInstagramHTML, parseInstagramJSON, parseLinkedInHTML, parseScholarHTML,
  parseScopusJSON, parseTikTokHTML, parseYouTubeJSON, takeSnapshot, type Snapshot,
} from "../src/presence";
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

  it("reads Instagram from the JSON endpoint and from the page description", () => {
    const json = { data: { user: { edge_followed_by: { count: 1500 }, edge_follow: { count: 300 }, edge_owner_to_timeline_media: { count: 77 } } } };
    expect(parseInstagramJSON(json)).toEqual({ followers: 1500, following: 300, posts: 77 });
    const html = `<meta property="og:description" content="1,234 Followers, 567 Following, 89 Posts - See Instagram photos and videos from X (@x)" />`;
    expect(parseInstagramHTML(html)).toEqual({ followers: 1234, following: 567, posts: 89 });
    expect(parseInstagramHTML(`<meta content="12.5K Followers, 10 Following, 1,001 Posts - See">`)).toEqual({ followers: 12500, following: 10, posts: 1001 });
    expect(() => parseInstagramHTML("<html>login</html>")).toThrow();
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
    expect(by.tiktok).toMatchObject({ status: "unavailable", error: "network down" });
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
