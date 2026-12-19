import { readCapped } from "../../http";
import { safeFilename, SAVED_FILE_MAX_BYTES } from "../../saved";
import { isZip, storedZip } from "../../stored-zip";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema, type PropSchema } from "../validate";
import { callService, changedSince, fingerprint, limitProp, localDay, matches, norm, num, pickOne, stripHTML, target, uuid } from "./backend";
import { decodeBase64 } from "./saved";

/**
 * Games (HalfFrog): the same Worker routes and records the app's GamesStore + HalfFrogAdapter send. A game is the
 * raw JSON object the server stores, so keys this file does not know survive every edit; `_ts` is the
 * last-writer-wins clock and always moves forward.
 */

type Game = Record<string, any>;
interface Tag { id: string; label: string; hidden: boolean; _ts?: number }
interface Shot { id: string; game_id: string; filename: string; timestamp?: number }
interface GState { games: Game[]; tags: Tag[]; screenshots: Shot[] }

const STATUSES = ["backlog", "playing", "completed"];
/** HalfFrogMerge.clockToleranceMs: the server clamps times further ahead than this. */
const CLOCK_TOLERANCE_MS = 60_000;

export async function gamesState(ctx: ToolCtx): Promise<GState> {
  const r = await callService<any>(ctx, "halffrog", "api/sync/state", { query: { since: 0 } });
  const games = (Array.isArray(r?.games) ? r.games : []).map((row: any) => {
    const g: Game = { ...(row?.data && typeof row.data === "object" ? row.data : {}) };
    if (typeof g.id !== "string" || !g.id) g.id = String(row?.id ?? "");
    const ts = num(row?.timestamp) ?? num(g._ts);
    if (ts !== undefined) g._ts = ts;
    return g;
  }).filter((g: Game) => g.id);
  const tags = (Array.isArray(r?.tags) ? r.tags : []).map((t: any) => ({
    id: String(t?.id ?? ""), label: String(t?.label ?? ""), hidden: t?.hidden === true || t?.hidden === 1, _ts: num(t?._ts) ?? num(t?.timestamp),
  })).filter((t: Tag) => t.id && t.label);
  const screenshots = (Array.isArray(r?.screenshots) ? r.screenshots : []).map((s: any) => ({
    id: String(s?.id ?? ""), game_id: String(s?.game_id ?? ""), filename: String(s?.filename ?? ""), timestamp: num(s?.timestamp),
  })).filter((s: Shot) => s.id && s.filename);
  return { games, tags, screenshots };
}

function tagsOf(g: Game): string[] {
  return Array.isArray(g.tags) ? g.tags.filter((t: unknown): t is string => typeof t === "string") : [];
}

function hours(g: Game, k: string): number | undefined {
  const v = num(g.playtime?.[k]);
  return v ? Math.round(v) : undefined;
}

function gameOut(g: Game) {
  const rating = num(g.rating) ?? 0;
  return {
    id: g.id, title: g.title, platform: g.platform || undefined, status: g.status || "backlog", rating: rating > 0 ? rating : undefined,
    favorite: g.favorite === true || undefined, hidden: g.hidden === true || undefined, lists: tagsOf(g),
    started: g.startedDate || undefined, completed: g.completedDate || undefined, added: g.addedDate || undefined,
    release_year: num(g.releaseYear) || undefined, genres: Array.isArray(g.genres) && g.genres.length ? g.genres : undefined,
    developer: g.developer || undefined, format: g.format || undefined,
    story_hours: hours(g, "story"), sides_hours: hours(g, "storySides"), completionist_hours: hours(g, "completionist"),
    notes: stripHTML(g.notes, 300), has_save: g.saveFile ? true : undefined,
  };
}

export function findGame(games: Game[], ref: string): Game {
  return pickOne(games, ref, {
    id: (g) => String(g.id), name: (g) => String(g.title ?? ""), what: "game", hint: "Use games_list to search.",
    fields: (g) => [g.platform],
  });
}

const gameFp = (g: Game) => fingerprint(g.title, g.platform, g._ts);

/** The pinned game, or the "changed since" error. */
function pinnedGame(games: Game[], a: Record<string, any>): Game {
  const t = target(a);
  const g = games.find((x) => x.id === t.id);
  if (!g || gameFp(g) !== t.fp) throw changedSince("game");
  return g;
}

function findTag(tags: Tag[], ref: string): Tag {
  const t = tags.find((x) => x.id === ref) ?? tags.find((x) => norm(x.label) === norm(ref));
  if (!t) throw new ToolError(`No list "${ref}". Lists: ${tags.map((x) => x.label).join(", ") || "none"}. Create one with games_create_list.`);
  return t;
}

/** Existing list labels, spelled as stored. */
function labels(tags: Tag[], refs: string[]): string[] {
  return refs.map((r) => findTag(tags, r).label);
}

/** GamesStore.nextTs: later than the stored one, never further ahead of now than the server accepts. */
export function nextTs(old: number | undefined, now: number): number {
  if (old === undefined || old < now) return now;
  return Math.min(old + 1, now + CLOCK_TOLERANCE_MS - 1);
}

/** GamesStore.applyStatusDates: completing without a date means today; first time playing sets the start. */
function applyStatusDates(g: Game, old: string | null, today: string): void {
  if (g.status === "completed" && !g.completedDate) g.completedDate = today;
  if (g.status === "playing" && !g.startedDate && old !== "playing") g.startedDate = today;
}

