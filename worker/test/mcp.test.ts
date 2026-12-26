import { env } from "cloudflare:test";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { deps } from "../src/mcp/server";
import { burstLimited, BURST_PER_MINUTE, resetBursts } from "../src/mcp/store";
import { capResult } from "../src/mcp/validate";
import { bookChange, nextToWatch } from "../src/mcp/tools/library";
import { docKey } from "../src/mcp/tools/phone";
import { parseFeedItems } from "../src/mcp/tools/social";
import { admin, call, connect, putBackupFile, rpc, tool } from "./mcp-helpers";

type Call = { url: string; method: string; headers: Record<string, string>; body: any };
let calls: Call[] = [];
let routes: (c: Call) => Response | undefined = () => undefined;
const realFetch = deps.fetch;

function json(v: unknown, status = 200): Response {
  return new Response(JSON.stringify(v), { status, headers: { "Content-Type": "application/json" } });
}

beforeEach(() => {
  calls = [];
  routes = () => undefined;
  resetBursts();
  deps.fetch = async (input, init) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
    const headers = Object.fromEntries(new Headers(init?.headers).entries());
    let body: any = init?.body;
    try {
      body = typeof body === "string" ? JSON.parse(body) : body;
    } catch {
      // keep raw
    }
    const c = { url, method: init?.method ?? "GET", headers, body };
    calls.push(c);
    return routes(c) ?? new Response("not mocked", { status: 599 });
  };
});
afterEach(() => {
  deps.fetch = realFetch;
});

const SERVICES = {
  tvfrog: { url: "https://tv.test/tvfrog/", token: "tv-tok" }, // secrets-ok (fake test fixtures)
  nowmovies: { url: "https://mv.test/nm", token: "nm-tok" }, // secrets-ok (fake test fixtures)
  bookfrog: { url: "https://bk.test/bookfrog/", token: "bk-tok" }, // secrets-ok (fake test fixtures)
  bufferbuddy: { url: "https://bb.test/", token: "bb-tok" }, // secrets-ok (fake test fixtures)
  frogshop: { url: "https://fs.test/", token: "fs-cookie" }, // secrets-ok (fake test fixtures)
  exploreit: { url: "https://ex.test/", token: "ex-tok" }, // secrets-ok (fake test fixtures)
  smileai: { url: "https://sm.test/", token: "sm-tok" }, // secrets-ok (fake test fixtures)
};

async function share(): Promise<void> {
  const r = await admin("PUT", "/connector/connections", { services: SERVICES });
  expect(r.status).toBe(200);
}

async function setSettings(s: unknown): Promise<void> {
  expect((await admin("PUT", "/connector/settings", s)).status).toBe(200);
}

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

describe("MCP transport", () => {
  it("initializes and lists tools", async () => {
    const t = await connect();
    const init = (await (await rpc(t.access_token, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "x", version: "1" } })).json()) as any;
    expect(init.result.protocolVersion).toBe("2025-06-18");
    expect(init.result.capabilities.tools).toBeDefined();
    expect(init.result.serverInfo.name).toBe("nowfrog");
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const names: string[] = list.result.tools.map((x: any) => x.name);
    for (const n of ["tv_library", "tv_next_episodes", "tv_history", "tv_mark_watched", "tv_add_to_watchlist", "movies_mark_watched", "movies_rate",
      "books_update_progress", "presence_metrics", "presence_papers", "social_queue", "social_channels", "social_create_draft", "social_schedule_post",
      "rss_add_feed", "shop_inventory", "shop_sales", "exploreit_photos", "smileai_library", "voice_memos_list", "wardrobe_items", "finance_overview",
      "activity_summary", "save_link", "confirm_action"]) expect(names, n).toContain(n);
    expect(names.some((n) => /journal|diary/i.test(n))).toBe(false);
    for (const x of list.result.tools) {
      expect(x.inputSchema.type).toBe("object");
      expect(x.inputSchema.additionalProperties).toBe(false);
    }
    const publish = list.result.tools.find((x: any) => x.name === "social_publish_now");
    expect(publish.annotations.destructiveHint).toBe(true);
    expect(list.result.tools.find((x: any) => x.name === "tv_library").annotations.readOnlyHint).toBe(true);
  });

  it("answers notifications with 202, GET with 405, and checks origin, version and size", async () => {
    const t = await connect();
    const h = { Authorization: `Bearer ${t.access_token}`, "Content-Type": "application/json" };
    const n = await call("/mcp", { method: "POST", headers: h, body: JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) });
    expect(n.status).toBe(202);
    expect((await call("/mcp", { headers: h })).status).toBe(405);
    expect((await rpc(t.access_token, "ping", {}, { Origin: "https://evil.example" })).status).toBe(403);
    expect((await rpc(t.access_token, "ping", {}, { Origin: "https://claude.ai" })).status).toBe(200);
    expect((await rpc(t.access_token, "ping", {}, { "MCP-Protocol-Version": "1999-01-01" })).status).toBe(400);
    const big = await call("/mcp", { method: "POST", headers: h, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping", params: { x: "x".repeat(70_000) } }) });
    expect(big.status).toBe(413);
    expect((await call("/mcp", { method: "POST", headers: h, body: "{nope" })).status).toBe(400);
    const unknown = (await (await rpc(t.access_token, "sampling/whatever")).json()) as any;
    expect(unknown.error.code).toBe(-32601);
  });

  it("validates arguments and explains missing connections", async () => {
    const t = await connect();
    const bad = await tool(t.access_token, "tv_library", { nope: 1 });
    expect(bad.isError).toBe(true);
    expect(bad.content[0].text).toContain("Unknown argument");
    const wrong = await tool(t.access_token, "books_rate", { book: "x", rating: 9 });
    expect(wrong.isError).toBe(true);
    const none = await tool(t.access_token, "tv_library");
    expect(none.isError).toBe(true);
    expect(none.content[0].text).toContain("Share connections");
    expect((await tool(t.access_token, "no_such_tool")).isError).toBe(true);
  });

  it("stores the shared service logins encrypted and reports only which exist", async () => {
    await share();
    const raw = await (await env.BACKUP.get("mcp/connections.enc"))!.text();
    expect(raw).not.toContain("tv-tok");
    expect(raw).not.toContain("tv.test");
    const r = (await (await admin("GET", "/connector/connections")).json()) as any;
    expect(r.services.tvfrog).toBe(true);
    expect(r.services.halffrog).toBe(false);
    expect(JSON.stringify(r)).not.toContain("tok");
    expect((await admin("PUT", "/connector/connections", { services: { tvfrog: { url: "http://plain.test/", token: "x" } } })).status).toBe(200);
    expect(((await (await admin("GET", "/connector/connections")).json()) as any).services.tvfrog).toBe(false);
  });
});

