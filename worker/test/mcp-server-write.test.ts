import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { connect, rpc, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json, share, unauthenticated, writes, type Call } from "./mcp-fake";

installFake();

const CONFIRM_TOOLS = [
  "tv_unmark_watched", "tv_delete_list", "tv_remove_show",
  "movies_remove_from_list", "movies_remove_everywhere", "movies_delete_list",
  "books_remove", "books_remove_cover", "books_delete_list",
  "shop_trash", "shop_delete",
  "social_retry", "social_retire_channel", "social_clear_archive", "social_fill_queue",
  "exploreit_delete_photo", "smileai_delete",
];
const WRITE_TOOLS = [
  "tv_follow", "tv_add_to_list", "tv_remove_from_list", "tv_create_list", "tv_mark_season_watched", "tv_prune_unused",
  "movies_move", "movies_set_date", "movies_create_list", "movies_update_list", "movies_reorder_lists", "movies_refresh_metadata",
  "books_add", "books_update", "books_create_list", "books_rename_list", "books_add_to_list", "books_remove_from_list", "books_reorder_lists", "books_reorder_list",
  "shop_create_item", "shop_update_item", "shop_mark_sold", "shop_restore", "shop_set_price", "shop_attach_link",
  "social_update_draft", "social_unqueue", "social_duplicate_draft", "social_move_drafts", "social_update_channel", "social_restore_channel",
  "social_settings", "social_refresh_channels", "social_sync_status",
  "presence_add_profile", "presence_remove_profile", "presence_snapshot_now",
  "exploreit_update_photo", "exploreit_set_caption", "exploreit_order_profile", "smileai_update", "smileai_favorite",
];
const READ_TOOLS = ["books_lookup", "social_activity", "presence_profiles"];

function ops(): any[] {
  return fake.calls.filter((c) => c.url === "https://tv.test/tvfrog/admin/api/ops.php").flatMap((c) => c.body.ops);
}

describe("access and kinds", () => {
  it("refuses unauthenticated calls and annotates every new tool with its kind", async () => {
    for (const n of [...CONFIRM_TOOLS, ...WRITE_TOOLS].filter((_, i) => i % 4 === 0)) expect(await unauthenticated(n), n).toBe(401);
    const t = await connect();
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    for (const n of CONFIRM_TOOLS) expect(byName.get(n)?.annotations.destructiveHint, n).toBe(true);
    for (const n of WRITE_TOOLS) expect(byName.get(n)?.annotations, n).toMatchObject({ readOnlyHint: false, destructiveHint: false });
    for (const n of READ_TOOLS) expect(byName.get(n)?.annotations.readOnlyHint, n).toBe(true);
    for (const n of [...CONFIRM_TOOLS, ...WRITE_TOOLS, ...READ_TOOLS]) expect(byName.get(n).description.length, n).toBeGreaterThan(40);
  });
});

// MARK: TV

const TV_DOC = {
  userLists: { Favourites: [1], Watchlist: [2], "Sci-Fi": [1, 2] },
  followedShows: [1, 2],
  watchedEpisodes: { "1": { "1-1": "2026-12-01T20:00:00Z", "1-2": "2026-12-08T21:00:00Z" }, "2": ["1-1"] },
  showData: { "1": { id: 1, name: "Severance" }, "2": { id: 2, name: "The Bear" }, "3": { id: 3, name: "Orphan" }, "4": { id: 4, name: "Severed" } },
};
let tv: any;