function checkRating(r: number | undefined): void {
  if (r !== undefined && Math.round(r * 2) !== r * 2) throw new ToolError("Rating must be a whole or half point (0–10)");
}

async function putGame(ctx: ToolCtx, g: Game): Promise<void> {
  const r = await callService<any>(ctx, "halffrog", "api/games", { method: "POST", body: { game: g } });
  if (r?.success === false) {
    throw new ToolError(r.rejected === "deleted" ? `"${g.title}" was deleted on HalfFrog meanwhile.` : `HalfFrog refused the change: ${String(r.rejected ?? "not stored").slice(0, 100)}`);
  }
  if (r?.accepted === false) throw new ToolError(`HalfFrog has a newer version of "${g.title}" (edited elsewhere just now). Read it again with games_list and retry.`);
}

type Ev = { kind: string; value?: number };

/** The app's activity events, mirrored to the patched Worker; the live one has no route (404) and that is fine. */
async function logActivity(ctx: ToolCtx, g: Game, kinds: Ev[]): Promise<void> {
  if (!kinds.length) return;
  const at = ctx.now.getTime();
  const events = kinds.map((k) => ({
    id: uuid(), section: "games", kind: k.kind, itemId: String(g.id), title: String(g.title ?? ""), at, value: k.value ?? null, timestamp: at,
  }));
  await callService(ctx, "halffrog", "api/activity/batch", { method: "POST", body: { events } }).catch(() => null);
}

function statusEvent(old: string, now: string): Ev[] {
  if (old === now) return [];
  return [{ kind: now === "playing" ? "started" : now === "completed" ? "completed" : "shelved" }];
}

function platformNames(d: any): string[] {
  return (Array.isArray(d?.platforms) ? d.platforms : []).map((p: any) => [p?.abbreviation, p?.name].find((x) => typeof x === "string" && x)).filter(Boolean);
}

/** IGDBGame.apply + applyTimeToBeat. */
function applyIGDB(g: Game, d: any): void {
  g.title = d.name ?? g.title;
  g.igdbId = d.id;
  const companies: any[] = Array.isArray(d.involved_companies) ? d.involved_companies : [];
  g.developer = companies.filter((c) => c?.developer === true).map((c) => c?.company?.name).filter(Boolean).join(", ");
  g.publisher = companies.filter((c) => c?.publisher === true).map((c) => c?.company?.name).filter(Boolean).join(", ");
  const platforms = platformNames(d);
  if (platforms[0]) g.platform = platforms[0];
  g.genres = (Array.isArray(d.genres) ? d.genres : []).map((x: any) => x?.name).filter(Boolean);
  if (typeof d.first_release_date === "number") {
    const date = new Date(d.first_release_date * 1000);
    g.releaseYear = date.getUTCFullYear();
    g.releaseDate = date.toISOString().slice(0, 10);
  }
  g.summary = d.summary ?? "";
  if (d.cover?.image_id) g.coverUrl = `https://images.igdb.com/igdb/image/upload/t_cover_big/${d.cover.image_id}.jpg`;
  const t = d.time_to_beat;
  if (t) {
    const p: Record<string, number> = g.playtime && typeof g.playtime === "object" ? { ...g.playtime } : {};
    if ((num(t.normally) ?? 0) > 0) p.story = Math.round(t.normally / 3600);
    if ((num(t.completely) ?? 0) > 0) p.completionist = Math.round(t.completely / 3600);
    g.playtime = Object.keys(p).length ? p : null;
  }
}

/** GameRecord.new: the record the web form creates. */
function newGame(id: string, title: string, nowMs: number, today: string): Game {
  return {
    id, igdbId: null, title, platform: "", releaseYear: 0, developer: "", publisher: "", genres: [], status: "backlog", format: "",
    rating: 0, playtime: null, summary: "", notes: "", coverUrl: "", cover: "", saveFile: "", favorite: false, hidden: false, tags: [],
    releaseDate: "", addedDate: today, startedDate: "", completedDate: "", _added: nowMs, _ts: nowMs,
  };
}

export const gameRef: PropSchema = { type: "string", maxLength: 150, description: "Game id or title (from games_list)" };
const dateOrEmpty: PropSchema = { type: "string", maxLength: 10, pattern: "^(\\d{4}-\\d{2}-\\d{2})?$", description: "YYYY-MM-DD; empty string clears" };
const listArray: PropSchema = { type: "array", items: { type: "string", maxLength: 80 }, maxItems: 20 };
const hoursProp: PropSchema = { type: "integer", minimum: 0, maximum: 10_000, description: "Expected hours (IGDB time to beat), not time played (games_log_session); 0 clears" };

// MARK: Reading