const TV_DOC = {
  userLists: { Watchlist: [2], Favourites: [1] },
  followedShows: [1, 2],
  watchedEpisodes: { "1": { "1-1": "2026-12-01T20:00:00Z", "1-2": "2026-12-08T21:00:00Z" }, "2": ["1-1"] },
  showData: { "1": { id: 1, name: "Severance", status: "Running", network: "Apple TV+", episodeCount: 19 }, "2": { id: 2, name: "The Bear" } },
};

describe("TV", () => {
  beforeEach(() => {
    routes = (c) => {
      if (c.url.startsWith("https://tv.test/tvfrog/admin/api/data_handler.php")) return json(TV_DOC);
      if (c.url === "https://tv.test/tvfrog/admin/api/ops.php") return json({ success: true });
      if (c.url === "https://api.tvmaze.com/shows/1/episodes") {
        return json([1, 2, 3, 4].map((n) => ({ season: 1, number: n, name: `E${n}`, airstamp: n < 4 ? "2025-01-0" + n + "T00:00:00Z" : "2099-01-01T00:00:00Z" })));
      }
      if (c.url.startsWith("https://api.tvmaze.com/singlesearch/shows")) {
        return json({ id: 99, name: "Slow Horses", genres: ["Drama"], network: { name: "Apple TV+", country: { code: "US" } }, rating: { average: 8 }, _embedded: { episodes: [{ season: 1, number: 1 }, { season: 2, number: 1 }] } });
      }
      return undefined;
    };
  });

  it("lists followed shows with the TVfrog token header", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_library"));
    expect(d.shows.map((s: any) => s.name)).toEqual(["Severance", "The Bear"]);
    expect(d.shows[0].episodes_watched).toBe(2);
    expect(calls[0].headers["x-auth-token"]).toBe("tv-tok");
    expect(data(await tool(t.access_token, "tv_library", { list: "watchlist" })).shows.map((s: any) => s.name)).toEqual(["The Bear"]);
  });

  it("finds the next episode", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_next_episodes", { show: "severance" }));
    expect(d.shows[0].next_to_watch).toMatchObject({ season: 1, episode: 3 });
    expect(d.shows[0].next_airing).toMatchObject({ season: 1, episode: 4 });
  });

  it("nextToWatch skips to after the last watched episode", () => {
    const eps = [1, 2, 3].map((n) => ({ season: 1, number: n, name: "", airstamp: "2020-01-01T00:00:00Z" }));
    expect(nextToWatch(eps, { "1-2": true }, new Date()).next?.number).toBe(3);
    expect(nextToWatch(eps, { "1-3": true }, new Date()).next).toBeUndefined();
  });

  it("shows history newest first", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_history", { days: 3650 }));
    expect(d.episodes[0]).toMatchObject({ show: "Severance", season: 1, episode: 2 });
  });

  it("marks episodes watched through ops.php", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_mark_watched", { show: "Severance", season: 1, episode: 4, from_episode: 3 }));
    expect(d.marked).toEqual(["1-3", "1-4"]);
    const op = calls.find((c) => c.url.endsWith("ops.php"))!;
    expect(op.method).toBe("POST");
    expect(op.body.ops).toEqual([expect.objectContaining({ type: "watch", showId: 1, episodes: ["1-3", "1-4"] })]);
  });

  it("adds a new show to the Watchlist with its TVMaze data", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_add_to_watchlist", { show: "Slow Horses" }));
    expect(d.added_to).toBe("Watchlist");
    const ops = calls.find((c) => c.url.endsWith("ops.php"))!.body.ops;
    expect(ops[0]).toMatchObject({ type: "upsertShow", showId: 99, show: { name: "Slow Horses", network: "Apple TV+", seasonCount: 2 } });
    expect(ops[1]).toEqual({ type: "listAdd", list: "Watchlist", showId: 99 });
  });
});

