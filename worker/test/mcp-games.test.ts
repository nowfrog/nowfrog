import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { SAVE_TRANSIT } from "../src/mcp/tools/games";
import { storedZip } from "../src/stored-zip";
import { connect, rpc, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json, share, unauthenticated, writes, type Call } from "./mcp-fake";
import { readStoredZip } from "./zip-read";

installFake();

const G1 = {
  id: "g1", title: "Hades", platform: "Switch", status: "playing", rating: 9, tags: ["Roguelikes"], startedDate: "2026-01-02",
  completedDate: "", addedDate: "2026-01-01", favorite: false, hidden: false, genres: ["Action"], playtime: { story: 22 },
  notes: "", format: "", _ts: 1000, futureField: "kept",
};
const G2 = { id: "g2", title: "Hades II", platform: "PC", status: "backlog", rating: 0, tags: [], _ts: 1000, saveFile: "hades2.zip" };
const G3 = { id: "g3", title: "Celeste", platform: "PC", status: "completed", rating: 0, tags: ["Roguelikes"], hidden: true, _ts: 1000 };

let games: Record<string, any>[] = [];
let tags: Record<string, any>[] = [];

function state() {
  return {
    games: games.map((g) => ({ id: g.id, timestamp: g._ts, data: g })),
    tags,
    screenshots: [{ id: "s1", game_id: "g1", filename: "g1_abcd1234.jpg", timestamp: 1 }],
    deletedGames: [], cursor: 5, full: true,
  };
}

const IGDB = {
  id: 1942, name: "The Witcher 3", summary: "Geralt.", cover: { image_id: "co1wyy" }, genres: [{ name: "RPG" }],
  platforms: [{ name: "PC (Microsoft Windows)", abbreviation: "PC" }, { name: "PlayStation 4", abbreviation: "PS4" }],
  involved_companies: [{ company: { name: "CD Projekt RED" }, developer: true, publisher: false }, { company: { name: "WB" }, developer: false, publisher: true }],
  first_release_date: 1431993600, time_to_beat: { normally: 180000, completely: 622800 },
};

function today(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Rome", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
}

beforeEach(() => {
  games = [G1, G2, G3].map((g) => structuredClone(g) as Record<string, any>);
  tags = [{ id: "t1", label: "Roguelikes", hidden: false, timestamp: 900 }, { id: "t2", label: "Couch", hidden: false, _ts: 900 }];
  fake.routes = (c) => {
    if (c.url === "https://hf.test/api/sync/state?since=0") return json(state());
    if (c.url === "https://hf.test/api/games" && c.method === "POST") return json({ success: true, timestamp: c.body.game._ts, accepted: true });
    if (c.url.startsWith("https://hf.test/api/games/") && c.method === "DELETE") return json({ success: true });
    if (c.url === "https://hf.test/api/igdb/search") return json([IGDB]);
    if (c.url === "https://hf.test/api/igdb/details") return json(IGDB);
    if (c.url === "https://hf.test/api/tags/batch") return json({ success: true });
    if (c.url.startsWith("https://hf.test/api/tags/") && c.method === "DELETE") return json({ success: true });
    if (c.url.startsWith("https://hf.test/api/saves/")) return json({ success: true });
    if (c.url === "https://hf.test/api/saves" && c.method === "POST") return json({ success: true, filename: (c.body as FormData).get("filename") });
    if (c.url === "https://hf.test/api/screenshots" && c.method === "POST") {
      const f = (c.body as FormData).get("filename");
      return json({ id: String(f).replace(/[^a-zA-Z0-9]/g, "_"), gameId: (c.body as FormData).get("gameId"), filename: f, timestamp: 1 }, 201);
    }
    if (c.url.startsWith("https://hf.test/api/screenshots/") && c.method === "DELETE") return json({ success: true });
    if (c.url === "https://hf.test/api/activity/batch") return json({ error: "Not found" }, 404);
    return undefined;
  };
});

