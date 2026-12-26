import { cleanConfig, CONFIG_KEY, PLATFORMS, readConfig, runPresence } from "../../presence";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema, type PropSchema } from "../validate";
import { callService, changedSince, fingerprint, limitProp, matches, norm, num, orGone, pickOne, target, uuid } from "./backend";
import {
  bookOut, findBook, findShow, humanize, library, listsOf, movieCall, movieList, movieOut, ratingText, resolveShow, showIdValue,
  tvDoc, tvmazeEpisodes, tvOps, watchedMap, type TVDoc,
} from "./library";
import { hasFile, inputPhoto, kindsText, photoProps, sizeText, type InPhoto, type PhotoKind } from "./file-input";
import { mirror } from "./shop";
import { describe, draftFp, draftId, draftOut, getDraft, pinnedDraft, V2 } from "./social";
import { discardUploads, draftChannel, mediaIssues, mediaOf, photoCount, refuseBlocking, socialPhotoProps, uploadPhotos } from "./social-media";

/**
 * Changes for the server-backed sections beyond the first set: TV, Movies, Books, FrogShop, Social, Presence, ExploreIT
 * and SmileAI, with the same paths, ops and bodies as the app's Swift clients. Destructive tools are "confirm": their
 * summarize() resolves the target once and pins it (id + fingerprint), and run() acts on that id only.
 */

function plural(n: number, word: string): string {
  return `${n} ${word}${n === 1 ? "" : "s"}`;
}

const showRef: PropSchema = { type: "string", maxLength: 100, description: "Show name or id (from tv_library)" };

// MARK: TV

const SPECIAL_LISTS = ["Favourites", "Watchlist", "Seen", "To Finish"];
const PROTECTED_LISTS = ["Favourites", "Watchlist", "Seen"];

/** A list by name (case-insensitive): an existing one, or one of the app's built-in lists. */
function tvList(doc: TVDoc, name: string, allowSpecial: boolean): string | undefined {
  const existing = Object.keys(doc.userLists ?? {}).find((n) => norm(n) === norm(name));
  if (existing) return existing;
  return allowSpecial ? SPECIAL_LISTS.find((n) => norm(n) === norm(name)) : undefined;
}

function noTVList(doc: TVDoc, name: string): ToolError {
  return new ToolError(`No TV list "${name}". Lists: ${Object.keys(doc.userLists ?? {}).join(", ") || "none"}. Create it with tv_create_list.`);
}

function isFollowed(doc: TVDoc, key: string): boolean {
  return (doc.followedShows ?? []).some((i) => String(i) === key);
}

function epLabel(k: string): string {
  const [s, e] = k.split("-");
  return `${s}x${e.padStart(2, "0")}`;
}