describe("Movies", () => {
  beforeEach(() => {
    routes = (c) => {
      if (c.url.startsWith("https://mv.test/nm/liste/watchlist.json")) return json({ "603": { id: 603, title: "The Matrix", release_date: "1999-03-31", added_date: "2026-11-01" } });
      if (c.url.startsWith("https://mv.test/nm/admin/api.php?action=move")) return json({ ok: true, movie: { id: 603, title: "The Matrix", "your-rating": "7.5" } });
      if (c.url.startsWith("https://mv.test/nm/admin/api.php?action=set_rating")) return json({ ok: true, rating: "8" });
      if (c.url.startsWith("https://mv.test/nm/admin/api.php?action=add")) return json({ error: "Unknown list" });
      return undefined;
    };
  });

  it("reads a public list without sending the token", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "movies_list"));
    expect(d.films[0]).toMatchObject({ tmdb_id: 603, title: "The Matrix", year: "1999" });
    expect(calls[0].headers.authorization).toBeUndefined();
  });

  it("marks watched into the year's diary with a rating", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "movies_mark_watched", { tmdb_id: 603, rating: 7.5, date: "2026-12-09" }));
    const c = calls.find((x) => x.url.includes("action=move"))!;
    expect(c.body).toEqual({ tmdb_id: 603, from: "watchlist", to: "seen_in_2026", added_date: "2026-12-09", rating: "7.5" });
    expect(c.headers.authorization).toBe("Bearer nm-tok");
    expect((await tool(t.access_token, "movies_rate", { tmdb_id: 603, rating: 7.3 })).isError).toBe(true);
    expect(data(await tool(t.access_token, "movies_rate", { tmdb_id: 603, rating: 8 })).rating).toBe("8");
  });

  it("turns a NowMovies {error} into a tool error", async () => {
    await share();
    const t = await connect();
    const r = await tool(t.access_token, "movies_add_to_watchlist", { tmdb_id: 1, list: "nope" });
    expect(r.isError).toBe(true);
    expect(r.content[0].text).toContain("Unknown list");
  });
});

describe("Books", () => {
  const BOOK = { id: "b1", title: "Dune", authors: ["Frank Herbert"], pageCount: 600, lastReadingPage: 100, status: "reading", startedAt: 1 };
  beforeEach(() => {
    routes = (c) => {
      if (c.url.includes("action=library")) return json({ rev: 1, books: [BOOK, { id: "b2", title: "Emma", status: "read" }], lists: [] });
      if (c.url.includes("action=patchBook")) return json({ success: true, book: { ...BOOK, ...c.body.fields } });
      if (c.url.includes("action=addEvents")) return json({ success: true });
      return undefined;
    };
  });

  it("updates progress with a patch and a read event", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "books_update_progress", { book: "dune", page: 150 }));
    expect(d.book.page).toBe(150);
    const patch = calls.find((c) => c.url.includes("patchBook"))!;
    expect(patch.body).toEqual({ id: "b1", fields: { lastReadingPage: 150 } });
    expect(patch.headers["x-auth-token"]).toBe("bk-tok");
    const ev = calls.find((c) => c.url.includes("addEvents"))!.body.events;
    expect(ev).toEqual([expect.objectContaining({ kind: "read", value: 50, section: "books", itemId: "b1" })]);
  });

  it("finishing on the last page marks the book read", () => {
    const now = new Date("2026-12-10T10:00:00Z");
    const { fields, events } = bookChange({ id: "x", title: "T", pageCount: 300, lastReadingPage: 10, status: "reading", startedAt: 5 }, { page: 300 }, now);
    expect(fields).toEqual({ status: "read", lastReadingPage: 300, finishedAt: now.getTime() });
    expect(events.map((e) => e.kind)).toEqual(["read", "finished"]);
    const start = bookChange({ id: "y", title: "U", pageCount: 0, status: "not-started" }, { page: 20 }, now);
    expect(start.fields).toMatchObject({ status: "reading", lastReadingPage: 20, startedAt: now.getTime() });
  });

  it("lists reading books first", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "books_list"));
    expect(d.books[0].title).toBe("Dune");
    expect(data(await tool(t.access_token, "books_list", { status: "read" })).books.map((b: any) => b.title)).toEqual(["Emma"]);
  });
});