const gamesList: Tool = {
  name: "games_list",
  title: "Games: library",
  description: "Andrea's video games (HalfFrog): filter by status (backlog, playing, completed), list, text (title/platform/developer), favourites or unrated completed games; playing first, then most recently changed. Returns ids for games_update / games_delete and every list with its count. story_hours / sides_hours / completionist_hours are the expected time to beat; time actually played is in games_play_time. Hidden games are left out unless include_hidden. Not for finding new games to add (games_search_igdb).",
  input: schema({
    status: { type: "string", enum: STATUSES },
    list: { type: "string", maxLength: 80, description: "A list (tag) name or id" },
    query: { type: "string", maxLength: 100 },
    favorite: { type: "boolean" },
    unrated: { type: "boolean", description: "Only completed games without a rating (the app's Rate Unrated)" },
    include_hidden: { type: "boolean" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const s = await gamesState(ctx);
    let games = s.games;
    if (!a.include_hidden) games = games.filter((g) => g.hidden !== true);
    if (a.list) {
      const label = findTag(s.tags, a.list).label;
      games = games.filter((g) => tagsOf(g).includes(label));
    }
    if (a.status) games = games.filter((g) => (STATUSES.includes(g.status) ? g.status : "backlog") === a.status);
    if (a.favorite !== undefined) games = games.filter((g) => (g.favorite === true) === a.favorite);
    if (a.unrated) games = games.filter((g) => g.status === "completed" && !((num(g.rating) ?? 0) > 0));
    games = games.filter((g) => matches(a.query, g.title, g.platform, g.developer, g.publisher));
    games.sort((x, y) => Number(y.status === "playing") - Number(x.status === "playing") || (num(y._ts) ?? 0) - (num(x._ts) ?? 0)
      || String(x.title).localeCompare(String(y.title)));
    return {
      total: games.length, games: games.slice(0, a.limit ?? 25).map(gameOut),
      lists: s.tags.map((t) => ({ id: t.id, name: t.label, games: s.games.filter((g) => tagsOf(g).includes(t.label)).length, hidden: t.hidden })),
    };
  },
};

const gamesSearch: Tool = {
  name: "games_search_igdb",
  title: "Games: search IGDB",
  description: "Searches IGDB (through HalfFrog) for a game to add; returns igdb_id, title, year and platforms for games_add. Not for Andrea's own library (games_list).",
  input: schema({ query: { type: "string", minLength: 1, maxLength: 100 } }, ["query"]),
  kind: "read",
  async run(ctx, a) {
    const r = await callService<any>(ctx, "halffrog", "api/igdb/search", { method: "POST", body: { query: a.query } });
    if (!Array.isArray(r)) throw new ToolError("The IGDB search failed. Try again later.");
    return {
      results: r.slice(0, 10).map((d: any) => ({
        igdb_id: d.id, title: d.name, year: typeof d.first_release_date === "number" ? new Date(d.first_release_date * 1000).getUTCFullYear() : undefined,
        platforms: platformNames(d), summary: stripHTML(d.summary, 200),
      })),
    };
  },
};

// MARK: Adding and editing

const gamesAdd: Tool = {
  name: "games_add",
  title: "Games: add a game",
  description: "Adds a game to HalfFrog, filled from IGDB when igdb_id is given (title, platform, developer, cover, time to beat), like the app's form. Status defaults to backlog; lists must already exist. Refuses a game already in the library with the same title and platform unless allow_duplicate. Not for editing an existing game (games_update).",
  input: schema({
    igdb_id: { type: "integer", minimum: 1, maximum: 100_000_000, description: "From games_search_igdb" },
    title: { type: "string", maxLength: 200, description: "Required without igdb_id; overrides IGDB's title" },
    platform: { type: "string", maxLength: 80 },
    status: { type: "string", enum: STATUSES },
    rating: { type: "number", minimum: 0, maximum: 10, description: "0–10 in half points" },
    favorite: { type: "boolean" },
    lists: listArray,
    notes: { type: "string", maxLength: 5000 },
    format: { type: "string", maxLength: 40, description: "e.g. Physical, Digital" },
    started_date: dateOrEmpty,
    completed_date: dateOrEmpty,
    allow_duplicate: { type: "boolean" },
  }),
  kind: "write",
  async run(ctx, a) {
    if (!a.title && !a.igdb_id) throw new ToolError("Give a title or an igdb_id (from games_search_igdb).");
    checkRating(a.rating);
    const s = await gamesState(ctx);
    const tags = labels(s.tags, a.lists ?? []);
    const today = await localDay(ctx);
    const g = newGame(uuid(), "", ctx.now.getTime(), today);
    if (a.igdb_id) {
      const d = await callService<any>(ctx, "halffrog", "api/igdb/details", { method: "POST", body: { igdbId: a.igdb_id } });
      if (!d || typeof d !== "object" || !d.id) throw new ToolError(`IGDB has no game ${a.igdb_id}`);
      applyIGDB(g, d);
    }
    if (a.title) g.title = a.title;
    g.title = String(g.title ?? "").trim();
    if (!g.title) throw new ToolError("Title is required");
    if (a.platform !== undefined) g.platform = a.platform;
    if (a.status) g.status = a.status;
    if (a.rating !== undefined) g.rating = a.rating;
    if (a.favorite !== undefined) g.favorite = a.favorite;
    if (a.notes !== undefined) g.notes = a.notes;
    if (a.format !== undefined) g.format = a.format;
    if (a.started_date !== undefined) g.startedDate = a.started_date;
    if (a.completed_date !== undefined) g.completedDate = a.completed_date;
    g.tags = tags;
    const dup = s.games.find((x) => norm(x.title) === norm(g.title) && norm(x.platform) === norm(g.platform));
    if (dup && !a.allow_duplicate) {
      throw new ToolError(`"${dup.title}"${dup.platform ? ` (${dup.platform})` : ""} is already in the library (id ${dup.id}). Pass allow_duplicate: true to add it anyway.`);
    }
    applyStatusDates(g, null, today);
    await putGame(ctx, g);
    const events: Ev[] = [{ kind: "created" }];
    if (g.status === "playing") events.push({ kind: "started" });
    if (g.status === "completed" && g.completedDate === today) events.push({ kind: "completed" });
    if (g.rating > 0) events.push({ kind: "rated", value: g.rating });
    await logActivity(ctx, g, events);
    return { added: gameOut(g) };
  },
};

const UPDATE_FIELDS: Record<string, string> = {
  title: "title", platform: "platform", status: "status", rating: "rating", favorite: "favorite", hidden: "hidden", notes: "notes",
  summary: "summary", format: "format", developer: "developer", publisher: "publisher", genres: "genres", release_year: "releaseYear",
  release_date: "releaseDate", started_date: "startedDate", completed_date: "completedDate", completed_estimated: "completedDateEstimated",
  added_date: "addedDate", cover_url: "coverUrl",
};
const HOURS: Record<string, string> = { story_hours: "story", sides_hours: "storySides", completionist_hours: "completionist" };

const gamesUpdate: Tool = {
  name: "games_update",
  title: "Games: edit a game",
  description: "Changes a game in HalfFrog: status (playing stamps the start date, completed the completion date), rating 0–10 in half points (0 clears), favourite, hidden, notes, platform, dates, EXPECTED hours (time to beat: never time played, which is games_log_session), cover link, and its lists (add_to_lists / remove_from_lists). Only the fields given change. Not for creating games (games_add) or deleting them (games_delete).",
  input: schema({
    game: gameRef,
    title: { type: "string", minLength: 1, maxLength: 200 },
    platform: { type: "string", maxLength: 80 },
    status: { type: "string", enum: STATUSES },
    rating: { type: "number", minimum: 0, maximum: 10 },
    favorite: { type: "boolean" },
    hidden: { type: "boolean", description: "Hide from the library grid (shown again with false)" },
    notes: { type: "string", maxLength: 5000 },
    summary: { type: "string", maxLength: 5000 },
    format: { type: "string", maxLength: 40 },
    developer: { type: "string", maxLength: 200 },
    publisher: { type: "string", maxLength: 200 },
    genres: { type: "array", items: { type: "string", maxLength: 60 }, maxItems: 10 },
    release_year: { type: "integer", minimum: 0, maximum: 3000 },
    release_date: dateOrEmpty,
    started_date: dateOrEmpty,
    completed_date: dateOrEmpty,
    completed_estimated: { type: "boolean", description: "The completion date is only known to the month" },
    added_date: dateOrEmpty,
    story_hours: hoursProp,
    sides_hours: hoursProp,
    completionist_hours: hoursProp,
    cover_url: { type: "string", maxLength: 500, pattern: "^(https://\\S+)?$", description: "An https image link (IGDB); empty clears" },
    add_to_lists: listArray,
    remove_from_lists: listArray,
  }, ["game"]),
  kind: "write",
  async run(ctx, a) {
    if (Object.keys(a).filter((k) => k !== "game").length === 0) throw new ToolError("Nothing to change: give at least one field.");
    checkRating(a.rating);
    const s = await gamesState(ctx);
    const old = findGame(s.games, a.game);
    const g: Game = structuredClone(old);
    for (const [arg, key] of Object.entries(UPDATE_FIELDS)) {
      if (a[arg] === undefined) continue;
      // Absent on most records: written only when it carries information or was already there (GameRecord).
      if (key === "completedDateEstimated" && !a[arg] && g[key] === undefined) continue;
      g[key] = a[arg];
    }
    if (typeof g.title === "string") g.title = g.title.trim();
    const hoursGiven = Object.keys(HOURS).filter((k) => a[k] !== undefined);
    if (hoursGiven.length) {
      const p: Record<string, number> = g.playtime && typeof g.playtime === "object" ? { ...g.playtime } : {};
      for (const k of hoursGiven) {
        if (a[k] > 0) p[HOURS[k]] = a[k];
        else delete p[HOURS[k]];
      }
      g.playtime = Object.values(p).some((v) => (num(v) ?? 0) > 0) ? p : null;
    }
    let tags = tagsOf(g);
    if (a.add_to_lists?.length) for (const l of labels(s.tags, a.add_to_lists)) if (!tags.includes(l)) tags.push(l);
    if (a.remove_from_lists?.length) {
      const drop = new Set(a.remove_from_lists.map((r: string) => norm(s.tags.find((t) => t.id === r)?.label ?? r)));
      tags = tags.filter((t) => !drop.has(norm(t)));
    }
    g.tags = tags;
    const today = await localDay(ctx);
    const oldStatus = STATUSES.includes(old.status) ? old.status : "backlog";
    applyStatusDates(g, oldStatus, today);
    g._ts = nextTs(num(old._ts), ctx.now.getTime());
    await putGame(ctx, g);
    const events = statusEvent(oldStatus, STATUSES.includes(g.status) ? g.status : "backlog");
    if (num(g.rating) !== num(old.rating) && (num(g.rating) ?? 0) > 0) events.push({ kind: "rated", value: num(g.rating) });
    await logActivity(ctx, g, events.length ? events : [{ kind: "edited" }]);
    return { game: gameOut(g) };
  },
};

// MARK: Deleting

const gamesDelete: Tool = {
  name: "games_delete",
  title: "Games: delete a game",
  description: "Prepares deleting a game from HalfFrog for good, with its screenshots, cover copy and save file on the server. Returns a pending action; it runs only through confirm_action after Andrea says yes. To only take a game out of view use games_update hidden: true.",
  input: schema({ game: gameRef }, ["game"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await gamesState(ctx);
    const g = findGame(s.games, a.game);
    const shots = s.screenshots.filter((x) => x.game_id === g.id).length;
    const extra = [shots ? `its ${shots} screenshot${shots === 1 ? "" : "s"}` : "", g.cover ? "its cover copy" : "", g.saveFile ? `its save file ${g.saveFile}` : ""].filter(Boolean);
    return {
      summary: `Delete the game "${g.title}" (id ${g.id}${g.platform ? `, ${g.platform}` : ""}, ${g.status ?? "backlog"}) from HalfFrog for good${extra.length ? `, with ${extra.join(", ")}` : ""}`,
      args: { target: { id: g.id, fp: gameFp(g) } },
    };
  },
  async run(ctx, a) {
    const g = pinnedGame((await gamesState(ctx)).games, a);
    const r = await callService<any>(ctx, "halffrog", `api/games/${encodeURIComponent(g.id)}`, { method: "DELETE", query: { ts: ctx.now.getTime() } });
    if (r?.success === false && r.rejected === "newer") throw new ToolError(`"${g.title}" was edited elsewhere after this request; nothing was deleted.`);
    await logActivity(ctx, g, [{ kind: "deleted" }]);
    return { deleted: g.id, title: g.title };
  },
};

const gamesRemoveSave: Tool = {
  name: "games_remove_save",
  title: "Games: remove a save file",
  description: "Prepares removing a game's uploaded save file (zip) from HalfFrog. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ game: gameRef }, ["game"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const g = findGame((await gamesState(ctx)).games, a.game);
    if (!g.saveFile) throw new ToolError(`"${g.title}" has no save file.`);
    return { summary: `Delete the save file ${g.saveFile} of "${g.title}" (id ${g.id}) from HalfFrog`, args: { target: { id: g.id, fp: gameFp(g) } } };
  },
  async run(ctx, a) {
    const g = pinnedGame((await gamesState(ctx)).games, a);
    if (!g.saveFile) throw changedSince("game");
    await callService(ctx, "halffrog", `api/saves/${encodeURIComponent(g.id)}`, { method: "DELETE", query: { link: "0", filename: g.saveFile } });
    const next: Game = { ...g, _ts: nextTs(num(g._ts), ctx.now.getTime()) };
    delete next.saveFile;
    await putGame(ctx, next);
    return { game: g.title, removed: g.saveFile };
  },
};

const gamesDeleteShot: Tool = {
  name: "games_delete_screenshot",
  title: "Games: delete a screenshot",
  description: "Prepares deleting one screenshot of a game from HalfFrog. With several screenshots pass its file name (they are listed in the error otherwise). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ game: gameRef, screenshot: { type: "string", maxLength: 200, description: "Screenshot file name" } }, ["game"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await gamesState(ctx);
    const g = findGame(s.games, a.game);
    const shots = s.screenshots.filter((x) => x.game_id === g.id);
    if (!shots.length) throw new ToolError(`"${g.title}" has no screenshots.`);
    const shot = a.screenshot ? shots.find((x) => x.filename === a.screenshot) : shots.length === 1 ? shots[0] : undefined;
    if (!shot) throw new ToolError(`Pass screenshot: one of ${shots.map((x) => x.filename).join(", ")}.`);
    return { summary: `Delete the screenshot ${shot.filename} of "${g.title}" from HalfFrog`, args: { target: { id: shot.id, fp: fingerprint(shot.filename, shot.game_id) } } };
  },
  async run(ctx, a) {
    const t = target(a);
    const shot = (await gamesState(ctx)).screenshots.find((x) => x.id === t.id);
    if (!shot || fingerprint(shot.filename, shot.game_id) !== t.fp) throw changedSince("screenshot");
    await callService(ctx, "halffrog", `api/screenshots/${encodeURIComponent(shot.id)}`, { method: "DELETE" });
    return { deleted: shot.filename };
  },
};

// MARK: Files (save files, screenshots)

/** SaveFileName.clean (sync-core.js saveFileName): `:` becomes " - ", slashes "-", reserved characters go. */
function cleanName(text: string): string {
  const chars = Array.from(text);
  let out = "";
  let i = 0;
  while (i < chars.length) {
    const c = chars[i];
    if (c === ":") {
      out = out.replace(/\s+$/u, "") + " - ";
      i++;
      while (i < chars.length && /^\s$/u.test(chars[i])) i++;
      continue;
    }
    if (c === "\\" || c === "/") {
      out += "-";
      i++;
      while (i < chars.length && (chars[i] === "\\" || chars[i] === "/")) i++;
      continue;
    }
    if ('*?"<>|'.includes(c) || c.charCodeAt(0) < 0x20) {
      i++;
      continue;
    }
    out += c;
    i++;
  }
  return out.replace(/\s+/gu, " ").replace(/^ +| +$/g, "");
}

const stripTrailingDotsAndSpaces = (s: string) => s.replace(/[. ]+$/, "");

/** SaveFileName.make: "<title> (<platform>).zip", the title cut to 75 characters at a word, "Salvataggio" when empty. */
export function saveFileName(title: string, platform: string): string {
  let t = cleanName(title);
  const cs = Array.from(t);
  if (cs.length > 75) {
    const cut = cs.slice(0, 75);
    const space = cut.lastIndexOf(" ");
    t = (space > 20 ? cut.slice(0, space) : cut).join("");
  }
  t = stripTrailingDotsAndSpaces(t) || "Salvataggio";
  const p = stripTrailingDotsAndSpaces(cleanName(platform));
  return p ? `${t} (${p}).zip` : `${t}.zip`;
}

/** SaveFileName.unique: two games must never share one stored save (deleting one would delete the other's). */
export function uniqueSaveFileName(title: string, platform: string, gameId: string, taken: Set<string>): string {
  const base = saveFileName(title, platform);
  if (!taken.has(base)) return base;
  const tag = Array.from(gameId).filter((c) => /^[\p{L}\p{N}]$/u.test(c)).slice(0, 6).join("");
  return `${base.slice(0, -4)} [${tag || "2"}].zip`;
}

function saveNameFor(games: Game[], g: Game): string {
  const taken = new Set(games.filter((x) => x.id !== g.id).map((x) => x.saveFile).filter((f): f is string => typeof f === "string" && !!f));
  return uniqueSaveFileName(String(g.title ?? ""), String(g.platform ?? ""), String(g.id), taken);
}

const FILE_MAX = SAVED_FILE_MAX_BYTES;
/** 10 MB decoded is at most this many base64 characters. */
const FILE_MAX_BASE64 = Math.ceil(FILE_MAX / 3) * 4;
const FETCH_TIMEOUT_MS = 30_000;
const UPLOAD_TIMEOUT_MS = 60_000;
/** Save files wait here between games_set_save and confirm_action (pending args stay small). */
export const SAVE_TRANSIT = "games/save-transit/";
const TRANSIT_TTL_MS = 60 * 60_000;

const sizeText = (n: number) => (n < 1024 * 1024 ? `${Math.max(1, Math.round(n / 1024))} KB` : `${(n / (1024 * 1024)).toFixed(1)} MB`);

interface InFile { bytes: Uint8Array; filename: string }

/** The file of a games_set_save / games_add_screenshot call: content_base64 or url (exactly one), at most 10 MB. */
async function inputFile(ctx: ToolCtx, a: Record<string, any>, tool: string, o: { nameRequired: boolean; fallback: string }): Promise<InFile> {
  const hasContent = typeof a.content_base64 === "string";
  if (hasContent === (typeof a.url === "string")) throw new ToolError("Give either content_base64 (with filename) or url, not both.");
  const given = typeof a.filename === "string" && a.filename.trim() ? safeFilename(a.filename.trim()) : "";
  const tooBig = (n: number) => new ToolError(`The file is ${(n / (1024 * 1024)).toFixed(1)} MB; ${tool} takes at most 10 MB.`);
  if (hasContent) {
    if (!given && o.nameRequired) throw new ToolError("filename is required with content_base64: the file's original name with its extension (e.g. \"Pokemon Emerald.sav\").");
    const raw = a.content_base64 as string;
    if (raw.replace(/\s+/g, "").length > FILE_MAX_BASE64 + 200) throw tooBig((raw.length * 3) / 4);
    const bytes = decodeBase64(raw);
    if (!bytes) throw new ToolError("content_base64 is not valid base64.");
    if (bytes.byteLength === 0) throw new ToolError("The file is empty.");
    if (bytes.byteLength > FILE_MAX) throw tooBig(bytes.byteLength);
    return { bytes, filename: given || o.fallback };
  }
  let url: URL;
  try {
    url = new URL(String(a.url).trim());
  } catch {
    throw new ToolError("url is not a valid address.");
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") throw new ToolError("Only http and https addresses can be fetched.");
  let r: Response;
  try {
    r = await ctx.fetch(url.toString(), { redirect: "follow", headers: { Accept: "*/*" }, signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) });
  } catch {
    throw new ToolError(`${url.host} did not answer. Try again later, or pass the file as content_base64.`);
  }
  if (!r.ok) {
    await r.body?.cancel().catch(() => {});
    throw new ToolError(`${url.host} answered ${r.status} for that address.`);
  }
  let bytes: Uint8Array;
  try {
    bytes = await readCapped(r, FILE_MAX);
  } catch {
    throw new ToolError(`The file at that address is over 10 MB; ${tool} takes at most 10 MB.`);
  }
  if (bytes.byteLength === 0) throw new ToolError("The file at that address is empty.");
  let last = "";
  try {
    last = decodeURIComponent(url.pathname.split("/").pop() ?? "").trim();
  } catch {
    last = "";
  }
  return { bytes, filename: given || (last ? safeFilename(last) : o.fallback) };
}

/** Save files staged more than an hour ago belong to actions that expired or were cancelled. */
async function sweepTransit(ctx: ToolCtx): Promise<void> {
  const cutoff = ctx.now.getTime() - TRANSIT_TTL_MS;
  const list = await ctx.env.BACKUP.list({ prefix: SAVE_TRANSIT, limit: 100, include: ["customMetadata"] });
  const stale = list.objects.filter((o) => (Number(o.customMetadata?.staged) || o.uploaded.getTime()) < cutoff).map((o) => o.key);
  if (stale.length) await ctx.env.BACKUP.delete(stale);
}

/** multipart/form-data like the app's `Multipart` (HalfFrogAPI.uploadSave / uploadScreenshot). */
function uploadForm(fields: Record<string, string>, file: Uint8Array, filename: string, mime: string): FormData {
  const form = new FormData();
  for (const [k, v] of Object.entries(fields)) form.append(k, v);
  form.append("file", new Blob([file], { type: mime }), filename);
  return form;
}

const fileProps: Record<string, PropSchema> = {
  filename: { type: "string", maxLength: 200, description: "The file's original name with extension (required with content_base64; from the address otherwise)" },
  content_base64: { type: "string", maxLength: 20_000_000, description: "The file's bytes in base64 (at most 10 MB decoded)" },
  url: { type: "string", format: "uri", maxLength: 2000, description: "Instead of content: the file's http(s) address (at most 10 MB)" },
};

const gamesSetSave: Tool = {
  name: "games_set_save",
  title: "Games: attach a save file",
  description:
    "Prepares attaching a file as a game's save file on HalfFrog, like the app's save upload: its content (content_base64 with filename, " +
    "at most 10 MB decoded) or its http(s) address (url, at most 10 MB). A ZIP is stored as it is; any other file (.sav, .srm, .state, …) " +
    "is packed into a ZIP that keeps its name. It replaces the game's current save, if any. Returns a pending action; it runs only " +
    "through confirm_action after Andrea says yes. To remove a save use games_remove_save.",
  input: schema({ game: gameRef, ...fileProps }, ["game"]),
  kind: "confirm",
  largeInput: true,
  async summarize(ctx, a) {
    const s = await gamesState(ctx);
    const g = findGame(s.games, a.game);
    const f = await inputFile(ctx, a, "games_set_save", { nameRequired: true, fallback: "save.bin" });
    const zipped = isZip(f.bytes);
    const zip = zipped ? f.bytes : storedZip([{ name: f.filename, data: f.bytes }]);
    await sweepTransit(ctx).catch(() => {});
    const key = SAVE_TRANSIT + uuid();
    await ctx.env.BACKUP.put(key, zip, {
      httpMetadata: { contentType: "application/zip" }, customMetadata: { staged: String(ctx.now.getTime()), game: String(g.id) },
    });
    const name = saveNameFor(s.games, g);
    return {
      summary: `Attach ${f.filename} (${sizeText(f.bytes.byteLength)}${zipped ? "" : ", packed in a ZIP"}) as the save file of "${g.title}" ` +
        `(id ${g.id}${g.platform ? `, ${g.platform}` : ""}) on HalfFrog, stored as ${name}` +
        `${g.saveFile ? `, replacing its current save ${g.saveFile}` : ""}`,
      args: { target: { id: g.id, fp: gameFp(g) }, transit: key, filename: f.filename, bytes: zip.byteLength },
    };
  },
  async run(ctx, a) {
    const key = typeof a.transit === "string" && a.transit.startsWith(SAVE_TRANSIT) ? a.transit : "";
    if (!key) throw new ToolError("This action was prepared by an older version. Ask again.");
    try {
      const s = await gamesState(ctx);
      const g = pinnedGame(s.games, a);
      const obj = await ctx.env.BACKUP.get(key);
      if (!obj) throw new ToolError("The prepared save file is no longer here. Ask again.");
      const zip = new Uint8Array(await obj.arrayBuffer());
      const name = saveNameFor(s.games, g);
      const form = uploadForm({ gameId: String(g.id), filename: name, link: "0" }, zip, name, "application/zip");
      const r = await callService<any>(ctx, "halffrog", "api/saves", { method: "POST", form, timeoutMs: UPLOAD_TIMEOUT_MS });
      // The server's name is authoritative (it may fall back to save_<id>.zip).
      const stored = typeof r?.filename === "string" && r.filename ? r.filename : name;
      await putGame(ctx, { ...g, saveFile: stored, _ts: nextTs(num(g._ts), ctx.now.getTime()) });
      return { game: g.title, save_file: stored, bytes: zip.byteLength, original: a.filename, replaced: g.saveFile || undefined };
    } finally {
      await ctx.env.BACKUP.delete(key).catch(() => {});
    }
  },
};

/** The app keeps JPEG, PNG and WebP as they are and converts anything else to JPEG, which the Worker cannot do. */
function imageType(b: Uint8Array): { ext: string; mime: string } | null {
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return { ext: "jpg", mime: "image/jpeg" };
  if (b.length >= 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47) return { ext: "png", mime: "image/png" };
  const ascii = (from: number, to: number) => String.fromCharCode(...b.subarray(from, to));
  if (b.length >= 12 && ascii(0, 4) === "RIFF" && ascii(8, 12) === "WEBP") return { ext: "webp", mime: "image/webp" };
  return null;
}

async function sha256Hex(b: Uint8Array): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", b));
  return Array.from(d, (x) => x.toString(16).padStart(2, "0")).join("");
}