function gamePuts() {
  return fake.calls.filter((c) => c.url === "https://hf.test/api/games" && c.method === "POST").map((c) => c.body.game);
}

describe("Games: access and reading", () => {
  it("refuses unauthenticated calls and lists the tools with their kinds", async () => {
    for (const n of ["games_list", "games_add", "games_update", "games_delete", "games_create_list"]) expect(await unauthenticated(n), n).toBe(401);
    const t = await connect();
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    for (const n of ["games_list", "games_search_igdb", "games_add", "games_update", "games_delete", "games_create_list",
      "games_rename_list", "games_set_list_hidden", "games_delete_list", "games_remove_save"]) expect(byName.has(n), n).toBe(true);
    expect(byName.get("games_list").annotations.readOnlyHint).toBe(true);
    expect(byName.get("games_delete").annotations.destructiveHint).toBe(true);
    expect(byName.get("games_delete_list").annotations.destructiveHint).toBe(true);
    expect(byName.get("games_update").annotations.destructiveHint).toBe(false);
    const none = err(await tool(t.access_token, "games_list"));
    expect(none).toContain("Share connections");
  });

  it("lists the library with the bearer token, filters and hides hidden games", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_list"));
    expect(fake.calls[0].headers.authorization).toBe("Bearer hf-tok");
    expect(d.games.map((g: any) => g.title)).toEqual(["Hades", "Hades II"]);
    expect(d.games[0]).toMatchObject({ id: "g1", status: "playing", rating: 9, lists: ["Roguelikes"], story_hours: 22 });
    expect(d.lists).toEqual(expect.arrayContaining([{ id: "t1", name: "Roguelikes", games: 2, hidden: false }]));
    expect(data(await tool(t.access_token, "games_list", { include_hidden: true, list: "roguelikes" })).games.map((g: any) => g.id)).toEqual(["g1", "g3"]);
    expect(data(await tool(t.access_token, "games_list", { status: "backlog" })).games.map((g: any) => g.id)).toEqual(["g2"]);
    expect(data(await tool(t.access_token, "games_list", { query: "hades ii" })).games.map((g: any) => g.id)).toEqual(["g2"]);
    expect(err(await tool(t.access_token, "games_list", { list: "nope" }))).toContain("Roguelikes");
    expect(err(await tool(t.access_token, "games_list", { status: "won" }))).toContain("Invalid arguments");
  });

  it("searches IGDB through the HalfFrog proxy", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_search_igdb", { query: "witcher" }));
    expect(fake.calls[0]).toMatchObject({ method: "POST", url: "https://hf.test/api/igdb/search", body: { query: "witcher" } });
    expect(d.results[0]).toMatchObject({ igdb_id: 1942, title: "The Witcher 3", year: 2015, platforms: ["PC", "PS4"] });
  });
});