describe("Social and two-step actions", () => {
  const DRAFT = { id: 7, text: "Hello world", channel_name: "Instagram", status: "pending" };
  beforeEach(() => {
    routes = (c) => {
      if (c.url === "https://bb.test/api/v2/drafts" && c.method === "POST") return json({ ...DRAFT, id: 8, text: c.body.text }, 201);
      if (c.url === "https://bb.test/api/v2/drafts/7" && c.method === "GET") return json(DRAFT);
      if (c.url === "https://bb.test/api/v2/drafts/7" && c.method === "PATCH") return json({ ...DRAFT, scheduled_at: c.body.scheduled_at });
      if (c.url === "https://bb.test/api/v2/drafts/7/send-now") return json({ ...DRAFT, status: "sending" });
      if (c.url.startsWith("https://bb.test/api/v2/drafts?")) return json({ drafts: [DRAFT], total: 1 });
      return undefined;
    };
  });

  it("creates a draft in one step", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "social_create_draft", { text: "New post", tags: ["x"] }));
    expect(d.created.id).toBe(8);
    const c = calls.find((x) => x.method === "POST")!;
    expect(c.body).toMatchObject({ text: "New post", tags: ["x"], scheduled_at: null });
    expect(c.body.client_id).toMatch(/^[0-9a-f-]{36}$/);
    expect(c.headers.authorization).toBe("Bearer bb-tok");
  });

  it("scheduling returns a pending action and runs only on confirm, once", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "social_schedule_post", { draft_id: 7, scheduled_at: "2099-01-01T09:00:00+01:00" }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toContain("Hello world");
    expect(calls.some((c) => c.method === "PATCH")).toBe(false);
    const done = data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect(done.done).toBe(true);
    expect(calls.filter((c) => c.method === "PATCH")).toHaveLength(1);
    expect(calls.find((c) => c.method === "PATCH")!.body).toEqual({ scheduled_at: "2099-01-01T08:00:00.000Z" });
    const again = await tool(t.access_token, "confirm_action", { action_id: p.action_id });
    expect(again.isError).toBe(true);
    expect(calls.filter((c) => c.method === "PATCH")).toHaveLength(1);
  });

  it("publishing can be cancelled, expires, and belongs to its grant", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "social_publish_now", { draft_id: 7 }));
    expect(data(await tool(t.access_token, "cancel_action", { action_id: p.action_id })).cancelled).toBe(true);
    expect((await tool(t.access_token, "confirm_action", { action_id: p.action_id })).isError).toBe(true);

    const q = data(await tool(t.access_token, "social_publish_now", { draft_id: 7 }));
    const other = await connect("Other");
    expect((await tool(other.access_token, "confirm_action", { action_id: q.action_id })).isError).toBe(true);
    const key = `mcp/pending/${q.action_id}.json`;
    const rec = JSON.parse(await (await env.BACKUP.get(key))!.text());
    await env.BACKUP.put(key, JSON.stringify({ ...rec, expiresAt: "2000-01-01T00:00:00Z" }));
    const expired = await tool(t.access_token, "confirm_action", { action_id: q.action_id });
    expect(expired.isError).toBe(true);
    expect(expired.content[0].text).toContain("expired");
    expect(calls.some((c) => c.url.endsWith("send-now"))).toBe(false);
  });

  it("refuses to schedule in the past", async () => {
    await share();
    const t = await connect();
    expect((await tool(t.access_token, "social_schedule_post", { draft_id: 7, scheduled_at: "2001-01-01T00:00:00Z" })).isError).toBe(true);
  });
});