const gamesAddScreenshot: Tool = {
  name: "games_add_screenshot",
  title: "Games: add a screenshot",
  description:
    "Adds a screenshot to a game on HalfFrog: its content (content_base64, at most 10 MB decoded) or its http(s) address (url). " +
    "JPEG, PNG or WebP only (convert HEIC, GIF and others first). Named by content like the app (<game id>_<hash>.<ext>), so the same " +
    "image twice is reported as already there. No thumbnail is made here: HalfFrog shows the full image in its grids instead. " +
    "Additive: nothing is replaced. To delete one use games_delete_screenshot.",
  input: schema({ game: gameRef, ...fileProps }, ["game"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const s = await gamesState(ctx);
    const g = findGame(s.games, a.game);
    const f = await inputFile(ctx, a, "games_add_screenshot", { nameRequired: false, fallback: "screenshot" });
    const type = imageType(f.bytes);
    if (!type) throw new ToolError("That is not a JPEG, PNG or WebP image. Convert it to JPEG or PNG first.");
    const name = `${g.id}_${(await sha256Hex(f.bytes)).slice(0, 8)}.${type.ext}`;
    if (s.screenshots.some((x) => x.filename === name)) return { game: g.title, screenshot: name, already_there: true };
    const form = uploadForm({ gameId: String(g.id), filename: name }, f.bytes, name, type.mime);
    const r = await callService<any>(ctx, "halffrog", "api/screenshots", { method: "POST", form, timeoutMs: UPLOAD_TIMEOUT_MS });
    return { game: g.title, screenshot: typeof r?.filename === "string" && r.filename ? r.filename : name, bytes: f.bytes.byteLength };
  },
};

// MARK: Lists (HalfFrog tags)

async function putTag(ctx: ToolCtx, t: Tag): Promise<void> {
  await callService(ctx, "halffrog", "api/tags/batch", { method: "POST", body: { tags: [{ id: t.id, label: t.label, hidden: t.hidden, _ts: t._ts }] } });
}

/** GamesStore.relabel: the label changes (or goes) on every game carrying it. */
async function relabel(ctx: ToolCtx, games: Game[], old: string, to: string | null): Promise<number> {
  let n = 0;
  for (const g of games) {
    const tags = tagsOf(g);
    if (!tags.includes(old)) continue;
    const mapped = to === null ? tags.filter((t) => t !== old) : tags.map((t) => (t === old ? to : t));
    await putGame(ctx, { ...g, tags: [...new Set(mapped)], _ts: nextTs(num(g._ts), ctx.now.getTime()) });
    n++;
  }
  return n;
}

const listRef: PropSchema = { type: "string", maxLength: 80, description: "List name or id" };

const gamesCreateList: Tool = {
  name: "games_create_list",
  title: "Games: create a list",
  description: "Creates a HalfFrog list (tag). Put games in it with games_update add_to_lists.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await gamesState(ctx);
    if (s.tags.some((t) => norm(t.label) === norm(a.name))) throw new ToolError(`A list "${a.name}" already exists.`);
    const tag: Tag = { id: uuid(), label: a.name, hidden: false, _ts: ctx.now.getTime() };
    await putTag(ctx, tag);
    return { created: { id: tag.id, name: tag.label } };
  },
};