const tvFollow: Tool = {
  name: "tv_follow",
  title: "TV shows: follow or unfollow",
  description: "Follows a show in TVfrog (it appears in Up Next and the calendar) or stops following it with follow: false. A show not yet in the library is looked up on TVMaze and added. Unfollowing keeps the watch history and lists; to remove a show entirely use tv_remove_show.",
  input: schema({ show: showRef, follow: { type: "boolean", description: "Default true; false unfollows" } }, ["show"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const follow = a.follow !== false;
    const r = follow ? await resolveShow(ctx, doc, a.show) : { key: findShow(doc, a.show), name: "", ops: [] as unknown[] };
    const show = r.name || (doc.showData?.[r.key]?.name ?? r.key);
    if (isFollowed(doc, r.key) === follow) return { show, id: r.key, following: follow, changed: false };
    r.ops.push({ type: follow ? "follow" : "unfollow", showId: showIdValue(r.key) });
    await tvOps(ctx, r.ops);
    return { show, id: r.key, following: follow };
  },
};

const tvAddToList: Tool = {
  name: "tv_add_to_list",
  title: "TV shows: add to a list",
  description: "Puts a show in a TVfrog list: Favourites, Watchlist, Seen, To Finish or a custom list that exists (create one with tv_create_list). A show not yet in the library is looked up on TVMaze and added. For the Watchlist tv_add_to_watchlist does the same.",
  input: schema({ show: showRef, list: { type: "string", minLength: 1, maxLength: 80 } }, ["show", "list"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const list = tvList(doc, a.list, true);
    if (!list) throw noTVList(doc, a.list);
    const { key, name, ops } = await resolveShow(ctx, doc, a.show);
    if (listsOf(doc, key).includes(list)) return { show: name, list, changed: false };
    ops.push({ type: "listAdd", list, showId: showIdValue(key) });
    await tvOps(ctx, ops);
    return { show: name, id: key, added_to: list };
  },
};

const tvRemoveFromList: Tool = {
  name: "tv_remove_from_list",
  title: "TV shows: remove from a list",
  description: "Takes a show out of one TVfrog list (Favourites, Watchlist, a custom list…). The show, its watch history and its other lists stay. Not for deleting a list (tv_delete_list) or the show (tv_remove_show).",
  input: schema({ show: showRef, list: { type: "string", minLength: 1, maxLength: 80 } }, ["show", "list"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const name = doc.showData?.[key]?.name ?? key;
    const list = tvList(doc, a.list, false);
    if (!list || !listsOf(doc, key).includes(list)) throw new ToolError(`"${name}" is not in the list "${list ?? a.list}". Its lists: ${listsOf(doc, key).join(", ") || "none"}.`);
    await tvOps(ctx, [{ type: "listRemove", list, showId: showIdValue(key) }]);
    return { show: name, removed_from: list };
  },
};

const tvCreateList: Tool = {
  name: "tv_create_list",
  title: "TV shows: create a list",
  description: "Creates an empty custom TVfrog list (names are unique ignoring case). Add shows with tv_add_to_list.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const clash = tvList(doc, a.name, true);
    if (clash) throw new ToolError(`A TV list "${clash}" already exists.`);
    await tvOps(ctx, [{ type: "listCreate", list: a.name }]);
    return { created: a.name };
  },
};

const tvMarkSeason: Tool = {
  name: "tv_mark_season_watched",
  title: "TV shows: mark a season watched",
  description: "Ticks every aired episode of one season of a show as watched, without a watch date (like the app's season menu); episodes already ticked keep their dates. Uses TVMaze for the episode list. Not for single episodes (tv_mark_watched).",
  input: schema({ show: showRef, season: { type: "integer", minimum: 1, maximum: 200 } }, ["show", "season"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const name = doc.showData?.[key]?.name ?? key;
    if (!/^\d+$/.test(key)) throw new ToolError(`"${name}" has no TVMaze episode list (anime): mark episodes with tv_mark_watched.`);
    const watched = watchedMap(doc, key);
    const now = ctx.now.getTime();
    const eps = (await tvmazeEpisodes(ctx, key)).filter((e) => e.season === a.season);
    if (!eps.length) throw new ToolError(`TVMaze lists no season ${a.season} for "${name}".`);
    const aired = (e: { airstamp?: string; airdate?: string }) => (e.airstamp ? Date.parse(e.airstamp) : e.airdate ? Date.parse(e.airdate) : Infinity) <= now;
    const episodes = eps.filter(aired).map((e) => `${e.season}-${e.number}`).filter((k) => !watched[k]);
    if (!episodes.length) return { show: name, season: a.season, marked: [], note: "Every aired episode of this season is already ticked." };
    await tvOps(ctx, [{ type: "watch", showId: showIdValue(key), episodes, at: null }]);
    return { show: name, season: a.season, marked: episodes.map(epLabel) };
  },
};

const tvPrune: Tool = {
  name: "tv_prune_unused",
  title: "TV shows: clean up unused shows",
  description: "Removes from TVfrog the stored data of shows that are not followed, in no list and have no watched episode (leftovers of searches), like the app's cleanup. Nothing Andrea tracks is touched.",
  input: schema({}),
  kind: "write",
  async run(ctx) {
    const doc = await tvDoc(ctx);
    const keys = Object.keys(doc.showData ?? {}).filter((k) => !isFollowed(doc, k) && listsOf(doc, k).length === 0 && Object.keys(watchedMap(doc, k)).length === 0);
    if (keys.length) await tvOps(ctx, keys.map((k) => ({ type: "pruneShow", showId: showIdValue(k) })));
    return { removed: keys.map((k) => doc.showData?.[k]?.name ?? k) };
  },
};

const tvUnmark: Tool = {
  name: "tv_unmark_watched",
  title: "TV shows: untick watched episodes",
  description: "Prepares unticking watched episodes of a show: one episode, a range, or the whole season when episode is omitted; their watch dates are lost. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({
    show: showRef,
    season: { type: "integer", minimum: 1, maximum: 200 },
    episode: { type: "integer", minimum: 1, maximum: 2000, description: "The (last) episode; omit for the whole season" },
    from_episode: { type: "integer", minimum: 1, maximum: 2000 },
  }, ["show", "season"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const name = doc.showData?.[key]?.name ?? key;
    const watched = watchedMap(doc, key);
    let keys = Object.keys(watched).filter((k) => k.startsWith(`${a.season}-`));
    if (a.episode !== undefined) {
      const from = a.from_episode ?? a.episode;
      if (from > a.episode) throw new ToolError("Invalid episode range");
      keys = keys.filter((k) => {
        const e = Number(k.split("-")[1]);
        return e >= from && e <= a.episode;
      });
    }
    keys.sort((x, y) => Number(x.split("-")[1]) - Number(y.split("-")[1]));
    if (!keys.length) throw new ToolError(`No watched episodes of "${name}" in that range.`);
    return {
      summary: `Untick ${keys.map(epLabel).join(", ")} of "${name}" (id ${key}); their watch dates are lost`,
      args: { target: { id: key, fp: fingerprint(name, keys.map((k) => [k, watched[k]])) }, episodes: keys },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const doc = await tvDoc(ctx);
    const watched = watchedMap(doc, t.id);
    const name = doc.showData?.[t.id]?.name;
    if (!name || fingerprint(name, a.episodes.map((k: string) => [k, watched[k]])) !== t.fp) throw changedSince("show");
    await tvOps(ctx, [{ type: "unwatch", showId: showIdValue(t.id), episodes: a.episodes }]);
    return { show: name, unticked: a.episodes.map(epLabel) };
  },
};

const tvDeleteList: Tool = {
  name: "tv_delete_list",
  title: "TV shows: delete a list",
  description: "Prepares deleting a custom TVfrog list; its shows stay in the library. Favourites, Watchlist and Seen can't be deleted. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ list: { type: "string", minLength: 1, maxLength: 80 } }, ["list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const doc = await tvDoc(ctx);
    if (PROTECTED_LISTS.some((n) => norm(n) === norm(a.list))) throw new ToolError(`The ${a.list} list can't be deleted.`);
    const list = tvList(doc, a.list, false);
    if (!list) throw noTVList(doc, a.list);
    const ids = (doc.userLists?.[list] ?? []).map(String);
    return {
      summary: `Delete the TV list "${list}" (${plural(ids.length, "show")} stay in the library)`,
      args: { target: { id: list, fp: fingerprint(ids) } },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const doc = await tvDoc(ctx);
    const ids = doc.userLists?.[t.id];
    if (!ids || fingerprint(ids.map(String)) !== t.fp) throw changedSince("list");
    await tvOps(ctx, [{ type: "listDelete", list: t.id }]);
    return { deleted: t.id };
  },
};

function showState(doc: TVDoc, key: string) {
  const name = doc.showData?.[key]?.name as string | undefined;
  const watched = watchedMap(doc, key);
  const followed = isFollowed(doc, key);
  const lists = listsOf(doc, key);
  return { name, watched, lists, followed, fp: fingerprint(name, followed, lists, watched) };
}

const tvRemoveShow: Tool = {
  name: "tv_remove_show",
  title: "TV shows: remove a show",
  description: "Prepares removing a show from TVfrog entirely: unfollowed, taken out of every list, its watched episodes unticked (unless keep_history) and its stored data removed. Returns a pending action; it runs only through confirm_action after Andrea says yes. To only stop following use tv_follow follow: false.",
  input: schema({ show: showRef, keep_history: { type: "boolean", description: "Keep the watched episodes (default false)" } }, ["show"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const s = showState(doc, key);
    const n = Object.keys(s.watched).length;
    const parts = [s.followed ? "unfollow it" : "", s.lists.length ? `take it out of ${s.lists.join(", ")}` : "",
      n && !a.keep_history ? `untick its ${plural(n, "watched episode")}` : ""].filter(Boolean);
    return {
      summary: `Remove "${s.name ?? key}" (id ${key}) from TVfrog${parts.length ? `: ${parts.join(", ")}` : ""}${a.keep_history && n ? ` (keeping ${plural(n, "watched episode")})` : ""}`,
      args: { target: { id: key, fp: s.fp }, keep_history: a.keep_history === true },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const doc = await tvDoc(ctx);
    const s = showState(doc, t.id);
    if (!s.name || s.fp !== t.fp) throw changedSince("show");
    const id = showIdValue(t.id);
    const ops: unknown[] = [];
    if (s.followed) ops.push({ type: "unfollow", showId: id });
    for (const list of s.lists) ops.push({ type: "listRemove", list, showId: id });
    const eps = Object.keys(s.watched);
    if (eps.length && !a.keep_history) ops.push({ type: "unwatch", showId: id, episodes: eps });
    // pruneShow only drops shows with nothing left, so with kept history the data stays.
    if (!eps.length || !a.keep_history) ops.push({ type: "pruneShow", showId: id });
    await tvOps(ctx, ops);
    return { removed: s.name, id: t.id };
  },
};

// MARK: Movies

interface MList { slug: string; name: string; color?: string; description?: string; protected?: boolean }

async function movieLists(ctx: ToolCtx): Promise<MList[]> {
  const m = await callService<any>(ctx, "nowmovies", "liste/manifest.json", { anonymous: true, query: { fresh: Math.floor(Date.now() / 1000) } });
  return (Array.isArray(m) ? m : []).map((x: any) => (typeof x === "string" ? { slug: x, name: humanize(x) }
    : { slug: String(x?.slug ?? ""), name: x?.name || humanize(String(x?.slug ?? "")), color: x?.color, description: x?.description, protected: x?.protected === true }))
    .filter((x: MList) => /^[\w-]+$/.test(x.slug));
}

function findMovieList(lists: MList[], ref: string): MList {
  const l = lists.find((x) => x.slug === ref) ?? lists.find((x) => norm(x.name) === norm(ref) || norm(x.slug) === norm(ref));
  if (!l) throw new ToolError(`No NowMovies list "${ref}". Lists: ${lists.map((x) => x.slug).join(", ")}.`);
  return l;
}

/** MoviesModel.slug(fromName): lower case, spaces to "_", only ASCII letters, digits and "_". */
export function movieSlug(name: string): string {
  return name.trim().toLowerCase().replace(/\s+/g, "_").replace(/[^a-z0-9_]/g, "");
}

const undeletable = (l: MList) => l.protected === true || l.slug === "watchlist" || l.slug === "favourites";

function checkHalf(r: number | undefined): void {
  if (r !== undefined && Math.round(r * 2) !== r * 2) throw new ToolError("Rating must be a whole or half point");
}

const tmdbId: PropSchema = { type: "integer", minimum: 1, maximum: 100_000_000, description: "TMDB id (from movies_list or movies_search)" };
const slugProp: PropSchema = { type: "string", maxLength: 60, pattern: "^[\\w-]+$", description: "List slug (from movies_lists)" };
const colorProp: PropSchema = { type: "string", maxLength: 7, pattern: "^#[0-9a-fA-F]{6}$", description: "#rrggbb" };

const moviesMove: Tool = {
  name: "movies_move",
  title: "Movies: move between lists",
  description: "Moves a film from one NowMovies list to another (e.g. watchlist → a collection), optionally setting the rating and the date it went in. For logging a watch into seen_in_<year> movies_mark_watched is simpler.",
  input: schema({
    tmdb_id: tmdbId, from: slugProp, to: slugProp,
    rating: { type: "number", minimum: 0, maximum: 10, description: "0–10, half points allowed" },
    date: { type: "string", format: "date", description: "YYYY-MM-DD it went into the new list" },
  }, ["tmdb_id", "from", "to"]),
  kind: "write",
  async run(ctx, a) {
    checkHalf(a.rating);
    if (a.from === a.to) throw new ToolError("from and to are the same list");
    const body: Record<string, unknown> = { tmdb_id: a.tmdb_id, from: a.from, to: a.to };
    if (a.rating !== undefined) body.rating = ratingText(a.rating);
    if (a.date) body.added_date = a.date;
    const r = await movieCall(ctx, "move", body);
    return { moved: movieOut(r?.movie ?? { id: a.tmdb_id }), from: a.from, to: a.to };
  },
};

const moviesSetDate: Tool = {
  name: "movies_set_date",
  title: "Movies: set the date in a list",
  description: "Changes the date a film went into a NowMovies list (the watch date in a seen_in_<year> diary), or removes it with clear: true.",
  input: schema({ tmdb_id: tmdbId, list: slugProp, date: { type: "string", format: "date" }, clear: { type: "boolean" } }, ["tmdb_id", "list"]),
  kind: "write",
  async run(ctx, a) {
    if (!a.date && !a.clear) throw new ToolError("Give a date (YYYY-MM-DD) or clear: true");
    if (a.date && a.clear) throw new ToolError("Give a date or clear: true, not both");
    await movieCall(ctx, "set_added_date", { list: a.list, tmdb_id: a.tmdb_id, date: a.clear ? null : a.date });
    return { tmdb_id: a.tmdb_id, list: a.list, date: a.clear ? null : a.date };
  },
};

const moviesCreateList: Tool = {
  name: "movies_create_list",
  title: "Movies: create a list",
  description: "Creates a NowMovies list (a collection) with a name, optional description and colour (#rrggbb); the slug is made from the name like the app does. Add films with movies_add_to_watchlist list: <slug>.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 60 }, description: { type: "string", maxLength: 300 }, color: colorProp }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const slug = movieSlug(a.name);
    if (!slug) throw new ToolError("The name needs at least one letter or digit");
    const lists = await movieLists(ctx);
    const clash = lists.find((l) => l.slug === slug || norm(l.name) === norm(a.name));
    if (clash) throw new ToolError(`A list "${clash.name}" (${clash.slug}) already exists.`);
    await movieCall(ctx, "create_list", { slug, name: a.name, color: a.color ?? "#8e8e93", description: a.description ?? "" });
    return { created: { slug, name: a.name } };
  },
};

const moviesUpdateList: Tool = {
  name: "movies_update_list",
  title: "Movies: rename or recolour a list",
  description: "Changes a NowMovies list's name, colour (#rrggbb) or description. The slug stays.",
  input: schema({ list: slugProp, name: { type: "string", minLength: 1, maxLength: 60 }, color: colorProp, description: { type: "string", maxLength: 300 } }, ["list"]),
  kind: "write",
  async run(ctx, a) {
    if (a.name === undefined && a.color === undefined && a.description === undefined) throw new ToolError("Nothing to change: give a name, color or description.");
    const l = findMovieList(await movieLists(ctx), a.list);
    const body: Record<string, unknown> = { slug: l.slug };
    if (a.name !== undefined) body.name = a.name;
    if (a.color !== undefined) body.color = a.color;
    if (a.description !== undefined) body.description = a.description;
    await movieCall(ctx, "update_list", body);
    return { updated: l.slug };
  },
};

const moviesReorder: Tool = {
  name: "movies_reorder_lists",
  title: "Movies: reorder lists",
  description: "Puts the given NowMovies lists first, in this order; the others follow as they were.",
  input: schema({ lists: { type: "array", items: { type: "string", maxLength: 60 }, maxItems: 100 } }, ["lists"]),
  kind: "write",
  async run(ctx, a) {
    const lists = await movieLists(ctx);
    const first = [...new Set((a.lists as string[]).map((r) => findMovieList(lists, r).slug))];
    const slugs = [...first, ...lists.map((l) => l.slug).filter((s) => !first.includes(s))];
    await movieCall(ctx, "reorder_lists", { slugs });
    return { order: slugs };
  },
};

const moviesRefresh: Tool = {
  name: "movies_refresh_metadata",
  title: "Movies: refresh film details",
  description: "Reloads films' details (poster, cast, runtime…) from TMDB into NowMovies: one film (tmdb_id) or every film of a list.",
  input: schema({ tmdb_id: tmdbId, list: slugProp }),
  kind: "write",
  async run(ctx, a) {
    if (!a.tmdb_id === !a.list) throw new ToolError("Give a tmdb_id or a list");
    const ids: number[] = a.tmdb_id ? [a.tmdb_id] : [...new Set((await movieList(ctx, a.list)).map((m) => Number(m.id)).filter((n) => Number.isInteger(n) && n > 0))];
    for (let i = 0; i < ids.length; i += 50) await movieCall(ctx, "refresh_metadata", { tmdb_ids: ids.slice(i, i + 50) });
    return { refreshed: ids.length };
  },
};

const filmFp = (m: any) => fingerprint(m?.title, m?.["your-rating"], m?.added_date);

const moviesRemoveFromList: Tool = {
  name: "movies_remove_from_list",
  title: "Movies: remove from a list",
  description: "Prepares taking a film out of one NowMovies list (its date and rating there are lost); other lists keep it. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ tmdb_id: tmdbId, list: slugProp }, ["tmdb_id", "list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const m = (await movieList(ctx, a.list)).find((x) => Number(x.id) === a.tmdb_id);
    if (!m) throw new ToolError(`Film ${a.tmdb_id} is not in the list ${a.list}.`);
    const o = movieOut(m);
    return {
      summary: `Remove "${o.title}"${o.year ? ` (${o.year})` : ""} from the list ${a.list}${o.rating ? `, rated ${o.rating}` : ""}${o.added_date ? `, added ${o.added_date}` : ""}`,
      args: { target: { id: String(a.tmdb_id), fp: filmFp(m) }, list: a.list },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const m = (await movieList(ctx, a.list)).find((x) => String(x.id) === t.id);
    if (!m || filmFp(m) !== t.fp) throw changedSince("film");
    await movieCall(ctx, "remove", { list: a.list, tmdb_id: Number(t.id) });
    return { removed: m.title, list: a.list };
  },
};

async function listsHolding(ctx: ToolCtx, id: number): Promise<{ lists: MList[]; film?: any }> {
  const all = await movieLists(ctx);
  const held = await Promise.all(all.map(async (l) => ({ l, m: (await movieList(ctx, l.slug).catch(() => [])).find((x) => Number(x.id) === id) })));
  const hits = held.filter((h) => h.m);
  return { lists: hits.map((h) => h.l), film: hits[0]?.m };
}

const moviesRemoveEverywhere: Tool = {
  name: "movies_remove_everywhere",
  title: "Movies: remove a film everywhere",
  description: "Prepares removing a film from every NowMovies list at once (and its screenshots with delete_screenshots). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ tmdb_id: tmdbId, delete_screenshots: { type: "boolean", description: "Also delete its screenshots (default false)" } }, ["tmdb_id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { lists, film } = await listsHolding(ctx, a.tmdb_id);
    if (!lists.length) throw new ToolError(`Film ${a.tmdb_id} is in no NowMovies list.`);
    return {
      summary: `Remove "${film?.title ?? a.tmdb_id}" from ${lists.map((l) => l.name).join(", ")}${a.delete_screenshots ? ", deleting its screenshots" : ""}`,
      args: { target: { id: String(a.tmdb_id), fp: fingerprint(lists.map((l) => l.slug)) }, delete_screenshots: a.delete_screenshots === true },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const { lists, film } = await listsHolding(ctx, Number(t.id));
    if (!lists.length || fingerprint(lists.map((l) => l.slug)) !== t.fp) throw changedSince("film");
    await movieCall(ctx, "remove_everywhere", { tmdb_id: Number(t.id), delete_screenshots: a.delete_screenshots === true });
    return { removed: film?.title ?? t.id, from: lists.map((l) => l.slug) };
  },
};

const moviesDeleteList: Tool = {
  name: "movies_delete_list",
  title: "Movies: delete a list",
  description: "Prepares deleting a NowMovies list with its entries (films in other lists stay there). watchlist, favourites and protected lists can't be deleted. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ list: slugProp }, ["list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const l = findMovieList(await movieLists(ctx), a.list);
    if (undeletable(l)) throw new ToolError(`The list ${l.name} can't be deleted.`);
    const films = await movieList(ctx, l.slug).catch(() => []);
    return {
      summary: `Delete the NowMovies list "${l.name}" (${l.slug}) with its ${plural(films.length, "film")}`,
      args: { target: { id: l.slug, fp: fingerprint(l.name, films.map((m) => String(m.id))) } },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const l = (await movieLists(ctx)).find((x) => x.slug === t.id);
    const films = l ? await movieList(ctx, l.slug).catch(() => []) : [];
    if (!l || fingerprint(l.name, films.map((m) => String(m.id))) !== t.fp) throw changedSince("list");
    await movieCall(ctx, "delete_list", { slug: l.slug });
    return { deleted: l.slug };
  },
};

// MARK: Books

async function bridge(ctx: ToolCtx, action: string, body: unknown): Promise<any> {
  return callService(ctx, "bookfrog", "bridge.php", { method: "POST", query: { action }, body });
}

type BookList = { id: string; name: string; bookIds: string[] };

function findBookList(lists: BookList[], ref: string): BookList {
  const l = lists.find((x) => x.id === ref) ?? lists.find((x) => norm(x.name) === norm(ref));
  if (!l) throw new ToolError(`No book list "${ref}". Lists: ${lists.map((x) => x.name).join(", ") || "none"}. Create one with books_create_list.`);
  return l;
}

interface Found {
  title?: string; subtitle?: string; authors?: string[]; publisher?: string; year?: number; pages?: number; language?: string;
  genre?: string; synopsis?: string; isbn?: string; cover_url?: string;
}

/** BookLookup: Google Books `items[].volumeInfo`, or Open Library's `book`. */
function lookupResults(r: any): Found[] {
  const year = (s: unknown) => num(String(s ?? "").match(/\d{4}/)?.[0]);
  if (Array.isArray(r?.items)) {
    return r.items.map((it: any) => it?.volumeInfo ?? {}).map((v: any) => {
      const ids: any[] = Array.isArray(v.industryIdentifiers) ? v.industryIdentifiers : [];
      const isbn = ids.find((i) => i?.type === "ISBN_13")?.identifier ?? ids.find((i) => i?.type === "ISBN_10")?.identifier;
      const thumb = v.imageLinks?.thumbnail ?? v.imageLinks?.smallThumbnail;
      return {
        title: v.title, subtitle: v.subtitle || undefined, authors: Array.isArray(v.authors) ? v.authors : undefined, publisher: v.publisher,
        year: year(v.publishedDate), pages: num(v.pageCount) || undefined, language: v.language,
        genre: Array.isArray(v.categories) && v.categories.length ? v.categories.join(", ") : undefined, synopsis: v.description,
        isbn, cover_url: typeof thumb === "string" ? thumb.replace(/^http:\/\//, "https://") : undefined,
      };
    }).filter((f: Found) => f.title);
  }
  const b = r?.book;
  if (b && typeof b === "object" && b.title) {
    const names = (x: unknown) => (Array.isArray(x) ? x.map((y: any) => (typeof y === "string" ? y : y?.name)).filter(Boolean) : []);
    return [{
      title: b.title, subtitle: b.subtitle || undefined, authors: names(b.authors).length ? names(b.authors) : undefined,
      publisher: names(b.publishers).join(", ") || b.publisher || undefined,
      year: year(b.publish_date), pages: num(b.pages ?? b.number_of_pages) || undefined,
      isbn: typeof b.isbn === "string" ? b.isbn : undefined, cover_url: typeof b.cover === "string" ? b.cover : b.cover?.large ?? b.cover?.medium,
    }];
  }
  return [];
}

function normalizeISBN(s: string): string {
  return s.toUpperCase().replace(/[^0-9X]/g, "");
}

async function lookup(ctx: ToolCtx, a: { isbn?: string; title?: string }): Promise<Found[]> {
  if (a.isbn) {
    const isbn = normalizeISBN(a.isbn);
    if (isbn.length !== 10 && isbn.length !== 13) throw new ToolError("An ISBN has 10 or 13 digits");
    return lookupResults(await bridge(ctx, "lookupISBN", { isbn }));
  }
  return lookupResults(await bridge(ctx, "lookupTitle", { title: a.title }));
}

const booksLookup: Tool = {
  name: "books_lookup",
  title: "Books: look up a book",
  description: "Looks a book up by ISBN or title (Google Books / Open Library, through BookFrog) to see its details before adding it with books_add. Not for Andrea's own books (books_list).",
  input: schema({ isbn: { type: "string", maxLength: 20 }, title: { type: "string", maxLength: 200 } }),
  kind: "read",
  async run(ctx, a) {
    if (!a.isbn && !a.title) throw new ToolError("Give an isbn or a title");
    return { results: (await lookup(ctx, a)).slice(0, 10) };
  },
};

/** Text fields the editor offers, by tool argument → Book key. */
const BOOK_TEXT: Record<string, string> = {
  subtitle: "subtitle", isbn: "isbn", publisher: "publisher", language: "language", format: "format", category: "category", genre: "genre",
  series: "series", synopsis: "synopsis", notes: "notes", location: "location", edition: "edition", original_title: "originalTitle",
  original_language: "originalLanguage", translator: "translator", illustrator: "illustrator", condition: "condition",
  purchase_price: "purchasePrice", purchase_currency: "purchaseCurrency", loaned_to: "loanedTo", borrowed_from: "borrowedFrom",
  ddc: "ddc", lcc: "lcc", oclc: "oclc", cover_url: "coverUrl",
};
const BOOK_NUM: Record<string, string> = { year: "publishYear", pages: "pageCount", series_volume: "seriesVolume", rating: "rating" };

function bookProps(): Record<string, PropSchema> {
  const p: Record<string, PropSchema> = {};
  for (const k of Object.keys(BOOK_TEXT)) p[k] = { type: "string", maxLength: k === "synopsis" || k === "notes" ? 5000 : 300 };
  p.cover_url = { type: "string", maxLength: 500, pattern: "^(https?://\\S+)?$", description: "Cover image link; empty clears" };
  p.authors = { type: "array", items: { type: "string", maxLength: 120 }, maxItems: 10 };
  p.tags = { type: "array", items: { type: "string", maxLength: 60 }, maxItems: 20 };
  p.year = { type: "integer", minimum: 0, maximum: 3000 };
  p.pages = { type: "integer", minimum: 0, maximum: 100_000 };
  p.series_volume = { type: "number", minimum: 0, maximum: 10_000 };
  p.rating = { type: "integer", minimum: 0, maximum: 5 };
  p.favorite = { type: "boolean" };
  p.wishlist = { type: "boolean", description: "On the wish list (not owned yet)" };
  return p;
}

const statusProp: PropSchema = { type: "string", enum: ["not-started", "reading", "read", "abandoned"] };

/**
 * BookFrog stores JPEG, PNG, WebP and GIF covers as they are (bridge.php bf_image, at most 8 MB); the app always sends a
 * JPEG it made itself. The Worker cannot convert, so HEIC is refused.
 */
const COVER_KINDS: readonly PhotoKind[] = ["jpeg", "png", "webp"];
const COVER_MAX = 8 * 1024 * 1024;
const COVER_TIMEOUT_MS = 60_000;
const coverPhotoProps = photoProps("A cover photo uploaded to BookFrog (wins over cover_url)", COVER_KINDS);

/** The cover photo of a call, checked before anything is written; undefined when there is none. */
async function bookCoverPhoto(ctx: ToolCtx, a: Record<string, any>, tool: string): Promise<InPhoto | undefined> {
  if (!hasFile(a)) return undefined;
  if (typeof a.cover_url === "string" && a.cover_url) throw new ToolError("Give a cover photo or a cover_url, not both.");
  const p = await inputPhoto(ctx, a, tool, { kinds: COVER_KINDS, fallback: "cover" });
  if (p.bytes.byteLength > COVER_MAX) throw new ToolError(`The photo is ${sizeText(p.bytes.byteLength)}; BookFrog keeps covers up to 8 MB.`);
  return p;
}

function base64(bytes: Uint8Array): string {
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

/** BookFrogAPI.push(.uploadCover): a data URL; the server names the file (cover_<id>_<ms>.<ext>), points the book at it and trashes the old one. */
async function uploadBookCover(ctx: ToolCtx, bookId: string, p: InPhoto): Promise<string | undefined> {
  const r = await callService<any>(ctx, "bookfrog", "bridge.php", {
    method: "POST", query: { action: "uploadCover" }, body: { bookId, dataUrl: `data:${p.type.mime};base64,${base64(p.bytes)}` }, timeoutMs: COVER_TIMEOUT_MS,
  });
  return typeof r?.cover === "string" && r.cover ? r.cover : undefined;
}

const booksAdd: Tool = {
  name: "books_add",
  title: "Books: add a book",
  description: `Adds a book to BookFrog like the app's editor. With an isbn and no title the details are filled from Google Books / Open Library; given fields win. Status defaults to not-started (reading stamps the start date); lists must exist. A cover photo (photo_base64 or photo_url: ${kindsText(COVER_KINDS)}, at most 8 MB; convert HEIC first) is uploaded to BookFrog like the editor's photo picker and replaces any cover link. Not for editing (books_update) or progress (books_update_progress).`,
  input: schema({ title: { type: "string", maxLength: 300 }, status: statusProp, lists: { type: "array", items: { type: "string", maxLength: 80 }, maxItems: 10 }, ...bookProps(), ...coverPhotoProps }),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    if (!a.title && !a.isbn) throw new ToolError("Give a title or an isbn");
    const photo = await bookCoverPhoto(ctx, a, "books_add");
    const lib = await library(ctx);
    const lists: BookList[] = (a.lists ?? []).map((r: string) => findBookList(lib.lists, r));
    let found: Found = {};
    if (a.isbn && !a.title) {
      found = (await lookup(ctx, { isbn: a.isbn }))[0] ?? {};
      if (!found.title) throw new ToolError(`No book found for ISBN ${a.isbn}: give a title too.`);
    }
    const now = ctx.now.getTime();
    const book: Record<string, unknown> = { id: uuid(), title: a.title ?? found.title, authors: a.authors ?? found.authors ?? [], status: a.status ?? "not-started", favorite: false, wishlist: false, _added: now };
    const fill: Record<string, unknown> = {
      subtitle: found.subtitle, publisher: found.publisher, publishYear: found.year, pageCount: found.pages, language: found.language,
      genre: found.genre, synopsis: found.synopsis, isbn: found.isbn ?? (a.isbn ? normalizeISBN(a.isbn) : undefined), coverUrl: found.cover_url,
    };
    for (const [k, v] of Object.entries(fill)) if (v !== undefined && v !== "") book[k] = v;
    for (const [arg, key] of Object.entries(BOOK_TEXT)) if (a[arg] !== undefined && a[arg] !== "" && arg !== "isbn") book[key] = a[arg];
    for (const [arg, key] of Object.entries(BOOK_NUM)) if (a[arg] !== undefined) book[key] = a[arg];
    if (a.tags) book.tags = a.tags;
    if (a.favorite !== undefined) book.favorite = a.favorite;
    if (a.wishlist !== undefined) book.wishlist = a.wishlist;
    // BookActivity.withStatus on a new book: reading stamps the start; a book added as read gets no invented dates.
    if (book.status === "reading") book.startedAt = now;
    // The editor's photo: the link (typed or from the lookup) goes, the uploaded file is the cover.
    if (photo) delete book.coverUrl;
    const r = await bridge(ctx, "createBook", { book });
    const events = [{ id: uuid(), section: "books", kind: "added", itemId: book.id, title: book.title, at: ctx.now.toISOString() }];
    await bridge(ctx, "addEvents", { events }).catch(() => null);
    for (const l of lists) await bridge(ctx, "addToList", { listId: l.id, bookIds: [book.id] });
    let cover: string | undefined;
    if (photo) {
      try {
        cover = await uploadBookCover(ctx, String(book.id), photo);
      } catch (e) {
        const why = e instanceof ToolError ? e.message.replace(/\.$/, "") : "the upload failed";
        throw new ToolError(`"${book.title}" was added (id ${book.id}) but its cover was not: ${why}. Retry the photo with books_update.`);
      }
    }
    return { added: bookOut(r?.book ?? book), lists: lists.map((l) => l.name), ...(photo ? { cover: cover ?? true, cover_bytes: photo.bytes.byteLength } : {}) };
  },
};

function dateMs(d: string): number | null {
  return d ? Date.parse(`${d}T12:00:00Z`) : null;
}

const datePropOrEmpty: PropSchema = { type: "string", maxLength: 10, pattern: "^(\\d{4}-\\d{2}-\\d{2})?$", description: "YYYY-MM-DD; empty clears" };

const booksUpdate: Tool = {
  name: "books_update",
  title: "Books: edit a book",
  description: `Changes a book's details in BookFrog: title, authors, series, notes, tags, favourite, wish list, rating, cover link, start/finish dates and the editor's other fields. Only the fields given change; an empty text clears it. A cover photo (photo_base64 or photo_url: ${kindsText(COVER_KINDS)}, at most 8 MB; convert HEIC first) is uploaded like the editor's photo picker: it replaces the current cover (the old file goes to BookFrog's trash) and clears the cover link. For page or reading status use books_update_progress; to only remove a cover, books_remove_cover.`,
  input: schema({
    book: { type: "string", maxLength: 150, description: "Book id or title (from books_list)" },
    title: { type: "string", minLength: 1, maxLength: 300 },
    started_date: datePropOrEmpty,
    finished_date: datePropOrEmpty,
    ...bookProps(),
    ...coverPhotoProps,
  }, ["book"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const b = findBook((await library(ctx)).books, a.book);
    const photo = await bookCoverPhoto(ctx, a, "books_update");
    const want: Record<string, unknown> = {};
    if (a.title !== undefined) want.title = a.title;
    for (const [arg, key] of Object.entries(BOOK_TEXT)) if (a[arg] !== undefined) want[key] = a[arg] === "" ? null : a[arg];
    for (const [arg, key] of Object.entries(BOOK_NUM)) if (a[arg] !== undefined) want[key] = a[arg];
    for (const k of ["authors", "tags", "favorite", "wishlist"]) if (a[k] !== undefined) want[k] = a[k];
    if (a.started_date !== undefined) want.startedAt = dateMs(a.started_date);
    if (a.finished_date !== undefined) want.finishedAt = dateMs(a.finished_date);
    // BookEditorView.useImage: a picked photo clears the link.
    if (photo) want.coverUrl = null;
    if (!Object.keys(want).length) throw new ToolError("Nothing to change: give at least one field or a cover photo.");
    const same = (x: unknown, y: unknown) => JSON.stringify(x ?? null) === JSON.stringify(y ?? null) || ((x ?? "") === "" && (y ?? "") === "");
    const fields = Object.fromEntries(Object.entries(want).filter(([k, v]) => !same(b[k], v)));
    if (!Object.keys(fields).length && !photo) return { book: bookOut(b), changed: false };
    const r = Object.keys(fields).length ? await bridge(ctx, "patchBook", { id: b.id, fields }) : null;
    const changed = Object.keys(fields);
    if (!photo) return { book: bookOut(r?.book ?? { ...b, ...fields }), changed };
    const cover = await uploadBookCover(ctx, String(b.id), photo);
    return {
      book: bookOut(r?.book ?? { ...b, ...fields }), changed: [...changed, "cover"],
      cover: cover ?? true, cover_bytes: photo.bytes.byteLength, replaced_cover: b.cover || undefined,
    };
  },
};

const bookRefs: PropSchema = { type: "array", items: { type: "string", maxLength: 150 }, maxItems: 50, description: "Book ids or titles" };
const bookListRef: PropSchema = { type: "string", maxLength: 80, description: "List name or id" };

const booksCreateList: Tool = {
  name: "books_create_list",
  title: "Books: create a list",
  description: "Creates a BookFrog list (shelf), optionally with books in it.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 }, books: bookRefs }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const lib = await library(ctx);
    if (lib.lists.some((l) => norm(l.name) === norm(a.name))) throw new ToolError(`A book list "${a.name}" already exists.`);
    const ids = (a.books ?? []).map((r: string) => String(findBook(lib.books, r).id));
    const id = uuid();
    await bridge(ctx, "createList", { id, name: a.name });
    if (ids.length) await bridge(ctx, "addToList", { listId: id, bookIds: ids });
    return { created: { id, name: a.name, books: ids.length } };
  },
};

const booksRenameList: Tool = {
  name: "books_rename_list",
  title: "Books: rename a list",
  description: "Renames a BookFrog list (names are unique ignoring case).",
  input: schema({ list: bookListRef, name: { type: "string", minLength: 1, maxLength: 80 } }, ["list", "name"]),
  kind: "write",
  async run(ctx, a) {
    const lib = await library(ctx);
    const l = findBookList(lib.lists, a.list);
    if (lib.lists.some((x) => x.id !== l.id && norm(x.name) === norm(a.name))) throw new ToolError(`A book list "${a.name}" already exists.`);
    await bridge(ctx, "renameList", { id: l.id, name: a.name });
    return { renamed: l.name, to: a.name };
  },
};

const booksAddToList: Tool = {
  name: "books_add_to_list",
  title: "Books: add books to a list",
  description: "Puts books in a BookFrog list (books already in it are skipped).",
  input: schema({ list: bookListRef, books: bookRefs }, ["list", "books"]),
  kind: "write",
  async run(ctx, a) {
    const lib = await library(ctx);
    const l = findBookList(lib.lists, a.list);
    const ids = [...new Set((a.books as string[]).map((r) => String(findBook(lib.books, r).id)))].filter((id) => !l.bookIds.map(String).includes(id));
    if (ids.length) await bridge(ctx, "addToList", { listId: l.id, bookIds: ids });
    return { list: l.name, added: ids.length };
  },
};

const booksRemoveFromList: Tool = {
  name: "books_remove_from_list",
  title: "Books: remove books from a list",
  description: "Takes books out of a BookFrog list; the books stay in the library.",
  input: schema({ list: bookListRef, books: bookRefs }, ["list", "books"]),
  kind: "write",
  async run(ctx, a) {
    const lib = await library(ctx);
    const l = findBookList(lib.lists, a.list);
    const books = (a.books as string[]).map((r) => findBook(lib.books, r));
    const missing = books.filter((b) => !l.bookIds.map(String).includes(String(b.id)));
    if (missing.length) throw new ToolError(`${missing.map((b) => `"${b.title}"`).join(", ")} not in the list "${l.name}".`);
    await bridge(ctx, "removeFromList", { listId: l.id, bookIds: books.map((b) => String(b.id)) });
    return { list: l.name, removed: books.length };
  },
};

const booksReorderLists: Tool = {
  name: "books_reorder_lists",
  title: "Books: reorder lists",
  description: "Puts the given BookFrog lists first, in this order; the others follow as they were.",
  input: schema({ lists: { type: "array", items: { type: "string", maxLength: 80 }, maxItems: 100 } }, ["lists"]),
  kind: "write",
  async run(ctx, a) {
    const lists = (await library(ctx)).lists;
    const first = [...new Set((a.lists as string[]).map((r) => findBookList(lists, r).id))];
    const ids = [...first, ...lists.map((l) => l.id).filter((id) => !first.includes(id))];
    await bridge(ctx, "reorderLists", { ids });
    return { order: ids.map((id) => lists.find((l) => l.id === id)?.name ?? id) };
  },
};

const booksReorderList: Tool = {
  name: "books_reorder_list",
  title: "Books: reorder a list",
  description: "Puts the given books first in a BookFrog list, in this order; the others follow as they were.",
  input: schema({ list: bookListRef, books: bookRefs }, ["list", "books"]),
  kind: "write",
  async run(ctx, a) {
    const lib = await library(ctx);
    const l = findBookList(lib.lists, a.list);
    const current = l.bookIds.map(String);
    const first = [...new Set((a.books as string[]).map((r) => String(findBook(lib.books, r).id)))];
    const missing = first.filter((id) => !current.includes(id));
    if (missing.length) throw new ToolError(`${missing.map((id) => `"${lib.books.find((b) => String(b.id) === id)?.title ?? id}"`).join(", ")} not in the list "${l.name}".`);
    const bookIds = [...first, ...current.filter((id) => !first.includes(id))];
    await bridge(ctx, "reorderList", { listId: l.id, bookIds });
    return { list: l.name, books: bookIds.length };
  },
};

const bookFp = (b: any) => fingerprint(b.title, b.updatedAt ?? null, b.cover ?? null, b.coverUrl ?? null);

async function pinnedBook(ctx: ToolCtx, a: Record<string, any>): Promise<any> {
  const t = target(a);
  const b = (await library(ctx)).books.find((x) => String(x.id) === t.id);
  if (!b || bookFp(b) !== t.fp) throw changedSince("book");
  return b;
}

const booksRemove: Tool = {
  name: "books_remove",
  title: "Books: delete a book",
  description: "Prepares deleting a book from BookFrog with its cover and reading history. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ book: { type: "string", maxLength: 150, description: "Book id or title" } }, ["book"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const b = findBook((await library(ctx)).books, a.book);
    const by = Array.isArray(b.authors) && b.authors.length ? ` by ${b.authors.join(", ")}` : "";
    return { summary: `Delete the book "${b.title}"${by} (id ${b.id}, ${b.status ?? "not-started"}) from BookFrog`, args: { target: { id: String(b.id), fp: bookFp(b) } } };
  },
  async run(ctx, a) {
    const b = await pinnedBook(ctx, a);
    await bridge(ctx, "deleteBook", { id: b.id });
    return { deleted: b.title };
  },
};

const booksRemoveCover: Tool = {
  name: "books_remove_cover",
  title: "Books: remove a cover",
  description: "Prepares removing a book's cover (the uploaded image and the cover link). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ book: { type: "string", maxLength: 150 } }, ["book"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const b = findBook((await library(ctx)).books, a.book);
    if (!b.cover && !b.coverUrl) throw new ToolError(`"${b.title}" has no cover.`);
    return { summary: `Remove the cover of "${b.title}" (id ${b.id})`, args: { target: { id: String(b.id), fp: bookFp(b) } } };
  },
  async run(ctx, a) {
    const b = await pinnedBook(ctx, a);
    if (b.cover) await bridge(ctx, "deleteCover", { bookId: b.id });
    if (b.coverUrl) await bridge(ctx, "patchBook", { id: b.id, fields: { coverUrl: null } });
    return { book: b.title, cover_removed: true };
  },
};

const booksDeleteList: Tool = {
  name: "books_delete_list",
  title: "Books: delete a list",
  description: "Prepares deleting a BookFrog list; its books stay in the library. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ list: bookListRef }, ["list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const l = findBookList((await library(ctx)).lists, a.list);
    return { summary: `Delete the book list "${l.name}" (${plural(l.bookIds.length, "book")} stay in the library)`, args: { target: { id: l.id, fp: fingerprint(l.name, l.bookIds) } } };
  },
  async run(ctx, a) {
    const t = target(a);
    const l = (await library(ctx)).lists.find((x) => x.id === t.id);
    if (!l || fingerprint(l.name, l.bookIds) !== t.fp) throw changedSince("list");
    await bridge(ctx, "deleteList", { id: l.id });
    return { deleted: l.name };
  },
};

// MARK: FrogShop

const itemId: PropSchema = { type: "integer", minimum: 1, maximum: 1_000_000_000, description: "Item id (from shop_inventory)" };

async function shopItem(ctx: ToolCtx, id: number): Promise<{ oggetto: any; annunci: any[] }> {
  const r = await callService<any>(ctx, "frogshop", `api/oggetto/${id}`);
  if (!r?.oggetto) throw new ToolError(`No FrogShop item ${id}`);
  return { oggetto: r.oggetto, annunci: Array.isArray(r.annunci) ? r.annunci : [] };
}

async function containerId(ctx: ToolCtx, numero: number): Promise<number> {
  const m = await mirror(ctx);
  const c = m.recipiente.find((r) => r.numero === numero);
  if (!c) throw new ToolError(`No container ${numero}. Containers: ${m.recipiente.map((r) => r.numero).join(", ")}.`);
  return c.id;
}

const shopPost = (ctx: ToolCtx, path: string, body: unknown) => callService<any>(ctx, "frogshop", path, { method: "POST", body });

// FrogShop photos: the app sends each one as a raw JPEG (ShopImages: 400 px on the long side, quality 0.85) to
// POST api/oggetto/<id>/foto, which takes at most 2,000,000 bytes, appends it after the item's photos (the first is
// the cover) and answers the photo's id (the same id when that photo is already on the item, 409 when on another).

const SHOP_PHOTO_KINDS: readonly PhotoKind[] = ["jpeg"];
const SHOP_PHOTO_MAX = 2_000_000;
const SHOP_UPLOAD_TIMEOUT_MS = 60_000;
const SHOP_PHOTO_TEXT = "JPEG only (convert PNG, HEIC and others first), at most 2 MB: FrogShop keeps photos as small thumbnails (the app sends them at 400 px on the long side), so shrink big ones first";

async function shopPhoto(ctx: ToolCtx, a: Record<string, any>, tool: string): Promise<InPhoto> {
  const p = await inputPhoto(ctx, a, tool, { kinds: SHOP_PHOTO_KINDS });
  if (p.bytes.byteLength > SHOP_PHOTO_MAX) {
    throw new ToolError(`The photo is ${sizeText(p.bytes.byteLength)}; FrogShop takes at most 2 MB. Shrink it first (the app sends 400 px on the long side, JPEG quality 0.85).`);
  }
  return p;
}

async function uploadShopPhoto(ctx: ToolCtx, id: number, p: InPhoto): Promise<number> {
  let r: any;
  try {
    r = await callService<any>(ctx, "frogshop", `api/oggetto/${id}/foto`, { raw: { bytes: p.bytes, type: "image/jpeg" }, timeoutMs: SHOP_UPLOAD_TIMEOUT_MS });
  } catch (e) {
    if (e instanceof ToolError && /answered 409/.test(e.message)) {
      const other = /«([^»]*)»/.exec(e.message)?.[1];
      throw new ToolError(`That photo is already on another FrogShop item${other ? ` («${other}»)` : ""}.`);
    }
    throw e;
  }
  const photoId = num(r?.foto_id);
  if (photoId === undefined) throw new ToolError("FrogShop did not answer with the photo's id.");
  return photoId;
}

const shopCreate: Tool = {
  name: "shop_create_item",
  title: "FrogShop: add an item",
  description:
    "Adds an item to the FrogShop inventory, optionally in a container (by its number), with a marketplace link that becomes its first listing, " +
    `and with a photo (photo_base64 or photo_url), which becomes its cover. Photo: ${SHOP_PHOTO_TEXT}. Add more photos afterwards with shop_add_photo.`,
  input: schema({
    title: { type: "string", minLength: 1, maxLength: 300 },
    container: { type: "integer", minimum: 0, maximum: 100000, description: "Container number" },
    link: { type: "string", format: "uri", maxLength: 1000 },
    ...photoProps("The item's photo (its cover)", SHOP_PHOTO_KINDS),
  }, ["title"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    // The photo is read and checked first: a bad one must not leave an item without it.
    const photo = hasFile(a) ? await shopPhoto(ctx, a, "shop_create_item") : undefined;
    const body: Record<string, unknown> = { titolo: a.title, rif: uuid() };
    if (a.container !== undefined) body.recipiente_id = await containerId(ctx, a.container);
    if (a.link) body.link = a.link;
    const r = await shopPost(ctx, "api/articolo", body);
    const out: Record<string, unknown> = { id: r?.oggetto_id, listing_id: r?.annuncio_id ?? undefined, title: a.title };
    if (photo) {
      const id = num(r?.oggetto_id);
      if (id === undefined) throw new ToolError("FrogShop created the item but did not answer its id, so the photo was not added. Find it with shop_inventory and use shop_add_photo.");
      try {
        out.photo_id = await uploadShopPhoto(ctx, id, photo);
      } catch (e) {
        if (e instanceof ToolError) throw new ToolError(`The item was created (id ${id}) but its photo was not added: ${e.message} Retry with shop_add_photo.`);
        throw e;
      }
    }
    return out;
  },
};

const shopAddPhoto: Tool = {
  name: "shop_add_photo",
  title: "FrogShop: add a photo to an item",
  description:
    "Adds a photo to a FrogShop item (photo_base64 or photo_url), after its other photos; the first photo is the item's cover, and there is no reordering. " +
    `${SHOP_PHOTO_TEXT}. The same photo twice on the item is reported as already there; a photo already on another item is refused.`,
  input: schema({ id: itemId, ...photoProps("The photo", SHOP_PHOTO_KINDS) }, ["id"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    if (!hasFile(a)) throw new ToolError("Give the photo as photo_base64 or photo_url.");
    const photo = await shopPhoto(ctx, a, "shop_add_photo");
    const r = await callService<any>(ctx, "frogshop", `api/oggetto/${a.id}`);
    if (!r?.oggetto) throw new ToolError(`No FrogShop item ${a.id}`);
    const before: number[] = (Array.isArray(r.foto) ? r.foto : []).map((f: any) => num(f?.id)).filter((x: number | undefined): x is number => x !== undefined);
    const photoId = await uploadShopPhoto(ctx, a.id, photo);
    if (before.includes(photoId)) return { id: a.id, title: r.oggetto.titolo, photo_id: photoId, already_there: true };
    // The detail lists at most 12 photos: past that the position is unknown.
    const position = before.length < 12 ? before.length + 1 : undefined;
    return { id: a.id, title: r.oggetto.titolo, photo_id: photoId, position, cover: before.length === 0, bytes: photo.bytes.byteLength };
  },
};

const shopUpdate: Tool = {
  name: "shop_update_item",
  title: "FrogShop: edit an item",
  description: "Changes a FrogShop item's title or notes (empty notes clear them) or moves it to another container (no_container: true takes it out of any). To add a photo use shop_add_photo.",
  input: schema({ id: itemId, title: { type: "string", minLength: 1, maxLength: 300 }, note: { type: "string", maxLength: 5000 }, container: { type: "integer", minimum: 0, maximum: 100000 }, no_container: { type: "boolean" } }, ["id"]),
  kind: "write",
  async run(ctx, a) {
    if (a.title === undefined && a.note === undefined && a.container === undefined && !a.no_container) throw new ToolError("Nothing to change: give a title, note or container.");
    if (a.container !== undefined && a.no_container) throw new ToolError("Give a container or no_container, not both");
    const { oggetto } = await shopItem(ctx, a.id);
    const done: string[] = [];
    if (a.title !== undefined) {
      await shopPost(ctx, `api/oggetto/${a.id}/correggi`, { titolo: a.title });
      done.push("title");
    }
    if (a.note !== undefined) {
      await shopPost(ctx, `api/oggetto/${a.id}/correggi`, { note: a.note === "" ? null : a.note });
      done.push("note");
    }
    if (a.container !== undefined || a.no_container) {
      await shopPost(ctx, `api/oggetto/${a.id}/sposta`, { recipiente_id: a.no_container ? null : await containerId(ctx, a.container) });
      done.push("container");
    }
    return { id: a.id, title: a.title ?? oggetto.titolo, changed: done };
  },
};

const shopSold: Tool = {
  name: "shop_mark_sold",
  title: "FrogShop: mark sold",
  description: "Marks a FrogShop item sold, optionally with the amount and the listing it sold through (needed when it has several). It goes to the trash as sold, where shop_restore can bring it back.",
  input: schema({ id: itemId, amount: { type: "number", minimum: 0, maximum: 1_000_000 }, listing_id: { type: "integer", minimum: 1, maximum: 1_000_000_000 } }, ["id"]),
  kind: "write",
  async run(ctx, a) {
    const { oggetto, annunci } = await shopItem(ctx, a.id);
    if (oggetto.cestinato_il) throw new ToolError(`"${oggetto.titolo}" is already in the trash${oggetto.stato === "venduto" ? " as sold" : ""}.`);
    let listing = a.listing_id;
    if (listing !== undefined && !annunci.some((l) => l.id === listing)) throw new ToolError(`Listing ${listing} is not one of this item's (${annunci.map((l) => l.id).join(", ") || "none"}).`);
    if (listing === undefined && annunci.length === 1) listing = annunci[0].id;
    if (listing === undefined && annunci.length > 1 && a.amount !== undefined) {
      throw new ToolError(`"${oggetto.titolo}" has several listings: pass listing_id (${annunci.map((l) => `${l.id} ${l.piattaforma}`).join(", ")}).`);
    }
    const body: Record<string, unknown> = {};
    if (a.amount !== undefined) body.importo = a.amount;
    if (listing !== undefined) body.annuncio_id = listing;
    await shopPost(ctx, `api/oggetto/${a.id}/venduto`, body);
    return { sold: oggetto.titolo, amount: a.amount, listing_id: listing };
  },
};

const shopRestore: Tool = {
  name: "shop_restore",
  title: "FrogShop: restore from the trash",
  description: "Brings a FrogShop item back from the trash (thrown away or sold by mistake) into the inventory.",
  input: schema({ id: itemId }, ["id"]),
  kind: "write",
  async run(ctx, a) {
    const { oggetto } = await shopItem(ctx, a.id);
    if (!oggetto.cestinato_il) throw new ToolError(`"${oggetto.titolo}" is not in the trash.`);
    await shopPost(ctx, `api/oggetto/${a.id}/ripristina`, {});
    return { restored: oggetto.titolo };
  },
};

const shopPrice: Tool = {
  name: "shop_set_price",
  title: "FrogShop: set a listing's price",
  description: "Sets the asking price of one FrogShop listing (listing_id from shop_inventory or shop_item), or removes it with clear: true.",
  input: schema({ listing_id: { type: "integer", minimum: 1, maximum: 1_000_000_000 }, price: { type: "number", minimum: 0, maximum: 1_000_000 }, clear: { type: "boolean" } }, ["listing_id"]),
  kind: "write",
  async run(ctx, a) {
    if ((a.price === undefined) === !a.clear) throw new ToolError("Give a price or clear: true");
    await shopPost(ctx, `api/annuncio/${a.listing_id}/prezzo`, { prezzo: a.clear ? null : a.price });
    return { listing_id: a.listing_id, price: a.clear ? null : a.price };
  },
};

const shopLink: Tool = {
  name: "shop_attach_link",
  title: "FrogShop: attach a listing link",
  description: "Links a marketplace listing (eBay, Vinted, Subito… URL) to a FrogShop item; FrogShop reads platform and price from it.",
  input: schema({ id: itemId, url: { type: "string", format: "uri", maxLength: 1000 } }, ["id", "url"]),
  kind: "write",
  async run(ctx, a) {
    const r = await shopPost(ctx, `api/oggetto/${a.id}/collega`, { link: a.url, rif: uuid() });
    return { id: a.id, listing_id: r?.annuncio_id };
  },
};

const shopFp = (o: any) => fingerprint(o.titolo, o.stato, o.cestinato_il ?? null);

async function pinnedShop(ctx: ToolCtx, a: Record<string, any>): Promise<any> {
  const t = target(a);
  const { oggetto } = await orGone(shopItem(ctx, Number(t.id)), "item");
  if (shopFp(oggetto) !== t.fp) throw changedSince("item");
  return oggetto;
}

const shopTrash: Tool = {
  name: "shop_trash",
  title: "FrogShop: throw an item away",
  description: "Prepares moving a FrogShop item to the trash (thrown away, not sold); shop_restore brings it back. Returns a pending action; it runs only through confirm_action after Andrea says yes. For a sale use shop_mark_sold.",
  input: schema({ id: itemId }, ["id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { oggetto, annunci } = await shopItem(ctx, a.id);
    if (oggetto.cestinato_il) throw new ToolError(`"${oggetto.titolo}" is already in the trash.`);
    return {
      summary: `Throw away "${oggetto.titolo}" (item ${a.id}${annunci.length ? `, ${plural(annunci.length, "listing")}` : ""}) into the FrogShop trash`,
      args: { target: { id: String(a.id), fp: shopFp(oggetto) } },
    };
  },
  async run(ctx, a) {
    const o = await pinnedShop(ctx, a);
    await shopPost(ctx, `api/oggetto/${o.id}/butta`, {});
    return { trashed: o.titolo };
  },
};

const shopDelete: Tool = {
  name: "shop_delete",
  title: "FrogShop: delete an item forever",
  description: "Prepares deleting a FrogShop item from the trash for good, with its photos and listings. Only items already in the trash (shop_trash or sold). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ id: itemId }, ["id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { oggetto } = await shopItem(ctx, a.id);
    if (!oggetto.cestinato_il) throw new ToolError(`"${oggetto.titolo}" is not in the trash: throw it away first with shop_trash.`);
    return { summary: `Delete "${oggetto.titolo}" (item ${a.id}) forever, with its photos and listings`, args: { target: { id: String(a.id), fp: shopFp(oggetto) } } };
  },
  async run(ctx, a) {
    const o = await pinnedShop(ctx, a);
    await shopPost(ctx, `api/oggetto/${o.id}/elimina`, { conferma: "ELIMINA" });
    return { deleted: o.titolo };
  },
};

// MARK: Social

const channelId: PropSchema = { type: "string", minLength: 1, maxLength: 80, description: "Channel id (from social_channels)" };

async function channels(ctx: ToolCtx): Promise<any[]> {
  const list = await callService<any[]>(ctx, "bufferbuddy", `${V2}channels`);
  return Array.isArray(list) ? list : [];
}

function channelName(c: any): string {
  return c?.label || c?.display_name || c?.name || c?.service || String(c?.id);
}

async function findChannel(ctx: ToolCtx, id: string): Promise<any> {
  const all = await channels(ctx);
  const c = all.find((x) => String(x.id) === id);
  if (!c) throw new ToolError(`No channel ${id}. Channels: ${all.map((x) => `${x.id} (${channelName(x)})`).join(", ")}.`);
  return c;
}

function isoAt(s: string): string {
  const t = Date.parse(s);
  if (!Number.isFinite(t)) throw new ToolError("scheduled_at must be an ISO date-time");
  return new Date(t).toISOString();
}

/** Why a draft can't be edited or moved now (scheduled, or in Buffer / no longer pending or failed), or null when it can. */
function lockedReason(d: any): string | null {
  if (d?.scheduled_at) return `scheduled for ${d.scheduled_at}`;
  if (!["pending", "failed"].includes(d?.status)) return String(d?.status ?? "unknown");
  return null;
}

const socialUpdate: Tool = {
  name: "social_update_draft",
  title: "Social: edit a draft",
  description:
    "Changes a Social draft's text, tags, channel or photos. Only an unscheduled pending or failed draft can change: a scheduled one " +
    "or a post in Buffer must be taken back with social_unqueue first (and scheduled again with social_schedule_post). Photos: remove_media drops items by position (media_items in social_queue), then new photos are added " +
    "at the end: one by content or address (photo_base64 / photo_url) and more by address (photo_urls), JPEG, PNG or WebP, at most " +
    "10 MB each (convert HEIC and GIF first; videos only from the app), within the channel's limits like the app. Removed files are " +
    "deleted from BufferBuddy when no other draft uses them. Scheduling stays with social_schedule_post.",
  input: schema({
    draft_id: draftId, text: { type: "string", minLength: 1, maxLength: 5000 }, tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    channel_id: channelId,
    ...socialPhotoProps("A photo to add at the end"),
    remove_media: { type: "array", items: { type: "integer", minimum: 1, maximum: 50 }, maxItems: 10, description: "Positions (from 1) of media to remove, as in media_items" },
  }, ["draft_id"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const body: Record<string, unknown> = {};
    for (const k of ["text", "tags", "channel_id"]) if (a[k] !== undefined) body[k] = a[k];
    const adding = photoCount(a);
    const removing: number[] = [...new Set<number>(a.remove_media ?? [])];
    if (!Object.keys(body).length && !adding && !removing.length) throw new ToolError("Nothing to change: give text, tags, channel_id, photos or remove_media.");
    const d = await getDraft(ctx, a.draft_id);
    if (["published", "sending"].includes(d?.status)) throw new ToolError(`Draft #${a.draft_id} is ${d.status}: it can't be edited.`);
    // What a confirmed schedule publishes must not change behind it: any edit needs an unscheduled draft.
    const blocked = lockedReason(d);
    if (blocked) {
      throw new ToolError(
        `Draft #${a.draft_id} is ${blocked}: it can be edited only while it is unscheduled. ` +
        "Unqueue it first (social_unqueue), edit it, then schedule it again with social_schedule_post.",
      );
    }
    const touchesMedia = adding > 0 || removing.length > 0;
    const current = mediaOf(d);
    const bad = removing.filter((p) => p > current.length);
    if (bad.length) throw new ToolError(`Draft #${a.draft_id} has ${current.length} media item${current.length === 1 ? "" : "s"}: there is no position ${bad.join(", ")}.`);
    const kept = current.filter((_, i) => !removing.includes(i + 1));
    let warnings: string[] = [];
    // The network's rules, as the app checks them, when the media or the network change (before anything is uploaded).
    if (touchesMedia || (a.channel_id !== undefined && current.length)) {
      const service = a.channel_id !== undefined ? (await draftChannel(ctx, a.channel_id)).service : d?.channel_service;
      const issues = mediaIssues(service, [...kept.map((m) => m.type), ...Array<"image">(adding).fill("image")], d?.platform_metadata);
      refuseBlocking(issues);
      warnings = issues.warnings;
    }
    const added = adding ? await uploadPhotos(ctx, a, "social_update_draft") : [];
    if (touchesMedia) body.media = [...kept, ...added];
    let r: any;
    try {
      r = await callService(ctx, "bufferbuddy", `${V2}drafts/${a.draft_id}`, { method: "PATCH", body });
    } catch (e) {
      await discardUploads(ctx, added);
      throw e;
    }
    return {
      draft: draftOut(r), photos_added: added.length || undefined, media_removed: removing.length || undefined,
      warnings: warnings.length ? warnings : undefined,
    };
  },
};

const socialUnqueue: Tool = {
  name: "social_unqueue",
  title: "Social: take a post out of Buffer",
  description: "Takes a scheduled post out of the Buffer queue and keeps it as an unscheduled draft (nothing is deleted).",
  input: schema({ draft_id: draftId }, ["draft_id"]),
  kind: "write",
  async run(ctx, a) {
    await callService(ctx, "bufferbuddy", `${V2}drafts/${a.draft_id}/unqueue`, { method: "POST", body: {} });
    return { unqueued: a.draft_id };
  },
};

const socialDuplicate: Tool = {
  name: "social_duplicate_draft",
  title: "Social: duplicate a draft",
  description: "Copies a Social draft (text, tags, media) as a new unscheduled draft, optionally for another channel.",
  input: schema({ draft_id: draftId, channel_id: channelId }, ["draft_id"]),
  kind: "write",
  async run(ctx, a) {
    const body: Record<string, unknown> = { client_id: uuid() };
    if (a.channel_id) body.channel_id = a.channel_id;
    const r = await callService<any>(ctx, "bufferbuddy", `${V2}drafts/${a.draft_id}/duplicate`, { method: "POST", body });
    return { duplicated: a.draft_id, draft: r?.id ? draftOut(r) : undefined };
  },
};

const socialMove: Tool = {
  name: "social_move_drafts",
  title: "Social: move drafts to a channel",
  description:
    "Moves Social drafts to another channel in one go. Only unscheduled pending or failed drafts move: a scheduled one or a post " +
    "in Buffer must be taken back with social_unqueue first; then nothing is moved.",
  input: schema({ draft_ids: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 100, description: "Draft ids" }, channel_id: channelId }, ["draft_ids", "channel_id"]),
  kind: "write",
  async run(ctx, a) {
    const refs: string[] = [...new Set<string>(a.draft_ids)];
    if (!refs.length) throw new ToolError("Give at least one draft id");
    // Same rule as social_update_draft: a confirmed schedule must not change channel behind it. All or nothing.
    const found = await Promise.all(refs.map((r) => callService<any>(ctx, "bufferbuddy", `${V2}drafts/${encodeURIComponent(r)}`).catch((e) => {
      if (e instanceof ToolError && /answered 404/.test(e.message)) return null;
      throw e;
    })));
    const missing = refs.filter((_, i) => !found[i]);
    if (missing.length) throw new ToolError(`No draft ${missing.map((r) => `#${r}`).join(", ")}: nothing was moved. Find the ids with social_queue.`);
    const locked = refs.map((r, i) => ({ r, why: lockedReason(found[i]) })).filter((x) => x.why);
    if (locked.length) {
      throw new ToolError(
        `${locked.map((x) => `Draft #${x.r} is ${x.why}`).join("; ")}: nothing was moved. Unqueue ${locked.length === 1 ? "it" : "them"} first ` +
        "(social_unqueue), move, then schedule again with social_schedule_post.",
      );
    }
    const r = await callService<any>(ctx, "bufferbuddy", `${V2}drafts/bulk`, { method: "POST", body: { refs, action: "move", channel_id: a.channel_id } });
    const failed = Array.isArray(r?.failed) && r.failed.length ? r.failed : undefined;
    return { moved: typeof r?.done === "number" ? r.done : refs.length, channel_id: a.channel_id, failed };
  },
};

const socialChannel: Tool = {
  name: "social_update_channel",
  title: "Social: channel settings",
  description: "Changes a Social channel: label and kind (empty clears), scheduling type (automatic or notification), the auto-filler and the queue size it keeps.",
  input: schema({
    channel_id: channelId, label: { type: "string", maxLength: 80 }, kind: { type: "string", maxLength: 40 },
    scheduling_type: { type: "string", enum: ["automatic", "notification"] }, auto_fill: { type: "boolean" }, max_queue: { type: "integer", minimum: 1, maximum: 100 },
  }, ["channel_id"]),
  kind: "write",
  async run(ctx, a) {
    const body: Record<string, unknown> = {};
    if (a.label !== undefined) body.label = a.label || null;
    if (a.kind !== undefined) body.kind = a.kind || null;
    if (a.scheduling_type !== undefined) body.scheduling_type = a.scheduling_type;
    if (a.auto_fill !== undefined) body.filler_enabled = a.auto_fill;
    if (a.max_queue !== undefined) body.max_queue = a.max_queue;
    if (!Object.keys(body).length) throw new ToolError("Nothing to change");
    await callService(ctx, "bufferbuddy", `${V2}channels/${encodeURIComponent(a.channel_id)}`, { method: "PATCH", body });
    return { channel_id: a.channel_id, changed: Object.keys(body) };
  },
};

const socialRestoreChannel: Tool = {
  name: "social_restore_channel",
  title: "Social: restore a channel",
  description: "Brings a retired Social channel back with its drafts.",
  input: schema({ channel_id: channelId }, ["channel_id"]),
  kind: "write",
  async run(ctx, a) {
    await callService(ctx, "bufferbuddy", `${V2}channels/${encodeURIComponent(a.channel_id)}/restore`, { method: "POST", body: {} });
    return { restored: a.channel_id };
  },
};

const socialSettings: Tool = {
  name: "social_settings",
  title: "Social: settings",
  description: "Changes the Social settings: default channel, the daily queue check and its hour (UTC), the Buffer organization and the Buffer plan (free or paid).",
  input: schema({
    default_channel_id: channelId, daily_check: { type: "boolean" }, check_hour_utc: { type: "integer", minimum: 0, maximum: 23 },
    organization_id: { type: "string", maxLength: 80 }, buffer_plan: { type: "string", enum: ["free", "paid"] },
  }),
  kind: "write",
  async run(ctx, a) {
    const body: Record<string, unknown> = {};
    if (a.organization_id) body.organization_id = a.organization_id;
    if (a.default_channel_id) body.active_channel_id = a.default_channel_id;
    if (a.daily_check !== undefined) body.daily_cron_enabled = a.daily_check;
    if (a.check_hour_utc !== undefined) body.cron_hour_utc = a.check_hour_utc;
    if (!Object.keys(body).length && !a.buffer_plan) throw new ToolError("Nothing to change");
    if (Object.keys(body).length) await callService(ctx, "bufferbuddy", `${V2}config`, { method: "POST", body });
    if (a.buffer_plan) await callService(ctx, "bufferbuddy", `${V2}config`, { method: "POST", body: { buffer_plan: a.buffer_plan } });
    return { changed: [...Object.keys(body), ...(a.buffer_plan ? ["buffer_plan"] : [])] };
  },
};

const socialRefresh: Tool = {
  name: "social_refresh_channels",
  title: "Social: refresh channels from Buffer",
  description: "Reloads the channel list from Buffer (new or reconnected accounts).",
  input: schema({}),
  kind: "write",
  async run(ctx) {
    const r = await callService<any>(ctx, "bufferbuddy", `${V2}channels/refresh`, { method: "POST" });
    return { refreshed: true, channels: Array.isArray(r?.channels) ? r.channels.length : undefined, error: r?.error ?? undefined };
  },
};

const socialSync: Tool = {
  name: "social_sync_status",
  title: "Social: check Buffer for sent posts",
  description: "Asks BufferBuddy to read from Buffer which queued posts went out or failed.",
  input: schema({}),
  kind: "write",
  async run(ctx) {
    await callService(ctx, "bufferbuddy", `${V2}sync-status`, { method: "POST" });
    return { synced: true };
  },
};

const socialActivity: Tool = {
  name: "social_activity",
  title: "Social: activity log",
  description: "The Social activity log (drafts created, scheduled, published, failed, filled…), newest first.",
  input: schema({ limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const r = await callService<any[]>(ctx, "bufferbuddy", `${V2}activity`, { query: { limit: a.limit ?? 25 } });
    return { entries: Array.isArray(r) ? r : [] };
  },
};

const socialRetry: Tool = {
  name: "social_retry",
  title: "Social: retry a failed post",
  description: "Prepares sending a failed Social post to Buffer again, at its time or a new scheduled_at. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ draft_id: draftId, scheduled_at: { type: "string", maxLength: 40, description: "Optional new time, ISO 8601 with time zone" } }, ["draft_id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const at = a.scheduled_at ? isoAt(a.scheduled_at) : undefined;
    const d = await getDraft(ctx, a.draft_id);
    if (d?.status !== "failed") throw new ToolError(`Draft #${a.draft_id} is ${d?.status}: only failed posts can be retried.`);
    return {
      summary: `Retry ${describe(d)}${at ? ` for ${at}` : ""}${d.last_error ? ` (it failed: ${String(d.last_error).slice(0, 100)})` : ""}`,
      args: { target: { id: String(a.draft_id), fp: draftFp(d) }, scheduled_at: at },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    await pinnedDraft(ctx, a);
    await callService(ctx, "bufferbuddy", `${V2}drafts/${t.id}/retry`, { method: "POST", body: a.scheduled_at ? { scheduled_at: a.scheduled_at } : {} });
    return { retried: Number(t.id) };
  },
};

const socialRetire: Tool = {
  name: "social_retire_channel",
  title: "Social: retire a channel",
  description: "Prepares retiring a Social channel; its unsent drafts are kept, moved to another channel (to) or deleted. Returns a pending action; it runs only through confirm_action after Andrea says yes. social_restore_channel undoes it.",
  input: schema({ channel_id: channelId, unsent: { type: "string", enum: ["keep", "move", "delete"] }, to: channelId }, ["channel_id", "unsent"]),
  kind: "confirm",
  async summarize(ctx, a) {
    if (a.unsent === "move" && !a.to) throw new ToolError("Moving the unsent drafts needs to: the channel id that gets them");
    const c = await findChannel(ctx, a.channel_id);
    const dest = a.unsent === "move" ? await findChannel(ctx, a.to) : null;
    const what = a.unsent === "keep" ? "keeping its unsent drafts" : a.unsent === "move" ? `moving its unsent drafts to ${channelName(dest)}` : "deleting its unsent drafts";
    return {
      summary: `Retire the channel ${channelName(c)} (${c.service ?? "?"}, id ${c.id}), ${what}`,
      args: { target: { id: String(c.id), fp: fingerprint(c.retired_at ?? null) }, unsent: a.unsent, to: a.unsent === "move" ? a.to : undefined },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const c = (await channels(ctx)).find((x) => String(x.id) === t.id);
    if (!c || fingerprint(c.retired_at ?? null) !== t.fp) throw changedSince("channel");
    const body: Record<string, unknown> = { unsent: a.unsent };
    if (a.to) body.to = a.to;
    await callService(ctx, "bufferbuddy", `${V2}channels/${encodeURIComponent(t.id)}/retire`, { method: "POST", body });
    return { retired: channelName(c) };
  },
};

const socialClear: Tool = {
  name: "social_clear_archive",
  title: "Social: clear the archive",
  description: "Prepares deleting the published posts kept in the Social archive (of one channel, or all). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ channel_id: channelId }),
  kind: "confirm",
  async summarize(ctx, a) {
    if (!a.channel_id) return "Delete every published post in the Social archive of all channels";
    const c = await findChannel(ctx, a.channel_id);
    const n = num(c.counts?.archive);
    return `Delete ${n !== undefined ? plural(n, "published post") : "the published posts"} in the Social archive of ${channelName(c)}`;
  },
  async run(ctx, a) {
    await callService(ctx, "bufferbuddy", `${V2}clear-archive`, { method: "POST", query: { channel_id: a.channel_id } });
    return { cleared: a.channel_id ?? "all" };
  },
};

const socialFill: Tool = {
  name: "social_fill_queue",
  title: "Social: fill the Buffer queue now",
  description: "Prepares running the queue check now: pending drafts are sent to Buffer until each channel's queue is full (one channel or all). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ channel_id: channelId }),
  kind: "confirm",
  async summarize(ctx, a) {
    const name = a.channel_id ? channelName(await findChannel(ctx, a.channel_id)) : "every channel with the auto-filler on";
    return `Send pending drafts to Buffer now to fill the queue of ${name}`;
  },
  async run(ctx, a) {
    return callService(ctx, "bufferbuddy", `${V2}check-and-fill`, { method: "POST", query: { channel_id: a.channel_id } });
  },
};

// MARK: Presence

const platformProp: PropSchema = { type: "string", enum: [...PLATFORMS] };

async function writeConfig(ctx: ToolCtx, cfg: Record<string, string>): Promise<void> {
  await ctx.env.BACKUP.put(CONFIG_KEY, JSON.stringify(cfg), { httpMetadata: { contentType: "application/json" } });
}

const presenceProfiles: Tool = {
  name: "presence_profiles",
  title: "Presence: tracked profiles",
  description: "The profile handles Presence tracks (YouTube, Scopus, LinkedIn, TikTok, Instagram, Google Scholar). For the numbers use presence_metrics.",
  input: schema({}),
  kind: "read",
  async run(ctx) {
    return { profiles: await readConfig(ctx.env.BACKUP), platforms: PLATFORMS };
  },
};

const presenceAdd: Tool = {
  name: "presence_add_profile",
  title: "Presence: set a profile",
  description: "Sets (or replaces) the handle Presence tracks on a platform: a @handle, channel id or profile link (Scholar and Scopus links are reduced to the id). The next daily snapshot measures it; presence_snapshot_now measures at once.",
  input: schema({ platform: platformProp, handle: { type: "string", minLength: 1, maxLength: 200 } }, ["platform", "handle"]),
  kind: "write",
  async run(ctx, a) {
    const cfg = cleanConfig({ ...(await readConfig(ctx.env.BACKUP)), [a.platform]: a.handle }) as Record<string, string> | null;
    if (!cfg?.[a.platform]) throw new ToolError("That handle can't be stored");
    await writeConfig(ctx, cfg);
    return { platform: a.platform, handle: cfg[a.platform] };
  },
};

const presenceRemove: Tool = {
  name: "presence_remove_profile",
  title: "Presence: stop tracking a platform",
  description: "Stops Presence tracking a platform (its past snapshots stay).",
  input: schema({ platform: platformProp }, ["platform"]),
  kind: "write",
  async run(ctx, a) {
    const cfg = { ...(await readConfig(ctx.env.BACKUP)) } as Record<string, string>;
    if (!cfg[a.platform]) throw new ToolError(`No ${a.platform} profile is tracked.`);
    delete cfg[a.platform];
    await writeConfig(ctx, cfg);
    return { removed: a.platform };
  },
};

const presenceSnapshot: Tool = {
  name: "presence_snapshot_now",
  title: "Presence: take a snapshot now",
  description: "Measures every tracked profile now and stores today's Presence snapshot (merged with an earlier one of today). Scopus from the university network is measured by the phone, not here.",
  input: schema({}),
  kind: "write",
  async run(ctx) {
    const s = await runPresence(ctx.env as any, ctx.fetch, ctx.now);
    return { date: s.date, platforms: s.readings.map((r) => ({ platform: r.platform, status: r.status, metrics: r.metrics, error: r.error })) };
  },
};

// MARK: ExploreIT

interface Photo { id: string; filename: string; hashtags: string; rating: number; timestamp: number }

async function photos(ctx: ToolCtx): Promise<Photo[]> {
  const list = await callService<any[]>(ctx, "exploreit", "api/photos");
  return (Array.isArray(list) ? list : []).map((p) => ({
    id: String(p.id), filename: String(p.filename ?? ""), hashtags: String(p.hashtags ?? ""), rating: num(p.rating) ?? 0, timestamp: num(p.timestamp) ?? 0,
  }));
}

/** ExploreTags.parse: split on spaces/commas, one leading # off, lower case, no repeats. */
export function parseTags(s: string): string[] {
  const out: string[] = [];
  for (const piece of s.split(/[\s,]+/)) {
    const t = piece.replace(/^#/, "").trim().toLowerCase();
    if (t && !out.includes(t)) out.push(t);
  }
  return out;
}

/** ExploreStore.nextTs: later than the stored one. */
function nextTsAfter(old: number, now: number): number {
  return old >= now ? old + 1 : now;
}

async function setting(ctx: ToolCtx, key: string): Promise<{ value: string | null; timestamp: number }> {
  const r = await callService<any>(ctx, "exploreit", `api/settings/${key}`).catch(() => null);
  return { value: typeof r?.value === "string" ? r.value : null, timestamp: num(r?.timestamp) ?? 0 };
}

function decodeOrder(v: string | null): string[] {
  try {
    const a = JSON.parse(v ?? "[]");
    return Array.isArray(a) ? a.filter((x) => typeof x === "string") : [];
  } catch {
    return [];
  }
}

function decodeTexts(v: string | null): Map<number, string> {
  const out = new Map<number, string>();
  try {
    const o = JSON.parse(v ?? "{}");
    if (o && typeof o === "object") for (const [k, t] of Object.entries(o)) if (/^\d+$/.test(k) && typeof t === "string") out.set(Number(k), t);
  } catch {
    // no captions
  }
  return out;
}

/** ExploreProfile.encodeTexts: non-empty captions, keys in numeric order. */
function encodeTexts(m: Map<number, string>): string {
  const kept = [...m.entries()].filter(([, v]) => v.trim()).sort((x, y) => x[0] - y[0]);
  return "{" + kept.map(([k, v]) => `"${k}":${JSON.stringify(v)}`).join(",") + "}";
}

const ROW = 3;

/** ExploreProfile.liked: liked photos (rating 5) in the saved order, the rest after in API order (newest first). */
function likedIds(list: Photo[], order: string[]): string[] {
  const api = [...list].sort((x, y) => y.timestamp - x.timestamp || x.id.localeCompare(y.id)).filter((p) => p.rating === 5).map((p) => p.id);
  const out: string[] = [];
  for (const id of order) if (api.includes(id) && !out.includes(id)) out.push(id);
  for (const id of api) if (!out.includes(id)) out.push(id);
  return out;
}

/** ExploreProfile.rekey: each caption follows the first still-liked photo of its row. */
function rekey(texts: Map<number, string>, old: string[], now: string[]): Map<number, string> {
  if (!texts.size || !now.length || JSON.stringify(old) === JSON.stringify(now)) return texts;
  const pos = new Map<string, number>();
  now.forEach((id, i) => {
    if (!pos.has(id)) pos.set(id, i);
  });
  const last = Math.floor((now.length - 1) / ROW);
  const out = new Map<number, string>();
  for (const [row, text] of [...texts.entries()].sort((x, y) => x[0] - y[0])) {
    const hit = old.slice(row * ROW, row * ROW + ROW).map((id) => pos.get(id)).find((p) => p !== undefined);
    const to = hit !== undefined ? Math.floor(hit / ROW) : Math.min(row, last);
    out.set(to, out.has(to) ? `${out.get(to)}\n${text}` : text);
  }
  return out;
}

/** After the liked set changed, captions move with their photos (ExploreStore.keepCaptions). */
async function keepCaptions(ctx: ToolCtx, before: string[], after: string[]): Promise<void> {
  if (JSON.stringify(before) === JSON.stringify(after)) return;
  const cur = await setting(ctx, "row_texts");
  if (cur.value === null) return;
  const texts = decodeTexts(cur.value);
  const moved = rekey(texts, before, after);
  if (encodeTexts(moved) === encodeTexts(texts)) return;
  await callService(ctx, "exploreit", "api/settings/row_texts", { method: "PUT", body: { value: encodeTexts(moved), timestamp: nextTsAfter(cur.timestamp, ctx.now.getTime()) } });
}

function findPhoto(list: Photo[], ref: string): Photo {
  return pickOne(list, ref, { id: (p) => p.id, name: (p) => p.filename, what: "photo", hint: "Use exploreit_photos to find it." });
}

const tagArray: PropSchema = { type: "array", items: { type: "string", maxLength: 80 }, maxItems: 30 };

/**
 * What the app uploads as is (ExploreImageWork.prepare: JPEG, PNG, WebP and GIF go untouched, the rest becomes JPEG
 * on the phone, which the Worker cannot do). The ExploreIT Worker makes the thumbnail and the viewer copy itself.
 */
const EXPLORE_PHOTO_KINDS: readonly PhotoKind[] = ["jpeg", "png", "webp"];
const EXPLORE_UPLOAD_TIMEOUT_MS = 60_000;

/**
 * The photo's id: a UUID made from its SHA-256 (version 8, "custom"), where the app picks a random one. The patched
 * ExploreIT Worker keeps a client's id and answers the photo it already has for it, so the same image sent twice (or
 * a retry whose answer was lost) is not stored again: what the app gets from its hash check on the phone.
 */
export async function contentPhotoId(b: Uint8Array): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest("SHA-256", b)).subarray(0, 16);
  h[6] = (h[6] & 0x0f) | 0x80;
  h[8] = (h[8] & 0x3f) | 0x80;
  const x = [...h].map((v) => v.toString(16).padStart(2, "0")).join("");
  return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20)}`;
}

const exploreUpload: Tool = {
  name: "exploreit_upload_photo",
  title: "ExploreIT: upload a photo",
  description:
    "Uploads a new photo to ExploreIT (photo_base64 or photo_url), like the app's Create New Post: JPEG, PNG or WebP as it is " +
    "(convert HEIC, GIF and others to JPEG first), at most 10 MB, with optional hashtags and rating 0–5 or liked: true (rating 5, shown on the Profile). " +
    "ExploreIT makes the thumbnail and the viewer copy itself. The same image twice is reported as already there. " +
    "For a picture in Andrea's Photos library use photos_send_to instead.",
  input: schema({
    ...photoProps("The photo", EXPLORE_PHOTO_KINDS),
    hashtags: { type: "string", maxLength: 2000, description: "Hashtags, e.g. \"#sea #sun\"" },
    rating: { type: "integer", minimum: 0, maximum: 5 }, liked: { type: "boolean" },
  }),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    if (!hasFile(a)) throw new ToolError("Give the photo as photo_base64 or photo_url.");
    if (a.rating !== undefined && a.liked !== undefined) throw new ToolError("Give a rating or liked, not both");
    const p = await inputPhoto(ctx, a, "exploreit_upload_photo", { kinds: EXPLORE_PHOTO_KINDS });
    const id = await contentPhotoId(p.bytes);
    const list = await photos(ctx);
    const there = list.find((x) => x.id === id);
    if (there) return { photo: there.filename, id, already_there: true, hashtags: there.hashtags, rating: there.rating };
    const hashtags = parseTags(a.hashtags ?? "").map((t) => `#${t}`).join(" ");
    const rating = a.liked === true ? 5 : a.rating ?? 0;
    const filename = `${id}.${p.type.ext}`;
    const form = new FormData();
    form.append("photo", new Blob([p.bytes], { type: p.type.mime }), filename);
    form.append("hashtags", hashtags);
    form.append("rating", String(rating));
    form.append("id", id);
    const r = await callService<any>(ctx, "exploreit", "api/photos", { method: "POST", form, timeoutMs: EXPLORE_UPLOAD_TIMEOUT_MS });
    const made: Photo = {
      id: typeof r?.id === "string" && r.id ? r.id : id, filename: typeof r?.filename === "string" && r.filename ? r.filename : filename,
      hashtags: typeof r?.hashtags === "string" ? r.hashtags : hashtags, rating: num(r?.rating) ?? rating, timestamp: num(r?.timestamp) ?? ctx.now.getTime(),
    };
    // No caption moves (unlike a delete): one more liked photo shifts each row's first photo by one place at most,
    // never into another row, so ExploreStore.addPhoto leaves the captions alone too.
    return { photo: made.filename, id: made.id, hashtags: made.hashtags, rating: made.rating, liked: made.rating === 5, bytes: p.bytes.byteLength };
  },
};

const exploreUpdate: Tool = {
  name: "exploreit_update_photo",
  title: "ExploreIT: edit a photo",
  description: "Changes an ExploreIT photo's hashtags (replace all, or add/remove some), its rating 0–5, or likes it (liked: true = rating 5, shown on the Profile). Profile captions stay with their photos. To upload a new photo use exploreit_upload_photo.",
  input: schema({
    photo: { type: "string", maxLength: 200, description: "Photo id or file name (from exploreit_photos)" },
    hashtags: { type: "string", maxLength: 2000, description: "Replaces every hashtag, e.g. \"#sea #sun\"; empty clears" },
    add_hashtags: tagArray, remove_hashtags: tagArray,
    rating: { type: "integer", minimum: 0, maximum: 5 }, liked: { type: "boolean" },
  }, ["photo"]),
  kind: "write",
  async run(ctx, a) {
    if (a.hashtags === undefined && !a.add_hashtags?.length && !a.remove_hashtags?.length && a.rating === undefined && a.liked === undefined) {
      throw new ToolError("Nothing to change: give hashtags, add_hashtags, remove_hashtags, rating or liked.");
    }
    if (a.rating !== undefined && a.liked !== undefined) throw new ToolError("Give a rating or liked, not both");
    const list = await photos(ctx);
    const p = findPhoto(list, a.photo);
    let tags = parseTags(a.hashtags ?? p.hashtags);
    for (const t of parseTags((a.add_hashtags ?? []).join(" "))) if (!tags.includes(t)) tags.push(t);
    const drop = parseTags((a.remove_hashtags ?? []).join(" "));
    tags = tags.filter((t) => !drop.includes(t));
    const hashtags = tags.map((t) => `#${t}`).join(" ");
    let rating = p.rating;
    if (a.rating !== undefined) rating = a.rating;
    if (a.liked === true) rating = 5;
    if (a.liked === false && p.rating === 5) rating = 0;
    if (hashtags === p.hashtags && rating === p.rating) return { photo: p.filename, changed: false };
    const order = decodeOrder((await setting(ctx, "profile_photo_order")).value);
    const before = likedIds(list, order);
    const next = { ...p, hashtags, rating, timestamp: nextTsAfter(p.timestamp, ctx.now.getTime()) };
    await callService(ctx, "exploreit", `api/photos/${encodeURIComponent(p.id)}`, { method: "PUT", body: { hashtags, rating, timestamp: next.timestamp } });
    await keepCaptions(ctx, before, likedIds(list.map((x) => (x.id === p.id ? next : x)), order));
    return { photo: p.filename, id: p.id, hashtags, rating };
  },
};

/** ExploreStore.saveProfile: both settings with the same fresh timestamp, like the web. */
async function profileSave(ctx: ToolCtx, order: string[], texts: Map<number, string>): Promise<void> {
  const [t1, t2] = [await setting(ctx, "row_texts"), await setting(ctx, "profile_photo_order")];
  const t = nextTsAfter(Math.max(t1.timestamp, t2.timestamp), ctx.now.getTime());
  await callService(ctx, "exploreit", "api/settings/row_texts", { method: "PUT", body: { value: encodeTexts(texts), timestamp: t } });
  await callService(ctx, "exploreit", "api/settings/profile_photo_order", { method: "PUT", body: { value: JSON.stringify(order), timestamp: t } });
}

const exploreCaption: Tool = {
  name: "exploreit_set_caption",
  title: "ExploreIT: Profile row caption",
  description: "Sets the caption shown with a row of the ExploreIT Profile (rows of three liked photos, row 1 at the top); an empty text removes it.",
  input: schema({ row: { type: "integer", minimum: 1, maximum: 1000 }, text: { type: "string", maxLength: 500 } }, ["row"]),
  kind: "write",
  async run(ctx, a) {
    const order = likedIds(await photos(ctx), decodeOrder((await setting(ctx, "profile_photo_order")).value));
    const rows = Math.ceil(order.length / ROW);
    if (a.row > Math.max(rows, 1)) throw new ToolError(`The Profile has ${plural(rows, "row")}.`);
    const texts = decodeTexts((await setting(ctx, "row_texts")).value);
    texts.set(a.row - 1, a.text ?? "");
    await profileSave(ctx, order, texts);
    return { row: a.row, caption: a.text || null };
  },
};

const exploreOrder: Tool = {
  name: "exploreit_order_profile",
  title: "ExploreIT: Profile photo order",
  description: "Puts the given liked photos first on the ExploreIT Profile, in this order; the other liked photos follow as they were. Captions stay on their rows.",
  input: schema({ photos: { type: "array", items: { type: "string", maxLength: 200 }, maxItems: 100, description: "Photo ids or file names" } }, ["photos"]),
  kind: "write",
  async run(ctx, a) {
    const list = await photos(ctx);
    const current = likedIds(list, decodeOrder((await setting(ctx, "profile_photo_order")).value));
    const first = [...new Set((a.photos as string[]).map((r) => findPhoto(list, r).id))];
    const notLiked = first.filter((id) => !current.includes(id));
    if (notLiked.length) throw new ToolError(`Not liked (not on the Profile): ${notLiked.join(", ")}. Like them first with exploreit_update_photo.`);
    const order = [...first, ...current.filter((id) => !first.includes(id))];
    await profileSave(ctx, order, decodeTexts((await setting(ctx, "row_texts")).value));
    return { order: order.map((id) => list.find((p) => p.id === id)?.filename ?? id) };
  },
};

const photoFp = (p: Photo) => fingerprint(p.filename, p.hashtags, p.rating, p.timestamp);

const exploreDelete: Tool = {
  name: "exploreit_delete_photo",
  title: "ExploreIT: delete a photo",
  description: "Prepares deleting an ExploreIT photo for good (image and metadata). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ photo: { type: "string", maxLength: 200, description: "Photo id or file name" } }, ["photo"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const p = findPhoto(await photos(ctx), a.photo);
    return {
      summary: `Delete the ExploreIT photo ${p.filename} (id ${p.id}${p.hashtags ? `, ${p.hashtags}` : ""}${p.rating === 5 ? ", liked" : p.rating ? `, rated ${p.rating}` : ""})`,
      args: { target: { id: p.id, fp: photoFp(p) } },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const list = await photos(ctx);
    const p = list.find((x) => x.id === t.id);
    if (!p || photoFp(p) !== t.fp) throw changedSince("photo");
    const order = decodeOrder((await setting(ctx, "profile_photo_order")).value);
    const before = likedIds(list, order);
    await callService(ctx, "exploreit", `api/photos/${encodeURIComponent(p.id)}`, { method: "DELETE" });
    await keepCaptions(ctx, before, likedIds(list.filter((x) => x.id !== p.id), order));
    return { deleted: p.filename };
  },
};

// MARK: SmileAI

interface SmileItem { folder: "ai" | "tiky"; name: string; tag?: string | null; model?: string | null; prompt?: string | null; size?: number; etag?: string; date?: string }

async function smileItems(ctx: ToolCtx, folder: "ai" | "tiky"): Promise<SmileItem[]> {
  const r = await callService<any>(ctx, "smileai", `api/${folder}`);
  return ((r?.items ?? []) as any[]).map((i) => ({ ...i, folder, name: String(i?.name ?? "") })).filter((i) => i.name);
}

function findSmile(items: SmileItem[], ref: string): SmileItem {
  return pickOne(items, ref, { id: (i) => `${i.folder}/${i.name}`, name: (i) => i.name, what: "item", hint: "Use smileai_library to find it." });
}

async function bothFolders(ctx: ToolCtx, folder?: string): Promise<SmileItem[]> {
  const fs: ("ai" | "tiky")[] = folder === "ai" ? ["ai"] : folder === "tiky" ? ["tiky"] : ["ai", "tiky"];
  return (await Promise.all(fs.map((f) => smileItems(ctx, f)))).flat();
}

const folderProp: PropSchema = { type: "string", enum: ["ai", "tiky"], description: "ai = gallery, tiky = Shorts (only needed when a name is in both)" };

const smileUpdate: Tool = {
  name: "smileai_update",
  title: "SmileAI: tag, model, prompt",
  description: "Sets the tag, model or prompt of a SmileAI gallery (ai) item; an empty value clears it, the others are kept. Shorts (tiky) have no such fields. SmileAI has no rename or move between gallery and Shorts.",
  input: schema({ name: { type: "string", maxLength: 300, description: "File name (from smileai_library)" }, tag: { type: "string", maxLength: 80 }, model: { type: "string", maxLength: 120 }, prompt: { type: "string", maxLength: 5000 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    if (a.tag === undefined && a.model === undefined && a.prompt === undefined) throw new ToolError("Nothing to change: give a tag, model or prompt.");
    let item: SmileItem;
    try {
      item = findSmile(await smileItems(ctx, "ai"), a.name);
    } catch (e) {
      const short = (await smileItems(ctx, "tiky")).find((i) => matches(a.name, i.name));
      if (short) throw new ToolError(`"${short.name}" is in the Shorts (tiky): Shorts have no tag, model or prompt.`);
      throw e;
    }
    const val = (given: string | undefined, old: unknown) => (given === undefined ? (typeof old === "string" && old ? old : null) : given || null);
    const body = { name: item.name, tag: val(a.tag, item.tag), model: val(a.model, item.model), prompt: val(a.prompt, item.prompt) };
    await callService(ctx, "smileai", "api/categorize", { method: "POST", body });
    return { item: item.name, tag: body.tag, model: body.model, prompt: body.prompt ? body.prompt.slice(0, 200) : null };
  },
};

const smileFavorite: Tool = {
  name: "smileai_favorite",
  title: "SmileAI: favourite",
  description: "Marks a SmileAI item as a favourite (favorite: false removes it). Needs the SmileAI server version with favourites.",
  input: schema({ name: { type: "string", maxLength: 300 }, favorite: { type: "boolean" }, folder: folderProp }, ["name", "favorite"]),
  kind: "write",
  async run(ctx, a) {
    const item = findSmile(await bothFolders(ctx, a.folder), a.name);
    try {
      await callService(ctx, "smileai", "api/favorites", { method: "POST", body: { key: `${item.folder}/${item.name}`, favorite: a.favorite } });
    } catch (e) {
      if (e instanceof ToolError && /answered 404|did not answer with JSON/.test(e.message)) {
        throw new ToolError("This SmileAI server has no favourites yet (api/favorites is missing): it needs the server update first.");
      }
      throw e;
    }
    return { item: item.name, folder: item.folder, favorite: a.favorite };
  },
};

const smileFp = (i: SmileItem) => fingerprint(i.size ?? null, i.etag ?? null, i.date ?? null);

const smileDelete: Tool = {
  name: "smileai_delete",
  title: "SmileAI: delete an item",
  description: "Prepares deleting a SmileAI gallery item or Short for good (for Shorts the PC sync is told not to upload it again). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ name: { type: "string", maxLength: 300 }, folder: folderProp }, ["name"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const i = findSmile(await bothFolders(ctx, a.folder), a.name);
    const where = i.folder === "ai" ? "gallery" : "Shorts";
    return {
      summary: `Delete ${i.name} from the SmileAI ${where}${i.tag ? ` (tag ${i.tag})` : ""}${i.size ? `, ${Math.round(i.size / 1e4) / 100} MB` : ""}`,
      args: { target: { id: `${i.folder}/${i.name}`, fp: smileFp(i) } },
    };
  },
  async run(ctx, a) {
    const t = target(a);
    const slash = t.id.indexOf("/");
    const folder = t.id.slice(0, slash) as "ai" | "tiky";
    const name = t.id.slice(slash + 1);
    const i = (await smileItems(ctx, folder)).find((x) => x.name === name);
    if (!i || smileFp(i) !== t.fp) throw changedSince("item");
    if (folder === "ai") {
      // SmileAIAPI.delete: already gone (404) counts as done.
      await callService(ctx, "smileai", "api/delete", { method: "POST", body: { name } }).catch((e) => {
        if (!(e instanceof ToolError && /answered 404/.test(e.message))) throw e;
      });
    } else {
      await callService(ctx, "smileai", "api/sync", { method: "POST", body: { action: "tiky-delete-files", names: [name] } });
    }
    return { deleted: name, folder };
  },
};

export const serverWriteTools: Tool[] = [
  tvFollow, tvAddToList, tvRemoveFromList, tvCreateList, tvMarkSeason, tvPrune, tvUnmark, tvDeleteList, tvRemoveShow,
  moviesMove, moviesSetDate, moviesCreateList, moviesUpdateList, moviesReorder, moviesRefresh, moviesRemoveFromList, moviesRemoveEverywhere, moviesDeleteList,
  booksLookup, booksAdd, booksUpdate, booksCreateList, booksRenameList, booksAddToList, booksRemoveFromList, booksReorderLists, booksReorderList,
  booksRemove, booksRemoveCover, booksDeleteList,
  shopCreate, shopAddPhoto, shopUpdate, shopSold, shopRestore, shopPrice, shopLink, shopTrash, shopDelete,
  socialUpdate, socialUnqueue, socialDuplicate, socialMove, socialChannel, socialRestoreChannel, socialSettings, socialRefresh, socialSync, socialActivity,
  socialRetry, socialRetire, socialClear, socialFill,
  presenceProfiles, presenceAdd, presenceRemove, presenceSnapshot,
  exploreUpload, exploreUpdate, exploreCaption, exploreOrder, exploreDelete,
  smileUpdate, smileFavorite, smileDelete,
];