describe("RSS and Presence", () => {
  it("adds a feed for the server and the app's inbox", async () => {
    routes = (c) => (c.url === "https://blog.test/feed.xml"
      ? new Response("<rss><channel><title>Blog</title><item><title>A</title><link>https://blog.test/a</link></item></channel></rss>")
      : c.url === "https://blog.test/page" ? new Response("<html></html>") : undefined);
    const t = await connect();
    const d = data(await tool(t.access_token, "rss_add_feed", { url: "https://blog.test/feed.xml" }));
    expect(d.title).toBe("Blog");
    expect(JSON.parse(await (await env.BACKUP.get("rss/feeds.json"))!.text())).toEqual(["https://blog.test/feed.xml"]);
    expect(JSON.parse(await (await env.BACKUP.get("rss/inbox.json"))!.text())[0]).toMatchObject({ url: "https://blog.test/feed.xml", title: "Blog" });
    expect((await tool(t.access_token, "rss_add_feed", { url: "https://blog.test/page" })).isError).toBe(true);
    expect((await tool(t.access_token, "rss_add_feed", { url: "javascript:alert(1)" })).isError).toBe(true);
  });

  it("lists the latest cached articles", async () => {
    const day = new Date().toISOString().slice(0, 10);
    await env.BACKUP.put(`rss/cache/${day}/0123456789abcdef.xml`,
      `<feed><title>Atom Blog</title><entry><title>Fresh</title><link href="https://a.test/1"/><updated>${new Date().toISOString()}</updated></entry></feed>`,
      { customMetadata: { url: "https://a.test/atom", fetchedAt: new Date().toISOString() } });
    const t = await connect();
    const d = data(await tool(t.access_token, "rss_latest"));
    expect(d.articles[0]).toMatchObject({ feed: "Atom Blog", title: "Fresh", link: "https://a.test/1" });
  });

  it("parses RSS with CDATA", () => {
    const p = parseFeedItems("<rss><channel><title><![CDATA[T & co]]></title><item><title><![CDATA[<b>Hi</b>]]></title><pubDate>Tue, 08 Dec 2026 10:00:00 GMT</pubDate></item></channel></rss>");
    expect(p.title).toBe("T & co");
    expect(p.items[0]).toMatchObject({ title: "Hi", date: "Tue, 08 Dec 2026 10:00:00 GMT" });
  });

  it("reports presence metrics and their change", async () => {
    const today = new Date().toISOString().slice(0, 10);
    const old = new Date(Date.now() - 40 * 86_400_000).toISOString().slice(0, 10);
    const snap = (date: string, subs: number) => ({ date, takenAt: date, readings: [{ platform: "youtube", status: "ok", metrics: { subscribers: subs } }, { platform: "tiktok", status: "skipped", metrics: {} }] });
    await env.BACKUP.put(`presence/snapshots/${old}.json`, JSON.stringify(snap(old, 100)));
    await env.BACKUP.put(`presence/snapshots/${today}.json`, JSON.stringify(snap(today, 130)));
    await env.BACKUP.put("presence/papers.json", JSON.stringify({ updatedAt: today, lists: [{ platform: "scopus", handle: "1", takenAt: today, total: 2, complete: true, papers: [{ title: "Low", citations: 1 }, { title: "High", citations: 50 }] }] }));
    const t = await connect();
    const d = data(await tool(t.access_token, "presence_metrics"));
    expect(d.platforms).toEqual([expect.objectContaining({ platform: "youtube", metrics: { subscribers: 130 }, change: { subscribers: 30 } })]);
    const p = data(await tool(t.access_token, "presence_papers"));
    expect(p.lists[0].papers[0].title).toBe("High");
  });
});