describe("TV", () => {
  beforeEach(() => {
    tv = structuredClone(TV_DOC);
    fake.routes = (c) => {
      if (c.url.startsWith("https://tv.test/tvfrog/admin/api/data_handler.php")) return json(tv);
      if (c.url === "https://tv.test/tvfrog/admin/api/ops.php") return json({ success: true });
      if (c.url === "https://api.tvmaze.com/shows/1/episodes") {
        return json([
          ...[1, 2, 3, 4].map((n) => ({ season: 1, number: n, name: `E${n}`, airstamp: n < 4 ? `2025-01-0${n}T00:00:00Z` : "2099-01-01T00:00:00Z" })),
          { season: 2, number: 1, name: "S2", airstamp: "2025-06-01T00:00:00Z" },
        ]);
      }
      if (c.url.startsWith("https://api.tvmaze.com/singlesearch/shows")) return json({ id: 99, name: "Slow Horses", _embedded: { episodes: [{ season: 1, number: 1 }] } });
      return undefined;
    };
  });

  it("follows, lists and creates lists with the app's ops", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "tv_follow", { show: "The Bear", follow: false }));
    expect(ops()).toEqual([{ type: "unfollow", showId: 2 }]);
    fake.calls = [];
    data(await tool(t.access_token, "tv_follow", { show: "Slow Horses" }));
    expect(ops().map((o) => o.type)).toEqual(["upsertShow", "follow"]);
    expect(ops()[1]).toEqual({ type: "follow", showId: 99 });

    fake.calls = [];
    expect(err(await tool(t.access_token, "tv_add_to_list", { show: "severance", list: "Comedy" }))).toContain("tv_create_list");
    data(await tool(t.access_token, "tv_add_to_list", { show: "severance", list: "watchlist" }));
    data(await tool(t.access_token, "tv_add_to_list", { show: "The Bear", list: "Seen" }));
    expect(ops()).toEqual([{ type: "listAdd", list: "Watchlist", showId: 1 }, { type: "listAdd", list: "Seen", showId: 2 }]);

    fake.calls = [];
    expect(err(await tool(t.access_token, "tv_remove_from_list", { show: "The Bear", list: "Favourites" }))).toContain("not in");
    data(await tool(t.access_token, "tv_remove_from_list", { show: "The Bear", list: "sci-fi" }));
    expect(ops()).toEqual([{ type: "listRemove", list: "Sci-Fi", showId: 2 }]);

    fake.calls = [];
    expect(err(await tool(t.access_token, "tv_create_list", { name: "sci-fi" }))).toContain("already");
    data(await tool(t.access_token, "tv_create_list", { name: "  Comedy " }));
    expect(ops()).toEqual([{ type: "listCreate", list: "Comedy" }]);
    expect(err(await tool(t.access_token, "tv_create_list", {}))).toContain("Invalid arguments");
  });

  it("marks a season, ticks undated and prunes unused shows", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "tv_mark_season_watched", { show: "Severance", season: 1 }));
    expect(ops()).toEqual([{ type: "watch", showId: 1, episodes: ["1-3"], at: null }]);
    fake.calls = [];
    data(await tool(t.access_token, "tv_mark_watched", { show: "Severance", season: 2, episode: 1, undated: true }));
    expect(ops()).toEqual([{ type: "watch", showId: 1, episodes: ["2-1"], at: null }]);
    fake.calls = [];
    const p = data(await tool(t.access_token, "tv_prune_unused"));
    expect(p.removed).toEqual(["Orphan", "Severed"]);
    expect(ops()).toEqual([{ type: "pruneShow", showId: 3 }, { type: "pruneShow", showId: 4 }]);
  });

  it("deletes a list, unmarks episodes and removes a show only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "tv_delete_list", { list: "Watchlist" }))).toContain("can't be deleted");
    const dl = data(await tool(t.access_token, "tv_delete_list", { list: "sci-fi" }));
    expect(dl.will_do).toContain("Sci-Fi");
    expect(dl.will_do).toContain("2 shows");
    expect(writes()).toHaveLength(0);
    tv.userLists["Sci-Fi"].push(3);
    expect(err(await tool(t.access_token, "confirm_action", { action_id: dl.action_id }))).toContain("changed or no longer exists");
    tv.userLists["Sci-Fi"] = [1, 2];
    data(await tool(t.access_token, "confirm_action", { action_id: data(await tool(t.access_token, "tv_delete_list", { list: "Sci-Fi" })).action_id }));
    expect(ops()).toEqual([{ type: "listDelete", list: "Sci-Fi" }]);

    fake.calls = [];
    expect(err(await tool(t.access_token, "tv_unmark_watched", { show: "Severance", season: 2 }))).toContain("No watched");
    const um = data(await tool(t.access_token, "tv_unmark_watched", { show: "Severance", season: 1 }));
    expect(um.will_do).toContain("1x01");
    expect(um.will_do).toContain("1x02");
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: um.action_id }));
    expect(ops()).toEqual([{ type: "unwatch", showId: 1, episodes: ["1-1", "1-2"] }]);

    fake.calls = [];
    expect(err(await tool(t.access_token, "tv_remove_show", { show: "sever" }))).toMatch(/Several shows.*id 1.*id 4/);
    const rs = data(await tool(t.access_token, "tv_remove_show", { show: "Severance" }));
    expect(rs.will_do).toContain("2 watched episodes");
    // Another show named Severance appears meanwhile: the confirmed id is the one removed.
    tv.showData["7"] = { id: 7, name: "Severance" };
    data(await tool(t.access_token, "confirm_action", { action_id: rs.action_id }));
    expect(ops()).toEqual([
      { type: "unfollow", showId: 1 }, { type: "listRemove", list: "Favourites", showId: 1 }, { type: "listRemove", list: "Sci-Fi", showId: 1 },
      { type: "unwatch", showId: 1, episodes: ["1-1", "1-2"] }, { type: "pruneShow", showId: 1 },
    ]);
    fake.calls = [];
    const gone = data(await tool(t.access_token, "tv_remove_show", { show: "The Bear" }));
    delete tv.showData["2"];
    expect(err(await tool(t.access_token, "confirm_action", { action_id: gone.action_id }))).toContain("changed or no longer exists");
    expect(writes()).toHaveLength(0);
  });
});

// MARK: Movies

const MANIFEST = [{ slug: "watchlist", name: "Watchlist", protected: true }, { slug: "favourites" }, "seen_in_2026", { slug: "cult", name: "Cult", color: "#ff0000" }];
let lists: Record<string, any>;

function movieCalls(action: string): Call[] {
  return fake.calls.filter((c) => c.url.startsWith(`https://mv.test/nm/admin/api.php?action=${action}`));
}