describe("Games: adding and editing", () => {
  it("adds a game from IGDB with the web form's record", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_add", { igdb_id: 1942, status: "playing", lists: ["couch"], rating: 8.5 }));
    expect(d.added).toMatchObject({ title: "The Witcher 3", status: "playing" });
    expect(fake.calls.find((c) => c.url.endsWith("/api/igdb/details"))!.body).toEqual({ igdbId: 1942 });
    const [g] = gamePuts();
    expect(g).toMatchObject({
      title: "The Witcher 3", igdbId: 1942, platform: "PC", developer: "CD Projekt RED", publisher: "WB", genres: ["RPG"],
      releaseYear: 2015, releaseDate: "2015-05-19", summary: "Geralt.", coverUrl: "https://images.igdb.com/igdb/image/upload/t_cover_big/co1wyy.jpg",
      playtime: { story: 50, completionist: 173 }, status: "playing", rating: 8.5, tags: ["Couch"], startedDate: today(), addedDate: today(),
      completedDate: "", cover: "", favorite: false, hidden: false,
    });
    expect(g.id).toMatch(/^[0-9a-f-]{36}$/);
    expect(g._added).toBe(g._ts);
    // The activity route is missing on the live Worker: the add still succeeds.
    expect(fake.calls.some((c) => c.url.endsWith("/api/activity/batch"))).toBe(true);
  });

  it("refuses duplicates, unknown lists and empty titles", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "games_add", { title: "hades", platform: "switch" }))).toContain("already");
    expect(err(await tool(t.access_token, "games_add", { title: "New one", lists: ["Nope"] }))).toContain("games_create_list");
    expect(err(await tool(t.access_token, "games_add", {}))).toContain("title or an igdb_id");
    expect(gamePuts()).toHaveLength(0);
    data(await tool(t.access_token, "games_add", { title: "hades", platform: "switch", allow_duplicate: true }));
    expect(gamePuts()[0]).toMatchObject({ title: "hades", platform: "switch", status: "backlog", igdbId: null });
  });

  it("updates fields, status dates and lists, keeping unknown keys and a newer _ts", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_update", {
      game: "hades", status: "completed", rating: 10, add_to_lists: ["couch"], remove_from_lists: ["Roguelikes"], notes: "Great", story_hours: 25,
    }));
    expect(d.game).toMatchObject({ title: "Hades", status: "completed", rating: 10, lists: ["Couch"] });
    const [g] = gamePuts();
    expect(g).toMatchObject({ id: "g1", status: "completed", completedDate: today(), startedDate: "2026-01-02", rating: 10, notes: "Great", tags: ["Couch"], futureField: "kept", playtime: { story: 25 } });
    expect(g._ts).toBeGreaterThan(1000);
    expect(err(await tool(t.access_token, "games_update", { game: "had", favorite: true }))).toContain("Several games");
    expect(err(await tool(t.access_token, "games_update", { game: "g2", rating: 7.3 }))).toContain("half");
    expect(err(await tool(t.access_token, "games_update", { game: "g2" }))).toContain("Nothing to change");
  });

  it("reports a newer server copy instead of overwriting it", async () => {
    await share();
    const t = await connect();
    const base = fake.routes;
    fake.routes = (c) => (c.url === "https://hf.test/api/games" && c.method === "POST" ? json({ success: true, timestamp: 9e12, accepted: false }) : base(c));
    expect(err(await tool(t.access_token, "games_update", { game: "g2", favorite: true }))).toContain("newer");
  });
});