describe("FrogShop, ExploreIT, SmileAI", () => {
  const now = new Date().toISOString();
  beforeEach(() => {
    routes = (c) => {
      if (c.url === "https://fs.test/api/specchio") {
        return json({ adesso: now, completo: true, righe: {
          recipiente: [{ id: 1, numero: 12, nome: "Scatola Lego" }],
          oggetto: [
            { id: 10, titolo: "Lego 6080 Castle", stato: "in_vendita", recipiente_id: 1, e_lego: 1 },
            { id: 11, titolo: "Old lamp", stato: "venduto", cestinato_il: now, prezzo_finale: "15.5" },
            { id: 12, titolo: "Broken toy", stato: "non_listato", cestinato_il: now },
            { id: 13, titolo: "Lego 10221", stato: "venduto", cestinato_il: now },
          ],
          annuncio: [{ id: 100, piattaforma: "ebay", prezzo: "250", stato: "attivo" }, { id: 101, piattaforma: "vinted", prezzo: 90, prezzo_finale: 80, stato: "venduto", valuta: "EUR" }],
          oggetto_annuncio: [{ oggetto_id: 10, annuncio_id: 100 }, { oggetto_id: 13, annuncio_id: 101 }],
          foto: [],
        }, cancellazioni: [] });
      }
      if (c.url === "https://ex.test/api/photos") return json([{ id: "p1", filename: "a.jpg", hashtags: "#sea #sun", rating: "5", timestamp: 1765000000000 }, { id: "p2", filename: "b.jpg", hashtags: "#sea", rating: 2, timestamp: 1764000000000 }]);
      if (c.url === "https://sm.test/api/ai") return json({ items: [{ name: "cat.png", type: "image", date: now, size: 1000, tag: "cats", model: "flux" }] });
      if (c.url === "https://sm.test/api/tiky") return json({ items: [{ name: "v.mp4", type: "video", date: now, size: 2e6 }] });
      if (c.url === "https://sm.test/api/storage-info") return json({ usedBytes: 2e9, maxBytes: 1e10 });
      return undefined;
    };
  });

  it("computes inventory and sales from the mirror, sending the session cookie", async () => {
    await share();
    const t = await connect();
    const inv = data(await tool(t.access_token, "shop_inventory", { query: "lego" }));
    expect(inv.items_in_stock).toBe(1);
    expect(inv.active_asking_total_eur).toBe(250);
    expect(inv.items[0]).toMatchObject({ id: 10, container: "12 Scatola Lego" });
    expect(calls[0].headers.cookie).toBe("sessione=fs-cookie");
    const s = data(await tool(t.access_token, "shop_sales"));
    expect(s.count).toBe(2);
    expect(s.total_eur).toBe(95.5);
    expect(s.sales.find((x: any) => x.id === 13)).toMatchObject({ amount: 80, platform: "vinted" });
  });

  it("does not show a sold item's eBay listing as active (it stays attivo on the server until Delete Forever)", async () => {
    const base = routes;
    routes = (c) => {
      if (c.url === "https://fs.test/api/specchio") {
        return json({ adesso: now, completo: true, righe: {
          recipiente: [{ id: 1, numero: 12, nome: "Scatola Lego" }],
          oggetto: [
            { id: 20, titolo: "Lampada vintage", stato: "venduto", cestinato_il: now, recipiente_id: 1 },
            { id: 21, titolo: "Lego bag A", stato: "in_vendita", recipiente_id: 1 },
            { id: 22, titolo: "Lego bag B", stato: "venduto", cestinato_il: now, recipiente_id: 1 },
            { id: 23, titolo: "Rotto", stato: "non_listato", cestinato_il: now },
          ],
          annuncio: [
            { id: 200, piattaforma: "ebay", prezzo: 60, stato: "attivo", prezzo_finale: 55 },
            { id: 201, piattaforma: "ebay", prezzo: 30, stato: "attivo" },
            { id: 202, piattaforma: "ebay", prezzo: 9, stato: "attivo" },
          ],
          oggetto_annuncio: [{ oggetto_id: 20, annuncio_id: 200 }, { oggetto_id: 21, annuncio_id: 201 }, { oggetto_id: 22, annuncio_id: 201 },
            { oggetto_id: 23, annuncio_id: 202 }],
          foto: [],
        }, cancellazioni: [] });
      }
      if (c.url === "https://fs.test/api/oggetto/20") {
        return json({ oggetto: { id: 20, titolo: "Lampada vintage", stato: "venduto", cestinato_il: now },
          annunci: [{ id: 200, piattaforma: "ebay", prezzo: 60, prezzo_finale: 55, stato: "attivo" }], foto: [] });
      }
      if (c.url === "https://fs.test/api/oggetto/22") {
        return json({ oggetto: { id: 22, titolo: "Lego bag B", stato: "venduto", cestinato_il: now },
          annunci: [{ id: 201, piattaforma: "ebay", prezzo: 30, stato: "attivo" }], foto: [] });
      }
      return base(c);
    };
    await share();
    const t = await connect();
    const inv = data(await tool(t.access_token, "shop_inventory", {}));
    expect(inv.active_listings).toBe(1);                 // only the lot that still holds a live bag
    expect(inv.active_asking_total_eur).toBe(30);
    const sold = data(await tool(t.access_token, "shop_inventory", { state: "venduto" }));
    expect(sold.items.find((x: any) => x.id === 20).listings[0].state).toBe("venduto");
    expect(sold.items.find((x: any) => x.id === 22).listings[0].state).toBe("attivo");
    expect(data(await tool(t.access_token, "shop_item", { id: 20 })).listings[0].state).toBe("venduto");
    expect(data(await tool(t.access_token, "shop_item", { id: 22 })).listings[0].state).toBe("attivo");
    const s = data(await tool(t.access_token, "shop_sales"));
    expect(s.sales.find((x: any) => x.id === 20)).toMatchObject({ amount: 55, platform: "ebay" });
  });

  it("filters ExploreIT photos and summarises SmileAI", async () => {
    await share();
    const t = await connect();
    const e = data(await tool(t.access_token, "exploreit_photos", { hashtag: "sea", min_rating: 5 }));
    expect(e.photos.map((p: any) => p.id)).toEqual(["p1"]);
    expect(e.top_hashtags[0]).toEqual({ hashtag: "#sea", photos: 2 });
    const s = data(await tool(t.access_token, "smileai_library", { query: "flux" }));
    expect(s.items.map((i: any) => i.name)).toEqual(["cat.png"]);
    expect(s.storage).toEqual({ used_gb: 2, max_gb: 10 });
  });
});