describe("Movies", () => {
  beforeEach(() => {
    lists = {
      watchlist: { "603": { id: 603, title: "The Matrix", release_date: "1999-03-31", added_date: "2026-11-01" } },
      favourites: {},
      seen_in_2026: [{ id: 550, title: "Fight Club", "your-rating": "8", added_date: "2026-02-01" }],
      cult: { "550": { id: 550, title: "Fight Club" }, "603": { id: 603, title: "The Matrix" } },
    };
    fake.routes = (c) => {
      if (c.url.startsWith("https://mv.test/nm/liste/manifest.json")) return json(MANIFEST);
      const m = c.url.match(/^https:\/\/mv\.test\/nm\/liste\/([\w-]+)\.json/);
      if (m) return lists[m[1]] ? json(lists[m[1]]) : json({ error: "nf" }, 404);
      if (c.url.startsWith("https://mv.test/nm/admin/api.php?action=resolve")) return json({ tmdb_id: 603 });
      if (c.url.startsWith("https://mv.test/nm/admin/api.php")) return json({ ok: true });
      return undefined;
    };
  });

  it("moves, dates, rates, creates and arranges lists with the bridge's bodies", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "movies_move", { tmdb_id: 603, from: "watchlist", to: "cult", rating: 7.5, date: "2026-12-01" }));
    expect(movieCalls("move")[0].body).toEqual({ tmdb_id: 603, from: "watchlist", to: "cult", rating: "7.5", added_date: "2026-12-01" });
    expect(movieCalls("move")[0].headers["x-nowmovies-token"]).toBe("nm-tok");
    data(await tool(t.access_token, "movies_set_date", { tmdb_id: 550, list: "seen_in_2026", date: "2026-02-03" }));
    data(await tool(t.access_token, "movies_set_date", { tmdb_id: 550, list: "seen_in_2026", clear: true }));
    expect(movieCalls("set_added_date").map((c) => c.body)).toEqual([{ list: "seen_in_2026", tmdb_id: 550, date: "2026-02-03" }, { list: "seen_in_2026", tmdb_id: 550, date: null }]);
    expect(err(await tool(t.access_token, "movies_set_date", { tmdb_id: 550, list: "seen_in_2026" }))).toContain("date");
    data(await tool(t.access_token, "movies_rate", { tmdb_id: 550, clear: true }));
    expect(movieCalls("set_rating")[0].body).toEqual({ tmdb_id: 550, rating: null });
    data(await tool(t.access_token, "movies_add_to_watchlist", { tmdb_id: 550, list: "favourites", rating: 9, date: "2026-01-05" }));
    expect(movieCalls("add")[0].body).toEqual({ list: "favourites", tmdb_id: 550, rating: "9", added_date: "2026-01-05" });
    expect(data(await tool(t.access_token, "movies_search", { query: "https://www.imdb.com/title/tt0133093/" })).results[0].tmdb_id).toBe(603);
    expect(movieCalls("resolve")[0].body).toEqual({ query: "tt0133093" });

    expect(err(await tool(t.access_token, "movies_create_list", { name: "cult" }))).toContain("already");
    data(await tool(t.access_token, "movies_create_list", { name: "My Faves 2!", description: "x" }));
    expect(movieCalls("create_list")[0].body).toEqual({ slug: "my_faves_2", name: "My Faves 2!", color: "#8e8e93", description: "x" });
    data(await tool(t.access_token, "movies_update_list", { list: "cult", name: "Cult classics" }));
    expect(movieCalls("update_list")[0].body).toEqual({ slug: "cult", name: "Cult classics" });
    expect(err(await tool(t.access_token, "movies_update_list", { list: "cult", color: "red" }))).toContain("Invalid arguments");
    expect(err(await tool(t.access_token, "movies_reorder_lists", { lists: ["cult", "nope"] }))).toContain("nope");
    data(await tool(t.access_token, "movies_reorder_lists", { lists: ["cult", "seen_in_2026"] }));
    expect(movieCalls("reorder_lists")[0].body).toEqual({ slugs: ["cult", "seen_in_2026", "watchlist", "favourites"] });
    data(await tool(t.access_token, "movies_refresh_metadata", { list: "cult" }));
    expect(movieCalls("refresh_metadata")[0].body).toEqual({ tmdb_ids: [550, 603] });
  });

  it("removes from a list, everywhere and deletes lists only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "movies_remove_from_list", { tmdb_id: 550, list: "watchlist" }))).toContain("not in");
    const p = data(await tool(t.access_token, "movies_remove_from_list", { tmdb_id: 550, list: "seen_in_2026" }));
    expect(p.will_do).toContain("Fight Club");
    expect(p.will_do).toContain("rated 8");
    expect(writes()).toHaveLength(0);
    lists.seen_in_2026[0]["your-rating"] = "9";
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    lists.seen_in_2026[0]["your-rating"] = "8";
    data(await tool(t.access_token, "confirm_action", { action_id: data(await tool(t.access_token, "movies_remove_from_list", { tmdb_id: 550, list: "seen_in_2026" })).action_id }));
    expect(movieCalls("remove")[0].body).toEqual({ list: "seen_in_2026", tmdb_id: 550 });

    const e = data(await tool(t.access_token, "movies_remove_everywhere", { tmdb_id: 603, delete_screenshots: true }));
    expect(e.will_do).toMatch(/Watchlist.*Cult|Cult.*Watchlist/);
    expect(movieCalls("remove_everywhere")).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: e.action_id }));
    expect(movieCalls("remove_everywhere")[0].body).toEqual({ tmdb_id: 603, delete_screenshots: true });

    expect(err(await tool(t.access_token, "movies_delete_list", { list: "watchlist" }))).toContain("can't be deleted");
    const d = data(await tool(t.access_token, "movies_delete_list", { list: "cult" }));
    expect(d.will_do).toContain("2 films");
    expect(movieCalls("delete_list")).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: d.action_id }));
    expect(movieCalls("delete_list")[0].body).toEqual({ slug: "cult" });
  });
});

// MARK: Books

const DUNE = { id: "b1", title: "Dune", authors: ["Frank Herbert"], pageCount: 600, status: "reading", cover: "b1.jpg", coverUrl: "", updatedAt: 5 };
let books: any;

function bridge(action: string): Call[] {
  return fake.calls.filter((c) => new URL(c.url).searchParams.get("action") === action && c.url.startsWith("https://bk.test/") && c.method === "POST");
}