describe("Games: deleting and lists", () => {
  it("deletes a game only after confirm_action", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "games_delete", { game: "hades" }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toContain("Hades");
    expect(p.will_do).toContain("1 screenshot");
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    const del = writes().find((c) => c.method === "DELETE")!;
    expect(del.url).toMatch(/^https:\/\/hf\.test\/api\/games\/g1\?ts=\d+$/);
    expect(err(await tool(t.access_token, "games_delete", { game: "zelda" }))).toContain("No game");
  });

  it("acts on the confirmed game only: pinned by id and fingerprint", async () => {
    await share();
    const t = await connect();
    // Ambiguous: candidates with ids, nothing picked.
    const amb = err(await tool(t.access_token, "games_delete", { game: "had" }));
    expect(amb).toContain("g1");
    expect(amb).toContain("g2");
    // A game with the confirmed name appears meanwhile: the original id is deleted.
    const p1 = data(await tool(t.access_token, "games_delete", { game: "Hades" }));
    games.unshift({ ...structuredClone(G1), id: "g9" });
    data(await tool(t.access_token, "confirm_action", { action_id: p1.action_id }));
    expect(writes().filter((c) => c.method === "DELETE").map((c) => c.url.split("?")[0])).toEqual(["https://hf.test/api/games/g1"]);
    // Renamed between pending and confirm: refused.
    fake.calls = [];
    const p2 = data(await tool(t.access_token, "games_delete", { game: "g2" }));
    games = games.map((g) => (g.id === "g2" ? { ...g, title: "Hades 2", _ts: 2000 } : g));
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p2.action_id }))).toContain("changed or no longer exists");
    // Deleted between pending and confirm: a clean error.
    const p3 = data(await tool(t.access_token, "games_delete", { game: "Celeste" }));
    games = games.filter((g) => g.id !== "g3");
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p3.action_id }))).toContain("changed or no longer exists");
    expect(writes()).toHaveLength(0);
  });

  it("creates, renames, hides and deletes lists like the app", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "games_create_list", { name: "couch" }))).toContain("already");
    data(await tool(t.access_token, "games_create_list", { name: "Favourites 2026" }));
    const created = fake.calls.find((c) => c.url.endsWith("/api/tags/batch"))!.body.tags;
    expect(created).toEqual([expect.objectContaining({ label: "Favourites 2026", hidden: false })]);
    expect(created[0].id).toMatch(/^[0-9a-f-]{36}$/);

    fake.calls = [];
    data(await tool(t.access_token, "games_rename_list", { list: "Roguelikes", name: "Rogue-lites" }));
    expect(fake.calls.find((c) => c.url.endsWith("/api/tags/batch"))!.body.tags).toEqual([expect.objectContaining({ id: "t1", label: "Rogue-lites" })]);
    expect(gamePuts().map((g) => [g.id, g.tags])).toEqual([["g1", ["Rogue-lites"]], ["g3", ["Rogue-lites"]]]);

    fake.calls = [];
    data(await tool(t.access_token, "games_set_list_hidden", { list: "Couch", hidden: true }));
    expect(fake.calls.find((c) => c.url.endsWith("/api/tags/batch"))!.body.tags).toEqual([expect.objectContaining({ id: "t2", hidden: true })]);

    fake.calls = [];
    const p = data(await tool(t.access_token, "games_delete_list", { list: "Roguelikes" }));
    expect(p.will_do).toContain("2 games");
    expect(writes()).toHaveLength(0);
    // Renamed meanwhile: the confirmed list is gone as such, nothing is deleted.
    tags = tags.map((x) => (x.id === "t1" ? { ...x, label: "Roguelites!", timestamp: 950 } : x));
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    tags = tags.map((x) => (x.id === "t1" ? { ...x, label: "Roguelikes", timestamp: 900 } : x));
    const q = data(await tool(t.access_token, "games_delete_list", { list: "Roguelikes" }));
    data(await tool(t.access_token, "confirm_action", { action_id: q.action_id }));
    expect(writes().find((c) => c.method === "DELETE")!.url).toBe("https://hf.test/api/tags/t1");
    expect(gamePuts().map((g) => [g.id, g.tags])).toEqual([["g1", []], ["g3", []]]);
  });

  it("deletes a screenshot after confirmation, pinned to its id", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "games_delete_screenshot", { game: "g2" }))).toContain("no screenshots");
    const p = data(await tool(t.access_token, "games_delete_screenshot", { game: "Hades" }));
    expect(p.will_do).toContain("g1_abcd1234.jpg");
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect(writes()[0]).toMatchObject({ method: "DELETE", url: "https://hf.test/api/screenshots/s1" });
  });

  it("removes a save file after confirmation", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "games_remove_save", { game: "hades" }))).toContain("no save");
    const p = data(await tool(t.access_token, "games_remove_save", { game: "g2" }));
    expect(writes()).toHaveLength(0);
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect(writes()[0]).toMatchObject({ method: "DELETE", url: "https://hf.test/api/saves/g2?link=0&filename=hades2.zip" });
    expect(gamePuts()[0].saveFile).toBeUndefined();
  });
});

const enc = (t: string) => new TextEncoder().encode(t);
const b64 = (b: Uint8Array) => btoa(Array.from(b, (x) => String.fromCharCode(x)).join(""));