describe("phone sections, toggles and the Journal", () => {
  async function seed() {
    await putBackupFile("Voice Memos/Ideas/Shop plan.json", JSON.stringify({ id: "m1", title: "Shop plan", recordedAt: "2026-12-09T10:00:00Z", duration: 90 }));
    await putBackupFile("Voice Memos/Ideas/Shop plan.txt", "We should sell the castle on eBay");
    await putBackupFile("Voice Memos/settings.json", JSON.stringify({ autoTranscribe: true }));
    await putBackupFile("Wardrobe/Items/w1.json", JSON.stringify({ id: "w1", name: "Blue jacket", category: "outerwear", colors: ["blue"], seasons: ["winter"], price: 120, laundry: "clean" }));
    await putBackupFile("Wardrobe/worn.json", JSON.stringify([{ id: "x", day: new Date().toISOString().slice(0, 10), itemIds: ["w1"], note: "" }]));
    await putBackupFile("Finance/finance.json", JSON.stringify({ accounts: [{ id: "a1", name: "Buddy", kind: "bank", currency: "EUR", openingBalance: 1000 }], categories: [], budgets: [{ category: "Food", monthly: 300 }] }));
    const year = new Date().getUTCFullYear();
    await putBackupFile(`Finance/Transactions/${year}.json`, JSON.stringify({ transactions: [
      { id: "t1", accountId: "a1", date: new Date().toISOString(), amount: -42.5, payee: "Esselunga", category: "Food", source: "applePay" },
    ] }));
    await putBackupFile("Finance/activity.jsonl", JSON.stringify({ at: new Date().toISOString(), id: "e1", itemId: "t1", kind: "spent", section: "finance", title: "Esselunga", value: -42.5 }) + "\n");
    await putBackupFile("TV Shows/activity.jsonl", [
      JSON.stringify({ at: new Date().toISOString(), id: "e2", itemId: "1", kind: "watched", section: "tvShows", title: "Severance 1x3" }),
      JSON.stringify({ at: new Date().toISOString(), id: "e3", itemId: "j", kind: "created", section: "journal", title: "SECRET-DIARY stray" }),
      "garbage line",
    ].join("\n"));
    await putBackupFile("Journal/2026/12/10.md", "SECRET-DIARY my private thoughts");
    await putBackupFile("Journal/activity.jsonl", JSON.stringify({ at: new Date().toISOString(), id: "j1", itemId: "j", kind: "created", section: "journal", title: "SECRET-DIARY entry" }) + "\n");
  }

  it("keeps phone sections closed until switched on", async () => {
    await seed();
    const t = await connect();
    for (const name of ["voice_memos_list", "wardrobe_items", "finance_overview"]) {
      const r = await tool(t.access_token, name);
      expect(r.isError, name).toBe(true);
      expect(r.content[0].text).toContain("Settings → Claude");
    }
    const s = (await (await admin("GET", "/connector/settings")).json()) as any;
    expect(s).toMatchObject({ sections: { voiceMemos: false, wardrobe: false, finance: false, photos: false }, financeAmounts: false });
  });

  it("reads voice memos and wardrobe once shared", async () => {
    await seed();
    await setSettings({ sections: { voiceMemos: true, wardrobe: true } });
    const t = await connect();
    const v = data(await tool(t.access_token, "voice_memos_list", { query: "castle" }));
    expect(v.memos).toEqual([expect.objectContaining({ title: "Shop plan", folder: "Ideas", minutes: 1.5, has_transcript: true })]);
    expect(data(await tool(t.access_token, "voice_memo_transcript", { memo: "shop plan" })).transcript).toContain("castle");
    const w = data(await tool(t.access_token, "wardrobe_items", { season: "winter" }));
    expect(w.items[0]).toMatchObject({ name: "Blue jacket", category: "outerwear" });
    expect(w.items[0].price).toBeUndefined();
    expect(JSON.stringify(w)).not.toMatch(/laundry|wears|worn/i);
  });

  it("hides finance amounts and payees unless allowed", async () => {
    await seed();
    await setSettings({ sections: { finance: true } });
    const t = await connect();
    const o = await tool(t.access_token, "finance_overview");
    const txt = o.content[0].text;
    expect(data(o).by_category).toEqual([{ category: "Food", count: 1 }]);
    expect(txt).not.toMatch(/42\.5|1000|957|300|balance/);
    const tx = await tool(t.access_token, "finance_transactions");
    expect(tx.content[0].text).not.toMatch(/42\.5|Esselunga/);
    expect(data(tx).count).toBe(1);
    const act = await tool(t.access_token, "activity_summary");
    expect(act.content[0].text).not.toMatch(/42\.5|Esselunga/);

    await setSettings({ financeAmounts: true });
    const o2 = data(await tool(t.access_token, "finance_overview"));
    expect(o2.accounts[0].balance).toBe(957.5);
    expect(o2.by_category[0].total).toBe(-42.5);
    expect(data(await tool(t.access_token, "finance_transactions", { query: "essel" })).transactions[0]).toMatchObject({ amount: -42.5, payee: "Esselunga", account: "Buddy" });
  });

  it("never exposes the Journal, not even counts", async () => {
    await seed();
    await setSettings({ sections: { voiceMemos: true, wardrobe: true, finance: true }, financeAmounts: true });
    const t = await connect();
    const reads = ["activity_summary", "voice_memos_list", "wardrobe_items", "finance_overview", "finance_transactions", "presence_metrics", "rss_feeds"];
    for (const name of reads) {
      const r = await tool(t.access_token, name, name === "activity_summary" ? { days: 30, recent: 50 } : {});
      expect(r.content[0].text, name).not.toMatch(/SECRET-DIARY|journal/i);
    }
    const act = data(await tool(t.access_token, "activity_summary"));
    expect(Object.keys(act.sections).sort()).toEqual(["finance", "tvShows"]);
    expect(act.sections.tvShows.watched.count).toBe(1);
    for (const p of ["Journal/2026/x.md", "journal/x", "JOURNAL/activity.jsonl", " Journal/x", "Voice Memos/../Journal/x"]) {
      expect(() => docKey(p), p).toThrow();
    }
    expect(docKey("Voice Memos/a.json")).toBe("documents/Voice Memos/a.json");
    const list = JSON.stringify(await (await rpc(t.access_token, "tools/list")).json());
    expect(list).not.toMatch(/"name":"[^"]*journal/i);
  });
});