describe("Books", () => {
  beforeEach(() => {
    books = { rev: 1, books: [structuredClone(DUNE), { id: "b2", title: "Emma", authors: ["Jane Austen"], status: "read", updatedAt: 3 }, { id: "b3", title: "Dune Messiah", updatedAt: 1 }],
      lists: [{ id: "l1", name: "Classics", bookIds: ["b2"] }, { id: "l2", name: "Sci-fi", bookIds: [] }] };
    fake.routes = (c) => {
      if (c.url.includes("action=library")) return json(books);
      if (c.url.includes("action=lookupISBN")) {
        return json({ items: [{ volumeInfo: { title: "Neuromancer", authors: ["William Gibson"], publisher: "Ace", publishedDate: "1984-07-01", pageCount: 271, language: "en",
          categories: ["Fiction"], description: "Cyberspace.", industryIdentifiers: [{ type: "ISBN_13", identifier: "9780441569595" }], imageLinks: { thumbnail: "http://books.google/x.jpg" } } }] });
      }
      if (c.url.includes("action=lookupTitle")) return json({ book: { title: "Neuromancer", authors: ["William Gibson"], publishers: ["Ace"], publish_date: "1984", pages: 271 } });
      if (c.url.includes("bridge.php")) return json({ success: true });
      return undefined;
    };
  });

  it("looks a book up and adds it like the editor", async () => {
    await share();
    const t = await connect();
    const l = data(await tool(t.access_token, "books_lookup", { isbn: "978-0-441-56959-5" }));
    expect(bridge("lookupISBN")[0].body).toEqual({ isbn: "9780441569595" });
    expect(l.results[0]).toMatchObject({ title: "Neuromancer", authors: ["William Gibson"], year: 1984, pages: 271, isbn: "9780441569595", cover_url: "https://books.google/x.jpg" });
    expect(data(await tool(t.access_token, "books_lookup", { title: "neuromancer" })).results[0]).toMatchObject({ title: "Neuromancer", publisher: "Ace" });
    expect(err(await tool(t.access_token, "books_lookup", {}))).toContain("isbn or a title");

    const a = data(await tool(t.access_token, "books_add", { isbn: "9780441569595", status: "reading", lists: ["sci-fi"], wishlist: true }));
    const book = bridge("createBook")[0].body.book;
    expect(book).toMatchObject({
      title: "Neuromancer", authors: ["William Gibson"], publisher: "Ace", publishYear: 1984, pageCount: 271, language: "en", genre: "Fiction",
      synopsis: "Cyberspace.", isbn: "9780441569595", coverUrl: "https://books.google/x.jpg", status: "reading", wishlist: true, favorite: false,
    });
    expect(book.id).toMatch(/^[0-9a-f-]{36}$/);
    expect(book.startedAt).toBe(book._added);
    expect(a.added.id).toBe(book.id);
    expect(bridge("addEvents")[0].body.events).toEqual([expect.objectContaining({ kind: "added", section: "books", itemId: book.id })]);
    expect(bridge("addToList")[0].body).toEqual({ listId: "l2", bookIds: [book.id] });
    fake.calls = [];
    data(await tool(t.access_token, "books_add", { title: "Old read", status: "read" }));
    const old = bridge("createBook")[0].body.book;
    expect(old.finishedAt).toBeUndefined();
    expect(err(await tool(t.access_token, "books_add", { authors: ["x"] }))).toContain("title or an isbn");
  });

  it("edits fields and lists with patch and list actions", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "books_update", { book: "dune", favorite: true, notes: "Spice", pages: 612, series: "Dune", series_volume: 1, cover_url: "" }));
    expect(bridge("patchBook")[0].body).toEqual({ id: "b1", fields: { favorite: true, notes: "Spice", pageCount: 612, series: "Dune", seriesVolume: 1 } });
    expect(err(await tool(t.access_token, "books_update", { book: "dune", title: "" }))).toContain("Invalid arguments");
    expect(err(await tool(t.access_token, "books_update", { book: "du", wishlist: true }))).toMatch(/Several books.*b1.*b3/);

    data(await tool(t.access_token, "books_create_list", { name: "To lend", books: ["Emma"] }));
    const created = bridge("createList")[0].body;
    expect(created.name).toBe("To lend");
    expect(bridge("addToList")[0].body).toEqual({ listId: created.id, bookIds: ["b2"] });
    data(await tool(t.access_token, "books_rename_list", { list: "classics", name: "Classici" }));
    expect(bridge("renameList")[0].body).toEqual({ id: "l1", name: "Classici" });
    data(await tool(t.access_token, "books_add_to_list", { list: "Classics", books: ["dune", "b3"] }));
    expect(bridge("addToList")[1].body).toEqual({ listId: "l1", bookIds: ["b1", "b3"] });
    data(await tool(t.access_token, "books_remove_from_list", { list: "l1", books: ["Emma"] }));
    expect(bridge("removeFromList")[0].body).toEqual({ listId: "l1", bookIds: ["b2"] });
    expect(err(await tool(t.access_token, "books_remove_from_list", { list: "l1", books: ["Dune"] }))).toContain("not in");
    data(await tool(t.access_token, "books_reorder_lists", { lists: ["Sci-fi"] }));
    expect(bridge("reorderLists")[0].body).toEqual({ ids: ["l2", "l1"] });
    books.lists[0].bookIds = ["b2", "b1"];
    data(await tool(t.access_token, "books_reorder_list", { list: "Classics", books: ["Dune"] }));
    expect(bridge("reorderList")[0].body).toEqual({ listId: "l1", bookIds: ["b1", "b2"] });
  });

  it("deletes books, covers and lists only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "books_remove", { book: "Dune" }));
    expect(p.will_do).toContain("Frank Herbert");
    expect(writes()).toHaveLength(0);
    books.books.push({ id: "b9", title: "Dune", updatedAt: 9 });
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect(bridge("deleteBook")[0].body).toEqual({ id: "b1" });

    const q = data(await tool(t.access_token, "books_remove", { book: "Emma" }));
    books.books[1].title = "Emma (2nd ed.)";
    books.books[1].updatedAt = 10;
    expect(err(await tool(t.access_token, "confirm_action", { action_id: q.action_id }))).toContain("changed or no longer exists");

    expect(err(await tool(t.access_token, "books_remove_cover", { book: "b3" }))).toContain("no cover");
    const c = data(await tool(t.access_token, "books_remove_cover", { book: "b1" }));
    data(await tool(t.access_token, "confirm_action", { action_id: c.action_id }));
    expect(bridge("deleteCover")[0].body).toEqual({ bookId: "b1" });

    const d = data(await tool(t.access_token, "books_delete_list", { list: "Classics" }));
    expect(d.will_do).toContain("1 book");
    expect(bridge("deleteList")).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: d.action_id }));
    expect(bridge("deleteList")[0].body).toEqual({ id: "l1" });
  });
});