async function transitKeys(): Promise<string[]> {
  return (await env.BACKUP.list({ prefix: SAVE_TRANSIT })).objects.map((o) => o.key);
}

/** The multipart upload: its text fields and the file's bytes, name and type. */
async function upload(c: Call) {
  const form = c.body as FormData;
  const fields: Record<string, string> = {};
  form.forEach((v, k) => {
    if (typeof v === "string") fields[k] = v;
  });
  const file = form.get("file") as File;
  return { fields, bytes: new Uint8Array(await file.arrayBuffer()), name: file.name, type: file.type };
}

const uploads = (path: string) => fake.calls.filter((c) => c.url === `https://hf.test/${path}` && c.method === "POST");

describe("Games: save files", () => {
  it("are listed as a destructive confirm tool and a write screenshot tool", async () => {
    const t = await connect();
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    expect(byName.get("games_set_save").annotations.destructiveHint).toBe(true);
    expect(byName.get("games_add_screenshot").annotations).toMatchObject({ destructiveHint: false, readOnlyHint: false });
    expect(Object.keys(byName.get("games_set_save").inputSchema.properties)).toEqual(["game", "filename", "content_base64", "url"]);
  });

  it("wraps a bare save in a ZIP named after the original, uploads it only after confirmation and links it", async () => {
    await share();
    const t = await connect();
    const raw = enc("SRAM:" + "x".repeat(3000));
    const p = data(await tool(t.access_token, "games_set_save", { game: "hades", filename: "Hades.sav", content_base64: b64(raw) }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toBe('Attach Hades.sav (3 KB, packed in a ZIP) as the save file of "Hades" (id g1, Switch) on HalfFrog, stored as Hades (Switch).zip');
    expect(p.will_do).not.toContain("replacing");
    expect(writes()).toHaveLength(0);
    const staged = await transitKeys();
    expect(staged).toHaveLength(1);

    const done = data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect(done.result).toMatchObject({ game: "Hades", save_file: "Hades (Switch).zip", original: "Hades.sav" });
    const [up] = uploads("api/saves");
    expect(up.headers.authorization).toBe("Bearer hf-tok");
    const u = await upload(up);
    expect(u.fields).toEqual({ gameId: "g1", filename: "Hades (Switch).zip", link: "0" });
    expect(u).toMatchObject({ name: "Hades (Switch).zip", type: "application/zip" });
    const entries = readStoredZip(u.bytes);
    expect(entries.map((e) => e.name)).toEqual(["Hades.sav"]);
    expect([...entries[0].data]).toEqual([...raw]);
    const [g] = gamePuts();
    expect(g).toMatchObject({ id: "g1", saveFile: "Hades (Switch).zip", futureField: "kept" });
    expect(g._ts).toBeGreaterThan(1000);
    expect(await transitKeys()).toEqual([]);
  });

  it("uploads a ZIP as it is and says it replaces the current save", async () => {
    await share();
    const t = await connect();
    const zip = storedZip([{ name: "slot1.srm", data: enc("abc") }]);
    const p = data(await tool(t.access_token, "games_set_save", { game: "g2", filename: "backup.zip", content_base64: b64(zip) }));
    expect(p.will_do).toContain("Attach backup.zip (1 KB)");
    expect(p.will_do).not.toContain("packed");
    expect(p.will_do).toContain("replacing its current save hades2.zip");
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    const u = await upload(uploads("api/saves")[0]);
    expect([...u.bytes]).toEqual([...zip]);
    expect(u.fields.filename).toBe("Hades II (PC).zip");
    expect(gamePuts()[0]).toMatchObject({ id: "g2", saveFile: "Hades II (PC).zip" });
    // An empty archive is a ZIP too.
    const q = data(await tool(t.access_token, "games_set_save", { game: "g2", filename: "empty.zip", content_base64: b64(storedZip([])) }));
    expect(q.will_do).not.toContain("packed");
  });

  it("keeps the server's name and never shares a name with another game", async () => {
    await share();
    const t = await connect();
    games = games.map((g) => (g.id === "g3" ? { ...g, saveFile: "Hades (Switch).zip" } : g));
    const base = fake.routes;
    fake.routes = (c) => (c.url === "https://hf.test/api/saves" ? json({ success: true, filename: "save_g1.zip" }) : base(c));
    const p = data(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: b64(enc("1")) }));
    expect(p.will_do).toContain("stored as Hades (Switch) [g1].zip");
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    expect((await upload(uploads("api/saves")[0])).fields.filename).toBe("Hades (Switch) [g1].zip");
    expect(gamePuts()[0].saveFile).toBe("save_g1.zip");
  });

  it("fetches a file from an address, named after its path", async () => {
    await share();
    const t = await connect();
    const raw = enc("battery");
    const base = fake.routes;
    fake.routes = (c) => {
      if (c.url === "https://files.test/dl/Pok%C3%A9mon%20Emerald.sav?x=1") return new Response(raw);
      if (c.url === "https://files.test/missing.sav") return new Response("nope", { status: 404 });
      if (c.url === "https://files.test/big.sav") return new Response(new Uint8Array(10 * 1024 * 1024 + 1));
      return base(c);
    };
    const p = data(await tool(t.access_token, "games_set_save", { game: "g1", url: "https://files.test/dl/Pok%C3%A9mon%20Emerald.sav?x=1" }));
    expect(fake.calls.find((c) => c.url.startsWith("https://files.test/"))!.headers.authorization).toBeUndefined();
    expect(p.will_do).toContain("Attach Pokémon Emerald.sav (1 KB, packed in a ZIP)");
    data(await tool(t.access_token, "confirm_action", { action_id: p.action_id }));
    const entries = readStoredZip((await upload(uploads("api/saves")[0])).bytes);
    expect(entries.map((e) => e.name)).toEqual(["Pokémon Emerald.sav"]);
    expect([...entries[0].data]).toEqual([...raw]);
    // filename wins over the path
    const q = data(await tool(t.access_token, "games_set_save", { game: "g1", url: "https://files.test/dl/Pok%C3%A9mon%20Emerald.sav?x=1", filename: "emerald.srm" }));
    expect(q.will_do).toContain("Attach emerald.srm");
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", url: "https://files.test/missing.sav" }))).toContain("answered 404");
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", url: "https://files.test/big.sav" }))).toMatch(/over 10 MB/);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", url: "ftp://files.test/a.sav" }))).toMatch(/http/);
  });

  it("refuses files over 10 MB, bad arguments and unknown games without staging anything", async () => {
    await share();
    const t = await connect();
    const big = "A".repeat(Math.ceil((10 * 1024 * 1024 + 10) / 3) * 4);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", filename: "big.sav", content_base64: big }))).toMatch(/at most 10 MB/);
    const x = b64(enc("x"));
    expect(err(await tool(t.access_token, "games_set_save", { game: "zelda", filename: "a.sav", content_base64: x }))).toContain("No game");
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: x, url: "https://files.test/a.sav" }))).toMatch(/either/);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav" }))).toMatch(/either/);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", content_base64: x }))).toMatch(/filename is required/);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: "not base64!" }))).toMatch(/base64/);
    expect(err(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: "" }))).toMatch(/empty/);
    expect(await transitKeys()).toEqual([]);
    expect(writes().filter((c) => c.url.startsWith("https://hf.test/"))).toHaveLength(0);
    // A request too big even for a file is refused before parsing.
    const r = await rpc(t.access_token, "tools/call", { name: "games_set_save", arguments: { game: "g1", filename: "x.sav", content_base64: "A".repeat(15_000_000) } });
    expect(r.status).toBe(413);
  });

  it("acts on the confirmed game only and drops the staged file either way", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: b64(enc("1")) }));
    games = games.map((g) => (g.id === "g1" ? { ...g, title: "Hades (renamed)", _ts: 2000 } : g));
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    expect(uploads("api/saves")).toHaveLength(0);
    expect(gamePuts()).toHaveLength(0);
    expect(await transitKeys()).toEqual([]);
  });

  it("sweeps staged files older than an hour when preparing another", async () => {
    await share();
    const t = await connect();
    await env.BACKUP.put(SAVE_TRANSIT + "old", "x", { customMetadata: { staged: String(Date.now() - 2 * 60 * 60_000) } });
    await env.BACKUP.put(SAVE_TRANSIT + "recent", "x", { customMetadata: { staged: String(Date.now() - 5 * 60_000) } });
    data(await tool(t.access_token, "games_set_save", { game: "g1", filename: "a.sav", content_base64: b64(enc("1")) }));
    const keys = await transitKeys();
    expect(keys).not.toContain(SAVE_TRANSIT + "old");
    expect(keys).toContain(SAVE_TRANSIT + "recent");
    expect(keys).toHaveLength(2);
    for (const k of keys) await env.BACKUP.delete(k);
  });
});