describe("limits and audit", () => {
  it("records every tool call in the audit log the app can read", async () => {
    const t = await connect("Claude audit");
    await tool(t.access_token, "presence_metrics");
    await tool(t.access_token, "tv_library", { bad: true });
    const r = (await (await admin("GET", "/connector/audit")).json()) as any;
    const mine = r.entries.filter((e: any) => e.client === "Claude audit");
    expect(mine.map((e: any) => [e.tool, e.ok])).toEqual(expect.arrayContaining([["presence_metrics", true], ["tv_library", false]]));
    expect(JSON.stringify(r)).not.toContain(t.access_token);
    expect((await call("/connector/audit")).status).toBe(401);
  });

  it("limits bursts per grant", () => {
    resetBursts();
    for (let i = 0; i < BURST_PER_MINUTE; i++) expect(burstLimited("g", 1000)).toBe(false);
    expect(burstLimited("g", 1000)).toBe(true);
    expect(burstLimited("other", 1000)).toBe(false);
    expect(burstLimited("g", 62_000)).toBe(false);
  });

  it("caps big results", () => {
    const big = { items: Array.from({ length: 5000 }, (_, i) => ({ i, text: "x".repeat(50) })) };
    const r = capResult(big, 60_000);
    expect(r.text.length).toBeLessThanOrEqual(60_000);
    expect(r.truncated).toBe(true);
    expect(JSON.parse(r.text).truncated).toBe(true);
  });

  it("validates settings updates", async () => {
    expect((await admin("PUT", "/connector/settings", "nope")).status).toBe(400);
    const r = (await (await admin("PUT", "/connector/settings", { sections: { finance: "yes", wardrobe: true, journal: true }, financeAmounts: 1 })).json()) as any;
    expect(r.sections).toEqual({ voiceMemos: false, wardrobe: true, finance: false, notes: false, photos: false, music: true, inventory: false });
    expect(r.financeAmounts).toBe(false);
  });
});

describe("Saved", () => {
  it("save_link queues a link for the phone once, and refuses other schemes", async () => {
    const t = await connect();
    const d = data(await tool(t.access_token, "save_link", { url: "https://example.com/a#top", title: " A page ", tags: ["read", "read", "later"] }));
    expect(d.url).toBe("https://example.com/a");
    expect(d.already_waiting).toBe(false);
    const inbox = JSON.parse(await (await env.BACKUP.get("saved/inbox.json"))!.text());
    expect(inbox).toHaveLength(1);
    expect(inbox[0]).toMatchObject({ url: "https://example.com/a", title: "A page", tags: ["read", "later"] });
    expect(data(await tool(t.access_token, "save_link", { url: "https://example.com/a" })).already_waiting).toBe(true);
    expect((await tool(t.access_token, "save_link", { url: "javascript:alert(1)" })).isError).toBe(true);
    expect((await tool(t.access_token, "save_link", { url: "file:///etc/passwd" })).isError).toBe(true);
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const s = list.result.tools.find((x: any) => x.name === "save_link");
    expect(s.annotations.readOnlyHint).toBe(false);
    expect(s.annotations.destructiveHint).toBe(false);
  });
});