// MARK: FrogShop

let shopItems: Record<number, any>;

function shopPosts(path: string): Call[] {
  return fake.calls.filter((c) => c.method === "POST" && c.url === `https://fs.test/${path}`);
}

describe("FrogShop", () => {
  beforeEach(() => {
    shopItems = {
      10: { oggetto: { id: 10, titolo: "Lego 6080 Castle", stato: "in_vendita", recipiente_id: 1 }, annunci: [{ id: 100, piattaforma: "ebay", prezzo: "250", stato: "attivo" }, { id: 101, piattaforma: "vinted", prezzo: "240", stato: "attivo" }], foto: [] },
      11: { oggetto: { id: 11, titolo: "Old lamp", stato: "non_listato", cestinato_il: "2026-12-01T10:00:00Z" }, annunci: [], foto: [] },
      12: { oggetto: { id: 12, titolo: "Book", stato: "in_vendita" }, annunci: [{ id: 120, piattaforma: "ebay", prezzo: "5", stato: "attivo" }], foto: [] },
    };
    fake.routes = (c) => {
      if (c.url === "https://fs.test/api/specchio") {
        return json({ completo: true, righe: { recipiente: [{ id: 1, numero: 12, nome: "Scatola" }, { id: 2, numero: 7, nome: "Cassetto" }],
          oggetto: Object.values(shopItems).map((x) => x.oggetto), annuncio: [], oggetto_annuncio: [] } });
      }
      const m = c.url.match(/^https:\/\/fs\.test\/api\/oggetto\/(\d+)$/);
      if (m && c.method === "GET") return shopItems[Number(m[1])] ? json(shopItems[Number(m[1])]) : json({ errore: "non trovato" }, 404);
      if (c.url === "https://fs.test/api/articolo") return json({ oggetto_id: 50, annuncio_id: 500 });
      if (c.url.endsWith("/collega")) return json({ annuncio_id: 501 });
      if (c.method === "POST") return json({ fatto: true });
      return undefined;
    };
  });

  it("creates and edits items with the app's routes and the session cookie", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "shop_create_item", { title: "Lamp", container: 99 }))).toContain("No container 99");
    const c = data(await tool(t.access_token, "shop_create_item", { title: "Lamp", container: 7, link: "https://www.vinted.it/items/1" }));
    expect(c).toMatchObject({ id: 50, listing_id: 500 });
    const body = shopPosts("api/articolo")[0].body;
    expect(body).toMatchObject({ titolo: "Lamp", recipiente_id: 2, link: "https://www.vinted.it/items/1" });
    expect(body.rif).toMatch(/^[0-9a-f-]{36}$/);
    expect(shopPosts("api/articolo")[0].headers.cookie).toBe("sessione=fs-cookie");

    data(await tool(t.access_token, "shop_update_item", { id: 10, title: "Lego Castle 6080", note: "", container: 7 }));
    expect(shopPosts("api/oggetto/10/correggi").map((x) => x.body)).toEqual([{ titolo: "Lego Castle 6080" }, { note: null }]);
    expect(shopPosts("api/oggetto/10/sposta")[0].body).toEqual({ recipiente_id: 2 });
    data(await tool(t.access_token, "shop_update_item", { id: 12, no_container: true }));
    expect(shopPosts("api/oggetto/12/sposta")[0].body).toEqual({ recipiente_id: null });

    expect(err(await tool(t.access_token, "shop_mark_sold", { id: 10, amount: 230 }))).toContain("listing_id");
    data(await tool(t.access_token, "shop_mark_sold", { id: 10, amount: 230, listing_id: 101 }));
    expect(shopPosts("api/oggetto/10/venduto")[0].body).toEqual({ importo: 230, annuncio_id: 101 });
    data(await tool(t.access_token, "shop_mark_sold", { id: 12, amount: 5 }));
    expect(shopPosts("api/oggetto/12/venduto")[0].body).toEqual({ importo: 5, annuncio_id: 120 });
    expect(err(await tool(t.access_token, "shop_restore", { id: 10 }))).toContain("not in the trash");
    data(await tool(t.access_token, "shop_restore", { id: 11 }));
    expect(shopPosts("api/oggetto/11/ripristina")[0].body).toEqual({});
    data(await tool(t.access_token, "shop_set_price", { listing_id: 100, price: 199.5 }));
    data(await tool(t.access_token, "shop_set_price", { listing_id: 100, clear: true }));
    expect(shopPosts("api/annuncio/100/prezzo").map((x) => x.body)).toEqual([{ prezzo: 199.5 }, { prezzo: null }]);
    expect(data(await tool(t.access_token, "shop_attach_link", { id: 12, url: "https://www.ebay.it/itm/1" })).listing_id).toBe(501);
    expect(shopPosts("api/oggetto/12/collega")[0].body).toMatchObject({ link: "https://www.ebay.it/itm/1" });
    expect(data(await tool(t.access_token, "shop_inventory", { in_trash: true })).items.map((i: any) => i.id)).toEqual([11]);
  });

  it("trashes and deletes forever only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "shop_trash", { id: 10 }));
    expect(p.will_do).toContain("Lego 6080 Castle");
    expect(writes()).toHaveLength(0);
    shopItems[10].oggetto.titolo = "Something else";
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    const q = data(await tool(t.access_token, "shop_trash", { id: 12 }));
    data(await tool(t.access_token, "confirm_action", { action_id: q.action_id }));
    expect(shopPosts("api/oggetto/12/butta")[0].body).toEqual({});

    expect(err(await tool(t.access_token, "shop_delete", { id: 10 }))).toContain("shop_trash");
    const d = data(await tool(t.access_token, "shop_delete", { id: 11 }));
    expect(shopPosts("api/oggetto/11/elimina")).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: d.action_id }));
    expect(shopPosts("api/oggetto/11/elimina")[0].body).toEqual({ conferma: "ELIMINA" });
    const gone = data(await tool(t.access_token, "shop_delete", { id: 11 }));
    delete shopItems[11];
    expect(err(await tool(t.access_token, "confirm_action", { action_id: gone.action_id }))).toContain("changed or no longer exists");
  });
});