describe("Games: screenshots", () => {
  const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 1, 2, 3]);

  async function hash8(b: Uint8Array): Promise<string> {
    const d = new Uint8Array(await crypto.subtle.digest("SHA-256", b));
    return Array.from(d, (x) => x.toString(16).padStart(2, "0")).join("").slice(0, 8);
  }

  it("uploads an image named by its content, like the app, without a thumbnail", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_add_screenshot", { game: "Hades", content_base64: b64(PNG) }));
    const name = `g1_${await hash8(PNG)}.png`;
    expect(d).toMatchObject({ game: "Hades", screenshot: name, bytes: PNG.length });
    const ups = uploads("api/screenshots");
    expect(ups).toHaveLength(1);
    const u = await upload(ups[0]);
    expect(u.fields).toEqual({ gameId: "g1", filename: name });
    expect(u).toMatchObject({ name, type: "image/png" });
    expect([...u.bytes]).toEqual([...PNG]);
    expect(uploads("api/thumbs")).toHaveLength(0);
  });

  it("fetches an address, reports a duplicate and refuses what is not JPEG, PNG or WebP", async () => {
    await share();
    const t = await connect();
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
    const name = `g1_${await hash8(jpeg)}.jpg`;
    const base = fake.routes;
    fake.routes = (c) => (c.url === "https://img.test/shot" ? new Response(jpeg) : c.url === "https://img.test/a.gif" ? new Response(enc("GIF89a....")) : base(c));
    expect(data(await tool(t.access_token, "games_add_screenshot", { game: "g1", url: "https://img.test/shot" })).screenshot).toBe(name);
    const webp = enc("RIFF\u0000\u0000\u0000\u0000WEBPVP8 ");
    expect(data(await tool(t.access_token, "games_add_screenshot", { game: "g1", content_base64: b64(webp) })).screenshot).toMatch(/^g1_[0-9a-f]{8}\.webp$/);
    expect(err(await tool(t.access_token, "games_add_screenshot", { game: "g1", url: "https://img.test/a.gif" }))).toMatch(/JPEG, PNG or WebP/);
    expect(err(await tool(t.access_token, "games_add_screenshot", { game: "g1" }))).toMatch(/either/);
    fake.calls = [];
    const shot = { id: "s2", game_id: "g1", filename: name, timestamp: 2 };
    fake.routes = (c) => (c.url === "https://hf.test/api/sync/state?since=0" ? json({ ...state(), screenshots: [shot] }) : base(c));
    expect(data(await tool(t.access_token, "games_add_screenshot", { game: "g1", content_base64: b64(jpeg) }))).toMatchObject({ already_there: true });
    expect(uploads("api/screenshots")).toHaveLength(0);
  });
});