const gamesRenameList: Tool = {
  name: "games_rename_list",
  title: "Games: rename a list",
  description: "Renames a HalfFrog list; every game in it follows.",
  input: schema({ list: listRef, name: { type: "string", minLength: 1, maxLength: 80 } }, ["list", "name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await gamesState(ctx);
    const tag = findTag(s.tags, a.list);
    if (tag.label === a.name) return { list: tag.label, changed: false };
    if (s.tags.some((t) => t.id !== tag.id && norm(t.label) === norm(a.name))) throw new ToolError(`A list "${a.name}" already exists.`);
    const old = tag.label;
    await putTag(ctx, { ...tag, label: a.name, _ts: nextTs(tag._ts, ctx.now.getTime()) });
    const games = await relabel(ctx, s.games, old, a.name);
    return { renamed: old, to: a.name, games };
  },
};

const gamesListHidden: Tool = {
  name: "games_set_list_hidden",
  title: "Games: hide or show a list",
  description: "Hides a HalfFrog list from the library filters (hidden: true) or shows it again. The games are not changed.",
  input: schema({ list: listRef, hidden: { type: "boolean" } }, ["list", "hidden"]),
  kind: "write",
  async run(ctx, a) {
    const tag = findTag((await gamesState(ctx)).tags, a.list);
    await putTag(ctx, { ...tag, hidden: a.hidden, _ts: nextTs(tag._ts, ctx.now.getTime()) });
    return { list: tag.label, hidden: a.hidden };
  },
};

const gamesDeleteList: Tool = {
  name: "games_delete_list",
  title: "Games: delete a list",
  description: "Prepares deleting a HalfFrog list; its games stay in the library but lose the label. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ list: listRef }, ["list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await gamesState(ctx);
    const tag = findTag(s.tags, a.list);
    const n = s.games.filter((g) => tagsOf(g).includes(tag.label)).length;
    return {
      summary: `Delete the games list "${tag.label}" (id ${tag.id}; its ${n} game${n === 1 ? "" : "s"} stay in the library)`,
      args: { target: { id: tag.id, fp: fingerprint(tag.label, tag._ts) } },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const s = await gamesState(ctx);
    const tag = s.tags.find((x) => x.id === t.id);
    if (!tag || fingerprint(tag.label, tag._ts) !== t.fp) throw changedSince("list");
    await callService(ctx, "halffrog", `api/tags/${encodeURIComponent(tag.id)}`, { method: "DELETE" });
    const games = await relabel(ctx, s.games, tag.label, null);
    return { deleted: tag.label, games };
  },
};

export const gamesTools: Tool[] = [
  gamesList, gamesSearch, gamesAdd, gamesUpdate, gamesDelete, gamesRemoveSave, gamesDeleteShot, gamesSetSave, gamesAddScreenshot,
  gamesCreateList, gamesRenameList, gamesListHidden, gamesDeleteList,
];