// MARK: Social

let drafts: Record<number, any>;

function bb(method: string, path: string): Call[] {
  return fake.calls.filter((c) => c.method === method && c.url === `https://bb.test/api/v2/${path}`);
}

describe("Social", () => {
  beforeEach(() => {
    drafts = {
      7: { id: 7, text: "Hello world", channel_name: "Instagram", channel_id: "ch1", status: "pending", tags: [] },
      8: { id: 8, text: "Failed one", channel_name: "Instagram", channel_id: "ch1", status: "failed", last_error: "token" },
      9: { id: 9, text: "Out", channel_name: "Instagram", status: "published" },
    };
    fake.routes = (c) => {
      const m = c.url.match(/^https:\/\/bb\.test\/api\/v2\/drafts\/(\d+)$/);
      if (m && c.method === "GET") return drafts[Number(m[1])] ? json(drafts[Number(m[1])]) : json({ error: "Draft not found" }, 404);
      if (c.url === "https://bb.test/api/v2/channels") return json([{ id: "ch1", service: "instagram", label: "Insta", counts: { archive: 3 } }, { id: "ch2", service: "tiktok", display_name: "TT" }]);
      if (c.url.startsWith("https://bb.test/api/v2/activity")) return json([{ id: 1, action: "published", draft_id: 9 }]);
      if (c.url.startsWith("https://bb.test/api/v2/check-and-fill")) return json({ channels: [{ channelId: "ch1", channelName: "Insta", filled: 2, failed: 0 }] });
      if (c.url.startsWith("https://bb.test/api/v2/")) return json({ ...(m ? drafts[Number(m[1])] : {}), ...(c.body ?? {}), ok: true });
      return undefined;
    };
  });

  it("edits drafts, channels and settings with the app's v2 bodies", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "social_update_draft", { draft_id: 7, text: "Hello there", tags: ["a", "b"], channel_id: "ch2" }));
    expect(bb("PATCH", "drafts/7")[0].body).toEqual({ text: "Hello there", tags: ["a", "b"], channel_id: "ch2" });
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 9, text: "x" }))).toContain("published");
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 7 }))).toContain("Nothing to change");
    data(await tool(t.access_token, "social_unqueue", { draft_id: 7 }));
    expect(bb("POST", "drafts/7/unqueue")[0].body).toEqual({});
    data(await tool(t.access_token, "social_duplicate_draft", { draft_id: 7, channel_id: "ch2" }));
    const dup = bb("POST", "drafts/7/duplicate")[0].body;
    expect(dup.channel_id).toBe("ch2");
    expect(dup.client_id).toMatch(/^[0-9a-f-]{36}$/);
    data(await tool(t.access_token, "social_move_drafts", { draft_ids: ["7", "8"], channel_id: "ch2" }));
    expect(bb("POST", "drafts/bulk")[0].body).toEqual({ refs: ["7", "8"], action: "move", channel_id: "ch2" });
    // A scheduled or queued draft, or one that is not there, stops the whole move before anything changes.
    drafts[20] = { id: 20, text: "Later", channel_id: "ch1", status: "pending", scheduled_at: "2099-01-01T09:00:00Z" };
    drafts[21] = { id: 21, text: "In Buffer", channel_id: "ch1", status: "queued" };
    expect(err(await tool(t.access_token, "social_move_drafts", { draft_ids: ["7", "20", "21"], channel_id: "ch2" })))
      .toMatch(/Draft #20 is scheduled for 2099-01-01T09:00:00Z; Draft #21 is queued: nothing was moved.*social_unqueue/);
    expect(err(await tool(t.access_token, "social_move_drafts", { draft_ids: ["7", "404"], channel_id: "ch2" }))).toMatch(/No draft #404: nothing was moved/);
    expect(bb("POST", "drafts/bulk")).toHaveLength(1);
    data(await tool(t.access_token, "social_update_channel", { channel_id: "ch1", label: "", auto_fill: false, max_queue: 10, scheduling_type: "notification" }));
    expect(bb("PATCH", "channels/ch1")[0].body).toEqual({ label: null, scheduling_type: "notification", filler_enabled: false, max_queue: 10 });
    data(await tool(t.access_token, "social_restore_channel", { channel_id: "ch2" }));
    expect(bb("POST", "channels/ch2/restore")[0].body).toEqual({});
    data(await tool(t.access_token, "social_settings", { default_channel_id: "ch2", daily_check: true, check_hour_utc: 6, buffer_plan: "paid" }));
    expect(bb("POST", "config").map((c) => c.body)).toEqual([{ active_channel_id: "ch2", daily_cron_enabled: true, cron_hour_utc: 6 }, { buffer_plan: "paid" }]);
    data(await tool(t.access_token, "social_refresh_channels"));
    data(await tool(t.access_token, "social_sync_status"));
    expect(bb("POST", "channels/refresh")).toHaveLength(1);
    expect(bb("POST", "sync-status")).toHaveLength(1);
    expect(data(await tool(t.access_token, "social_activity", { limit: 5 })).entries).toHaveLength(1);
    expect(fake.calls.find((c) => c.url.includes("/activity"))!.url).toBe("https://bb.test/api/v2/activity?limit=5");
  });

  it("retries, retires, clears and fills only after confirm; existing confirm tools are pinned", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "social_retry", { draft_id: 7 }))).toContain("failed");
    const r = data(await tool(t.access_token, "social_retry", { draft_id: 8, scheduled_at: "2099-01-01T10:00:00Z" }));
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: r.action_id }));
    expect(bb("POST", "drafts/8/retry")[0].body).toEqual({ scheduled_at: "2099-01-01T10:00:00.000Z" });

    expect(err(await tool(t.access_token, "social_retire_channel", { channel_id: "ch1", unsent: "move" }))).toContain("to");
    const ret = data(await tool(t.access_token, "social_retire_channel", { channel_id: "ch1", unsent: "move", to: "ch2" }));
    expect(ret.will_do).toContain("Insta");
    data(await tool(t.access_token, "confirm_action", { action_id: ret.action_id }));
    expect(bb("POST", "channels/ch1/retire")[0].body).toEqual({ unsent: "move", to: "ch2" });

    const clr = data(await tool(t.access_token, "social_clear_archive", { channel_id: "ch1" }));
    const fill = data(await tool(t.access_token, "social_fill_queue", {}));
    expect(fake.calls.some((c) => c.url.includes("clear-archive") || c.url.includes("check-and-fill"))).toBe(false);
    data(await tool(t.access_token, "confirm_action", { action_id: clr.action_id }));
    expect(data(await tool(t.access_token, "confirm_action", { action_id: fill.action_id })).result.channels[0].filled).toBe(2);
    expect(fake.calls.find((c) => c.url.includes("clear-archive"))!.url).toBe("https://bb.test/api/v2/clear-archive?channel_id=ch1");
    expect(fake.calls.find((c) => c.url.includes("check-and-fill"))!.url).toBe("https://bb.test/api/v2/check-and-fill");

    // Existing delete: edited between pending and confirm → refused; deleted → clean error.
    fake.calls = [];
    const del = data(await tool(t.access_token, "social_delete_draft", { draft_id: 7 }));
    drafts[7].text = "Completely different";
    expect(err(await tool(t.access_token, "confirm_action", { action_id: del.action_id }))).toContain("changed or no longer exists");
    const pub = data(await tool(t.access_token, "social_publish_now", { draft_id: 7 }));
    delete drafts[7];
    expect(err(await tool(t.access_token, "confirm_action", { action_id: pub.action_id }))).toContain("changed or no longer exists");
    expect(writes()).toHaveLength(0);
  });
});

// MARK: Presence

describe("Presence", () => {
  it("adds and removes profile handles in the app's config and takes a snapshot", async () => {
    const t = await connect();
    await env.BACKUP.put("presence/config.json", JSON.stringify({ youtube: "@andrea" }));
    data(await tool(t.access_token, "presence_add_profile", { platform: "scholar", handle: "https://scholar.google.com/citations?user=AbC123xyz&hl=en" }));
    const cfg = JSON.parse(await (await env.BACKUP.get("presence/config.json"))!.text());
    expect(cfg).toEqual({ youtube: "@andrea", scholar: "AbC123xyz" });
    expect(data(await tool(t.access_token, "presence_profiles")).profiles).toEqual({ youtube: "@andrea", scholar: "AbC123xyz" });
    expect(err(await tool(t.access_token, "presence_add_profile", { platform: "myspace", handle: "x" }))).toContain("Invalid arguments");
    data(await tool(t.access_token, "presence_remove_profile", { platform: "youtube" }));
    expect(JSON.parse(await (await env.BACKUP.get("presence/config.json"))!.text())).toEqual({ scholar: "AbC123xyz" });
    expect(err(await tool(t.access_token, "presence_remove_profile", { platform: "tiktok" }))).toContain("No tiktok");

    fake.routes = () => new Response("blocked", { status: 403 });
    const s = data(await tool(t.access_token, "presence_snapshot_now"));
    expect(s.date).toBe(new Date().toISOString().slice(0, 10));
    expect(s.platforms.find((p: any) => p.platform === "scholar").status).not.toBe("skipped");
    expect(await env.BACKUP.head(`presence/snapshots/${s.date}.json`)).not.toBeNull();
  });
});

// MARK: ExploreIT

let photos: any[];
let settings: Record<string, any>;

describe("ExploreIT", () => {
  beforeEach(() => {
    photos = [
      { id: "p1", filename: "a.jpg", hashtags: "#sea #sun", rating: 5, timestamp: 3000, created_at: 1 },
      { id: "p2", filename: "b.jpg", hashtags: "#sea", rating: 2, timestamp: 2000, created_at: 2 },
      { id: "p3", filename: "c.jpg", hashtags: "", rating: 5, timestamp: 1000, created_at: 3 },
    ];
    settings = { row_texts: { value: '{"0":"First row"}', timestamp: 500 }, profile_photo_order: { value: '["p3","p1"]', timestamp: 500 } };
    fake.routes = (c) => {
      if (c.url === "https://ex.test/api/photos" && c.method === "GET") return json(photos);
      const s = c.url.match(/^https:\/\/ex\.test\/api\/settings\/(\w+)$/);
      if (s && c.method === "GET") return settings[s[1]] ? json(settings[s[1]]) : json({ value: null, timestamp: 0 });
      if (c.url.startsWith("https://ex.test/api/")) return json({ success: true });
      return undefined;
    };
  });

  it("edits hashtags and rating with a full PUT and keeps the captions with their photos", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "exploreit_update_photo", { photo: "b.jpg", add_hashtags: ["Beach", "#SEA"], rating: 3 }));
    const put = fake.calls.find((c) => c.method === "PUT" && c.url === "https://ex.test/api/photos/p2")!;
    expect(put.body.hashtags).toBe("#sea #beach");
    expect(put.body.rating).toBe(3);
    expect(put.body.timestamp).toBeGreaterThan(2000);
    expect(put.headers.authorization).toBe("Bearer ex-tok");
    expect(fake.calls.some((c) => c.method === "PUT" && c.url.includes("/settings/"))).toBe(false);

    fake.calls = [];
    // Unliking p3 (first in the profile order) moves row 0's caption to the row that now holds p1... still row 0.
    data(await tool(t.access_token, "exploreit_update_photo", { photo: "p3", liked: false, remove_hashtags: ["nothing"] }));
    expect(fake.calls.find((c) => c.method === "PUT" && c.url === "https://ex.test/api/photos/p3")!.body).toMatchObject({ hashtags: "", rating: 0 });
    expect(fake.calls.some((c) => c.method === "PUT" && c.url.includes("/settings/row_texts"))).toBe(false);
    expect(err(await tool(t.access_token, "exploreit_update_photo", { photo: "p3" }))).toContain("Nothing to change");
    expect(err(await tool(t.access_token, "exploreit_update_photo", { photo: "p3", rating: 9 }))).toContain("Invalid arguments");
  });

  it("sets a Profile caption and the liked photos' order like Profile › Save", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "exploreit_set_caption", { row: 3, text: "x" }))).toContain("1 row");
    data(await tool(t.access_token, "exploreit_set_caption", { row: 1, text: "Summer" }));
    const puts = () => fake.calls.filter((c) => c.method === "PUT" && c.url.includes("/settings/"));
    expect(puts().map((c) => [c.url.split("/").pop(), c.body.value])).toEqual([["row_texts", '{"0":"Summer"}'], ["profile_photo_order", '["p3","p1"]']]);
    expect(puts()[0].body.timestamp).toBe(puts()[1].body.timestamp);
    expect(puts()[0].body.timestamp).toBeGreaterThan(500);
    fake.calls = [];
    expect(err(await tool(t.access_token, "exploreit_order_profile", { photos: ["b.jpg"] }))).toContain("Not liked");
    data(await tool(t.access_token, "exploreit_order_profile", { photos: ["a.jpg"] }));
    expect(puts().map((c) => c.body.value)).toEqual(['{"0":"First row"}', '["p1","p3"]']);
  });

  it("deletes a photo only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "exploreit_delete_photo", { photo: "p2" }));
    expect(p.will_do).toContain("b.jpg");
    expect(writes()).toHaveLength(0);
    photos[1].hashtags = "#changed";
    photos[1].timestamp = 9000;
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    const q = data(await tool(t.access_token, "exploreit_delete_photo", { photo: "p2" }));
    data(await tool(t.access_token, "confirm_action", { action_id: q.action_id }));
    expect(writes()[0]).toMatchObject({ method: "DELETE", url: "https://ex.test/api/photos/p2" });
  });
});

// MARK: SmileAI

let ai: any[];

describe("SmileAI", () => {
  beforeEach(() => {
    ai = [{ name: "cat.png", type: "image", date: "2026-12-01", size: 1000, etag: "e1", tag: "cats", model: "flux", prompt: "a cat" }, { name: "dog.png", type: "image", date: "2026-12-02", size: 5 }];
    fake.routes = (c) => {
      if (c.url === "https://sm.test/api/ai") return json({ items: ai });
      if (c.url === "https://sm.test/api/tiky") return json({ items: [{ name: "v.mp4", type: "video", date: "2026-12-03", size: 2e6 }] });
      if (c.url === "https://sm.test/api/favorites") return c.body?.key === "ai/dog.png" ? new Response("<html>", { headers: { "Content-Type": "text/html" } }) : json({ ok: true });
      if (c.url.startsWith("https://sm.test/api/")) return json({ ok: true });
      return undefined;
    };
  });

  it("categorizes keeping the other fields and sets favourites", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "smileai_update", { name: "cat.png", tag: "felines" }));
    expect(fake.calls.find((c) => c.url === "https://sm.test/api/categorize")!.body).toEqual({ name: "cat.png", tag: "felines", model: "flux", prompt: "a cat" });
    data(await tool(t.access_token, "smileai_update", { name: "cat", model: "" }));
    expect(fake.calls.filter((c) => c.url === "https://sm.test/api/categorize")[1].body).toEqual({ name: "cat.png", tag: "cats", model: null, prompt: "a cat" });
    expect(err(await tool(t.access_token, "smileai_update", { name: "v.mp4", tag: "x" }))).toContain("Shorts");
    data(await tool(t.access_token, "smileai_favorite", { name: "cat.png", favorite: true }));
    expect(fake.calls.find((c) => c.url === "https://sm.test/api/favorites")!.body).toEqual({ key: "ai/cat.png", favorite: true });
    expect(err(await tool(t.access_token, "smileai_favorite", { name: "dog.png", favorite: true }))).toContain("server update");
  });

  it("deletes gallery items and shorts only after confirm, pinned", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "smileai_delete", { name: "cat.png" }));
    const s = data(await tool(t.access_token, "smileai_delete", { name: "v.mp4" }));
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    data(await tool(t.access_token, "confirm_action", { action_id: s.action_id }));
    expect(fake.calls.find((c) => c.url === "https://sm.test/api/delete")!.body).toEqual({ name: "cat.png" });
    expect(fake.calls.find((c) => c.url === "https://sm.test/api/sync")!.body).toEqual({ action: "tiky-delete-files", names: ["v.mp4"] });
    const q = data(await tool(t.access_token, "smileai_delete", { name: "dog.png" }));
    ai[1].size = 99;
    expect(err(await tool(t.access_token, "confirm_action", { action_id: q.action_id }))).toContain("changed or no longer exists");
  });
});
