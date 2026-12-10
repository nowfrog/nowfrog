import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { callService, limitProp, matches, norm, stripHTML } from "./backend";

/** TV (TVfrog), Movies (NowMovies), Books (BookFrog): the same endpoints and ops the app sends. */

export const TVMAZE = "https://api.tvmaze.com/";
const MAX_SHOWS_FOR_NEXT = 8;

// MARK: TV

export interface TVDoc {
  userLists?: Record<string, (string | number)[]>;
  followedShows?: (string | number)[];
  watchedEpisodes?: Record<string, Record<string, true | string> | string[]>;
  showData?: Record<string, any>;
}

export async function tvDoc(ctx: ToolCtx): Promise<TVDoc> {
  return callService<TVDoc>(ctx, "tvfrog", "admin/api/data_handler.php", { query: { v: Date.now() }, headers: { "Cache-Control": "no-cache" } });
}

export function watchedMap(doc: TVDoc, key: string): Record<string, true | string> {
  const w = doc.watchedEpisodes?.[key];
  if (Array.isArray(w)) return Object.fromEntries(w.map((e) => [e, true as const]));
  return w ?? {};
}

export function showIdValue(key: string): string | number {
  return /^\d+$/.test(key) ? Number(key) : key;
}

export function listsOf(doc: TVDoc, key: string): string[] {
  return Object.entries(doc.userLists ?? {}).filter(([, ids]) => ids.some((i) => String(i) === key)).map(([n]) => n);
}

function lastWatchedAt(doc: TVDoc, key: string): string {
  return Object.values(watchedMap(doc, key)).filter((v): v is string => typeof v === "string").sort().pop() ?? "";
}

export function findShow(doc: TVDoc, show: string): string {
  const data = doc.showData ?? {};
  if (data[show]) return show;
  const hits = Object.entries(data).filter(([, s]) => matches(show, s?.name));
  if (hits.length === 0) throw new ToolError(`No show matching "${show}" in the library. Use tv_library to search.`);
  const exact = hits.find(([, s]) => norm(s?.name) === norm(show));
  if (!exact && hits.length > 1) {
    throw new ToolError(`Several shows match "${show}": ${hits.slice(0, 8).map(([k, s]) => `${s.name} (id ${k})`).join(", ")}. Pass the id.`);
  }
  return (exact ?? hits[0])[0];
}

export function showSummary(doc: TVDoc, key: string) {
  const s = doc.showData?.[key] ?? {};
  const watched = Object.keys(watchedMap(doc, key)).length;
  return {
    id: key, name: s.name ?? key, status: s.status, network: s.network, premiered: s.premiered,
    episodes_watched: watched, episode_count: s.episodeCount, following: (doc.followedShows ?? []).some((i) => String(i) === key),
    lists: listsOf(doc, key), last_watched_at: lastWatchedAt(doc, key) || undefined,
  };
}

export async function tvOps(ctx: ToolCtx, ops: unknown[]): Promise<void> {
  const r = await callService<{ success?: boolean; message?: string }>(ctx, "tvfrog", "admin/api/ops.php", {
    method: "POST", body: { opId: crypto.randomUUID(), createdAt: ctx.now.toISOString(), ops },
  });
  if (r?.success === false) throw new ToolError(`TVfrog refused the change${r.message ? `: ${r.message}` : ""}`);
}

export interface Ep { season: number; number: number; name: string; airstamp?: string; airdate?: string }

export async function tvmazeEpisodes(ctx: ToolCtx, id: string): Promise<Ep[]> {
  const r = await ctx.fetch(`${TVMAZE}shows/${id}/episodes`, { signal: AbortSignal.timeout(10_000) });
  if (!r.ok) return [];
  const list = (await r.json()) as any[];
  return list.filter((e) => Number.isInteger(e?.season) && e.season >= 1 && Number.isInteger(e?.number))
    .map((e) => ({ season: e.season, number: e.number, name: e.name ?? "", airstamp: e.airstamp || undefined, airdate: e.airdate || undefined }))
    .sort((a, b) => a.season - b.season || a.number - b.number);
}

/** The first aired, unwatched episode after the last watched one (the app's TVSchedule.nextToWatch). */
export function nextToWatch(eps: Ep[], watched: Record<string, unknown>, now: Date): { next?: Ep; upcoming?: Ep } {
  const aired = (e: Ep) => (e.airstamp ? Date.parse(e.airstamp) : e.airdate ? Date.parse(e.airdate) : Infinity) <= now.getTime();
  let last = -1;
  eps.forEach((e, i) => {
    if (watched[`${e.season}-${e.number}`]) last = i;
  });
  const next = eps.slice(last + 1).find((e) => !watched[`${e.season}-${e.number}`] && aired(e));
  const upcoming = eps.find((e) => !aired(e));
  return { next, upcoming };
}

function epOut(e?: Ep) {
  return e ? { season: e.season, episode: e.number, name: e.name, airs: e.airstamp ?? e.airdate } : undefined;
}

const tvLibrary: Tool = {
  name: "tv_library",
  title: "TV shows: library and lists",
  description: "Lists Andrea's TV shows (TVfrog): the followed shows by default, or one list (Watchlist, Favourites, Seen, To Finish or a custom list), optionally filtered by a search text. Returns ids, progress and the list names.",
  input: schema({
    list: { type: "string", maxLength: 80, description: "\"following\" (default), \"all\", or a list name such as Watchlist" },
    query: { type: "string", maxLength: 100 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const list = a.list ?? "following";
    let keys: string[];
    if (norm(list) === "following") keys = (doc.followedShows ?? []).map(String);
    else if (norm(list) === "all") keys = Object.keys(doc.showData ?? {});
    else {
      const name = Object.keys(doc.userLists ?? {}).find((n) => norm(n) === norm(list));
      if (!name) throw new ToolError(`No list "${list}". Lists: ${Object.keys(doc.userLists ?? {}).join(", ")}`);
      keys = (doc.userLists![name] ?? []).map(String);
    }
    const shows = keys.map((k) => showSummary(doc, k)).filter((s) => matches(a.query, s.name, s.network))
      .sort((x, y) => (y.last_watched_at ?? "").localeCompare(x.last_watched_at ?? ""));
    return { list, total: shows.length, shows: shows.slice(0, a.limit ?? 25), lists: Object.keys(doc.userLists ?? {}) };
  },
};

const tvNext: Tool = {
  name: "tv_next_episodes",
  title: "TV shows: next episode to watch",
  description: `For a show (or the ${MAX_SHOWS_FOR_NEXT} followed shows watched most recently) gives the next aired episode Andrea has not watched and the next one airing. Uses TVMaze; anime shows are listed without episode data.`,
  input: schema({ show: { type: "string", maxLength: 100, description: "Show name or id; omit for the followed shows" } }),
  kind: "read",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const keys = a.show ? [findShow(doc, a.show)]
      : (doc.followedShows ?? []).map(String).sort((x, y) => lastWatchedAt(doc, y).localeCompare(lastWatchedAt(doc, x))).slice(0, MAX_SHOWS_FOR_NEXT);
    const shows = await Promise.all(keys.map(async (k) => {
      const name = doc.showData?.[k]?.name ?? k;
      if (!/^\d+$/.test(k)) return { id: k, name, note: "Anime: episode data not available here" };
      const eps = await tvmazeEpisodes(ctx, k);
      const { next, upcoming } = nextToWatch(eps, watchedMap(doc, k), ctx.now);
      return { id: k, name, next_to_watch: epOut(next), next_airing: epOut(upcoming), caught_up: !next };
    }));
    return { shows };
  },
};

const tvHistory: Tool = {
  name: "tv_history",
  title: "TV shows: watch history",
  description: "Episodes Andrea watched recently (newest first), with the date each was marked watched.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 3650, description: "Look back this many days (default 30)" }, show: { type: "string", maxLength: 100 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const since = ctx.now.getTime() - (a.days ?? 30) * 86_400_000;
    const only = a.show ? findShow(doc, a.show) : null;
    const out: { show: string; id: string; season: number; episode: number; watched_at: string }[] = [];
    for (const key of Object.keys(doc.watchedEpisodes ?? {})) {
      if (only && key !== only) continue;
      for (const [ep, v] of Object.entries(watchedMap(doc, key))) {
        if (typeof v !== "string" || Date.parse(v) < since) continue;
        const [s, e] = ep.split("-").map(Number);
        out.push({ show: doc.showData?.[key]?.name ?? key, id: key, season: s, episode: e, watched_at: v });
      }
    }
    out.sort((x, y) => y.watched_at.localeCompare(x.watched_at));
    return { total: out.length, episodes: out.slice(0, a.limit ?? 25) };
  },
};

const tvMarkWatched: Tool = {
  name: "tv_mark_watched",
  title: "TV shows: mark episodes watched",
  description: "Marks one episode, or a range in one season, as watched now (TVfrog). The show must be in the library; give its name or id. With undated: true the episodes are ticked without a date (caught up long ago), as the app does for earlier episodes. Not for a whole season (tv_mark_season_watched) nor for unticking (tv_unmark_watched).",
  input: schema({
    show: { type: "string", maxLength: 100 },
    season: { type: "integer", minimum: 1, maximum: 200 },
    episode: { type: "integer", minimum: 1, maximum: 2000, description: "The (last) episode" },
    from_episode: { type: "integer", minimum: 1, maximum: 2000, description: "First episode of a range (optional)" },
    undated: { type: "boolean", description: "Tick without a watch date (default false: watched now)" },
  }, ["show", "season", "episode"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const from = a.from_episode ?? a.episode;
    if (from > a.episode || a.episode - from > 100) throw new ToolError("Invalid episode range");
    const episodes = Array.from({ length: a.episode - from + 1 }, (_, i) => `${a.season}-${from + i}`);
    await tvOps(ctx, [{ type: "watch", showId: showIdValue(key), episodes, at: a.undated ? null : ctx.now.toISOString() }]);
    return { show: doc.showData?.[key]?.name ?? key, marked: episodes };
  },
};

const tvAddWatchlist: Tool = {
  name: "tv_add_to_watchlist",
  title: "TV shows: add to Watchlist",
  description: "Adds a show to the TVfrog Watchlist. A show already in the library is matched by name or id; otherwise it is looked up on TVMaze by name (or TVMaze id) and added.",
  input: schema({ show: { type: "string", maxLength: 100 } }, ["show"]),
  kind: "write",
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const watchlist = Object.keys(doc.userLists ?? {}).find((n) => norm(n) === "watchlist") ?? "Watchlist";
    const { key, name, ops } = await resolveShow(ctx, doc, a.show);
    if (listsOf(doc, key).includes(watchlist)) return { show: name, already_in: watchlist };
    ops.push({ type: "listAdd", list: watchlist, showId: showIdValue(key) });
    await tvOps(ctx, ops);
    return { show: name, id: key, added_to: watchlist };
  },
};

/**
 * A show of the library (by name or id), or else one looked up on TVMaze (by name or TVMaze id) together with the
 * `upsertShow` op that stores its metadata first, as the app's `ensureStored` does.
 */
export async function resolveShow(ctx: ToolCtx, doc: TVDoc, show: string): Promise<{ key: string; name: string; ops: unknown[] }> {
  try {
    const key = findShow(doc, show);
    return { key, name: doc.showData?.[key]?.name ?? key, ops: [] };
  } catch (e) {
    if (!(e instanceof ToolError) || /Several/.test(e.message)) throw e;
  }
  const url = /^\d+$/.test(show) ? `${TVMAZE}shows/${show}?embed=episodes` : `${TVMAZE}singlesearch/shows?q=${encodeURIComponent(show)}&embed=episodes`;
  const r = await ctx.fetch(url, { signal: AbortSignal.timeout(10_000) });
  if (r.status === 404) throw new ToolError(`TVMaze has no show "${show}"`);
  if (!r.ok) throw new ToolError(`TVMaze answered ${r.status}`);
  const s = (await r.json()) as any;
  const eps = ((s?._embedded?.episodes ?? []) as any[]).filter((e) => e.season >= 1 && Number.isInteger(e.number));
  const key = String(s.id);
  // Already in the library under its TVMaze id (matched by id, the name search above missed it).
  if (doc.showData?.[key]) return { key, name: doc.showData[key].name ?? key, ops: [] };
  return {
    key, name: s.name ?? key,
    ops: [{
      type: "upsertShow", showId: s.id,
      show: {
        id: s.id, name: s.name ?? "", image: s.image ? { medium: s.image.medium, original: s.image.original } : null,
        genres: s.genres ?? [], premiered: s.premiered ?? null, ended: s.ended ?? null, status: s.status ?? null,
        runtime: s.runtime ?? null, averageRuntime: s.averageRuntime ?? null,
        network: s.network?.name ?? s.webChannel?.name ?? null, country: s.network?.country?.code ?? s.webChannel?.country?.code ?? null,
        rating: s.rating?.average ?? null, summary: s.summary ?? "", url: s.url ?? "", cast: [],
        episodeCount: eps.length, seasonCount: new Set(eps.map((e) => e.season)).size,
      },
    }],
  };
}

// MARK: Movies

type Manifest = (string | { slug: string; name?: string; description?: string })[];

export async function manifest(ctx: ToolCtx): Promise<{ slug: string; name: string }[]> {
  const m = await callService<Manifest>(ctx, "nowmovies", "liste/manifest.json", { anonymous: true, query: { fresh: Math.floor(Date.now() / 1000) } });
  return (Array.isArray(m) ? m : []).map((x) => (typeof x === "string" ? { slug: x, name: humanize(x) } : { slug: x.slug, name: x.name || humanize(x.slug) }))
    .filter((x) => /^[\w-]+$/.test(x.slug));
}

export function humanize(slug: string): string {
  return slug.split(/[_-]/).map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(" ");
}

export async function movieList(ctx: ToolCtx, slug: string): Promise<any[]> {
  const l = await callService<Record<string, any> | any[]>(ctx, "nowmovies", `liste/${slug}.json`, { anonymous: true, query: { fresh: Math.floor(Date.now() / 1000) } });
  return Array.isArray(l) ? l : Object.values(l ?? {});
}

export function movieOut(m: any) {
  return {
    tmdb_id: m.id, title: m.title, year: typeof m.release_date === "string" ? m.release_date.slice(0, 4) : undefined,
    rating: m["your-rating"] && m["your-rating"] !== "-" ? m["your-rating"] : undefined, added_date: m.added_date,
    runtime: m.runtime || undefined, genres: Array.isArray(m.genres) ? m.genres.map((g: any) => g?.name).filter(Boolean) : undefined,
    directors: Array.isArray(m.directors) ? m.directors.map((d: any) => d?.name).filter(Boolean) : undefined,
  };
}

export async function movieCall(ctx: ToolCtx, action: string, body: unknown): Promise<any> {
  return callService(ctx, "nowmovies", "admin/api.php", { method: "POST", query: { action }, body });
}

export function ratingText(r: number): string {
  return Number.isInteger(r) ? String(r) : r.toFixed(1);
}

const moviesLists: Tool = {
  name: "movies_lists",
  title: "Movies: lists",
  description: "The NowMovies lists (watchlist, favourites, seen_in_<year> diaries, collections) with slugs.",
  input: schema({}),
  kind: "read",
  async run(ctx) {
    return { lists: await manifest(ctx) };
  },
};

const moviesList: Tool = {
  name: "movies_list",
  title: "Movies: films in a list",
  description: "Films in one NowMovies list (default: watchlist), newest additions first, optionally filtered by text. Use list \"seen_in_2026\" etc. for the watch history of a year.",
  input: schema({ list: { type: "string", maxLength: 60, pattern: "^[\\w-]+$" }, query: { type: "string", maxLength: 100 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const slug = a.list ?? "watchlist";
    const films = (await movieList(ctx, slug)).filter((m) => matches(a.query, m.title, m.original_title, m.directors?.map((d: any) => d?.name)))
      .sort((x, y) => String(y.added_date ?? "").localeCompare(String(x.added_date ?? "")));
    return { list: slug, total: films.length, films: films.slice(0, a.limit ?? 25).map(movieOut) };
  },
};

const moviesSearch: Tool = {
  name: "movies_search",
  title: "Movies: search TMDB",
  description: "Searches TMDB through NowMovies to find a film's tmdb_id before adding it. An IMDb link or id (tt…) is resolved to its tmdb_id.",
  input: schema({ query: { type: "string", minLength: 1, maxLength: 200 } }, ["query"]),
  kind: "read",
  async run(ctx, a) {
    const imdb = a.query.match(/\btt\d{5,10}\b/)?.[0];
    if (imdb) {
      const r = await movieCall(ctx, "resolve", { query: imdb });
      if (!Number.isInteger(Number(r?.tmdb_id))) throw new ToolError(`TMDB has no film for ${imdb}`);
      return { results: [{ tmdb_id: Number(r.tmdb_id), imdb_id: imdb }] };
    }
    const r = await movieCall(ctx, "tmdb_search", { query: a.query });
    return { results: ((r?.results ?? []) as any[]).slice(0, 10).map((m) => ({ tmdb_id: m.id, title: m.title, year: m.year ?? m.release_date?.slice(0, 4), overview: stripHTML(m.overview, 200) })) };
  },
};

const moviesAdd: Tool = {
  name: "movies_add_to_watchlist",
  title: "Movies: add to a list",
  description: "Adds a film (by tmdb_id from movies_search) to the watchlist or another NowMovies list (also copies a film into a second list), optionally with a rating and the date it went in. To move it out of a list use movies_move; to log it as watched use movies_mark_watched.",
  input: schema({
    tmdb_id: { type: "integer", minimum: 1, maximum: 100_000_000 },
    list: { type: "string", maxLength: 60, pattern: "^[\\w-]+$", description: "List slug (default watchlist)" },
    rating: { type: "number", minimum: 0, maximum: 10, description: "0–10, half points allowed" },
    date: { type: "string", format: "date", description: "YYYY-MM-DD the film went into the list (default: kept / today)" },
  }, ["tmdb_id"]),
  kind: "write",
  async run(ctx, a) {
    if (a.rating !== undefined && Math.round(a.rating * 2) !== a.rating * 2) throw new ToolError("Rating must be a whole or half point");
    const body: Record<string, unknown> = { list: a.list ?? "watchlist", tmdb_id: a.tmdb_id };
    if (a.rating !== undefined) body.rating = ratingText(a.rating);
    if (a.date) body.added_date = a.date;
    const r = await movieCall(ctx, "add", body);
    return { added: movieOut(r?.movie ?? { id: a.tmdb_id }), list: a.list ?? "watchlist" };
  },
};

const moviesWatched: Tool = {
  name: "movies_mark_watched",
  title: "Movies: mark watched",
  description: "Records a film as watched: moves it from the watchlist (or adds it) to the year's diary list seen_in_<year>, optionally with a rating 0–10 (half points allowed) and the date.",
  input: schema({
    tmdb_id: { type: "integer", minimum: 1, maximum: 100_000_000 },
    rating: { type: "number", minimum: 0, maximum: 10 },
    date: { type: "string", format: "date", description: "YYYY-MM-DD, default today" },
    from_list: { type: "string", maxLength: 60, pattern: "^[\\w-]+$", description: "Default watchlist" },
  }, ["tmdb_id"]),
  kind: "write",
  async run(ctx, a) {
    if (a.rating !== undefined && Math.round(a.rating * 2) !== a.rating * 2) throw new ToolError("Rating must be a whole or half point");
    const day = a.date ?? ctx.now.toISOString().slice(0, 10);
    const to = `seen_in_${day.slice(0, 4)}`;
    const body: Record<string, unknown> = { tmdb_id: a.tmdb_id, from: a.from_list ?? "watchlist", to, added_date: day };
    if (a.rating !== undefined) body.rating = ratingText(a.rating);
    const r = await movieCall(ctx, "move", body);
    return { watched: movieOut(r?.movie ?? { id: a.tmdb_id }), list: to };
  },
};

const moviesRate: Tool = {
  name: "movies_rate",
  title: "Movies: rate a film",
  description: "Sets Andrea's rating (0–10, half points allowed) on a film in every list that holds it; clear: true removes the rating.",
  input: schema({
    tmdb_id: { type: "integer", minimum: 1, maximum: 100_000_000 },
    rating: { type: "number", minimum: 0, maximum: 10 },
    clear: { type: "boolean", description: "Remove the rating instead of setting one" },
  }, ["tmdb_id"]),
  kind: "write",
  async run(ctx, a) {
    if (a.clear) {
      if (a.rating !== undefined) throw new ToolError("Give a rating or clear: true, not both");
      await movieCall(ctx, "set_rating", { tmdb_id: a.tmdb_id, rating: null });
      return { tmdb_id: a.tmdb_id, rating: null };
    }
    if (a.rating === undefined) throw new ToolError("Give a rating (0–10) or clear: true");
    if (Math.round(a.rating * 2) !== a.rating * 2) throw new ToolError("Rating must be a whole or half point");
    const r = await movieCall(ctx, "set_rating", { tmdb_id: a.tmdb_id, rating: ratingText(a.rating) });
    return { tmdb_id: a.tmdb_id, rating: r?.rating ?? ratingText(a.rating) };
  },
};

// MARK: Books

export async function library(ctx: ToolCtx): Promise<{ books: any[]; lists: { id: string; name: string; bookIds: string[] }[] }> {
  const r = await callService<any>(ctx, "bookfrog", "bridge.php", { query: { action: "library" } });
  return { books: Array.isArray(r?.books) ? r.books : [], lists: Array.isArray(r?.lists) ? r.lists : [] };
}

export function bookOut(b: any) {
  return {
    id: b.id, title: b.title, authors: b.authors, status: b.status ?? "not-started", page: b.lastReadingPage || undefined,
    pages: b.pageCount || undefined, rating: b.rating || undefined, series: b.series || undefined, favorite: b.favorite || undefined,
    wishlist: b.wishlist || undefined, started: b.startedAt ? new Date(b.startedAt).toISOString().slice(0, 10) : undefined,
    finished: b.finishedAt ? new Date(b.finishedAt).toISOString().slice(0, 10) : undefined,
  };
}

export function findBook(books: any[], ref: string): any {
  const byId = books.find((b) => String(b.id) === ref);
  if (byId) return byId;
  const hits = books.filter((b) => matches(ref, b.title, b.authors));
  if (hits.length === 0) throw new ToolError(`No book matching "${ref}". Use books_list to search.`);
  const exact = hits.find((b) => norm(b.title) === norm(ref));
  if (!exact && hits.length > 1) throw new ToolError(`Several books match "${ref}": ${hits.slice(0, 8).map((b) => `${b.title} (id ${b.id})`).join(", ")}. Pass the id.`);
  return exact ?? hits[0];
}

export type Status = "not-started" | "reading" | "read" | "abandoned";

/** Port of BookActivity.withStatus / withProgress: the patch fields and the activity events they imply. */
export function bookChange(b: any, change: { page?: number; status?: Status }, now: Date): { fields: Record<string, unknown>; events: any[] } {
  const at = now.getTime();
  const old = { status: (b.status ?? "not-started") as Status, page: Number(b.lastReadingPage) || 0 };
  const pageCount = Number(b.pageCount) || 0;
  const cur: any = { status: old.status, lastReadingPage: old.page, startedAt: b.startedAt ?? null, finishedAt: b.finishedAt ?? null };
  const setStatus = (s: Status) => {
    const was = cur.status;
    cur.status = s;
    if (s === "reading") {
      if (!cur.startedAt) cur.startedAt = at;
      if (was === "read") {
        cur.finishedAt = null;
        cur.lastReadingPage = 0;
      }
    } else if (s === "read") {
      if (!cur.startedAt && was === "reading") cur.startedAt = at;
      if (was !== "read" || !cur.finishedAt) cur.finishedAt = at;
      if (pageCount > 0) cur.lastReadingPage = pageCount;
    }
  };
  if (change.status) setStatus(change.status);
  if (change.page !== undefined) {
    const p = pageCount > 0 ? Math.min(Math.max(0, change.page), pageCount) : Math.max(0, change.page);
    if (cur.status !== "reading") setStatus("reading");
    cur.lastReadingPage = p;
    if (pageCount > 0 && p >= pageCount) setStatus("read");
  }
  const fields: Record<string, unknown> = {};
  for (const k of ["status", "lastReadingPage", "startedAt", "finishedAt"]) {
    const before = k === "status" ? old.status : k === "lastReadingPage" ? old.page : b[k] ?? null;
    if (cur[k] !== before) fields[k] = cur[k];
  }
  const ev = (kind: string, value?: number) => ({
    id: crypto.randomUUID(), section: "books", kind, itemId: String(b.id), title: String(b.title ?? ""), at: now.toISOString(), ...(value ? { value } : {}),
  });
  const events: any[] = [];
  const changed = old.status !== cur.status;
  if (changed && cur.status === "reading") events.push(ev("started"));
  const delta = cur.lastReadingPage - old.page;
  if (delta > 0 && (old.status === "reading" || cur.status === "reading")) events.push(ev("read", delta));
  if (changed && cur.status === "read") events.push(ev("finished"));
  if (changed && cur.status === "abandoned") events.push(ev("abandoned"));
  return { fields, events };
}

const booksList: Tool = {
  name: "books_list",
  title: "Books: library",
  description: "Andrea's books (BookFrog), filtered by reading status, list name or text (title/author). Reading books first, then by most recent activity.",
  input: schema({
    status: { type: "string", enum: ["not-started", "reading", "read", "abandoned", "wishlist", "favorite"] },
    list: { type: "string", maxLength: 80 },
    query: { type: "string", maxLength: 100 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const lib = await library(ctx);
    let books = lib.books;
    if (a.list) {
      const l = lib.lists.find((x) => norm(x.name) === norm(a.list));
      if (!l) throw new ToolError(`No list "${a.list}". Lists: ${lib.lists.map((x) => x.name).join(", ")}`);
      const ids = new Set(l.bookIds.map(String));
      books = books.filter((b) => ids.has(String(b.id)));
    }
    if (a.status === "wishlist") books = books.filter((b) => b.wishlist);
    else if (a.status === "favorite") books = books.filter((b) => b.favorite);
    else if (a.status) books = books.filter((b) => (b.status ?? "not-started") === a.status);
    books = books.filter((b) => matches(a.query, b.title, b.authors, b.series));
    const key = (b: any) => Math.max(Number(b.updatedAt) || 0, Number(b.finishedAt) || 0, Number(b.startedAt) || 0);
    books.sort((x, y) => Number(y.status === "reading") - Number(x.status === "reading") || key(y) - key(x));
    return { total: books.length, books: books.slice(0, a.limit ?? 25).map(bookOut), lists: lib.lists.map((l) => l.name) };
  },
};

const booksProgress: Tool = {
  name: "books_update_progress",
  title: "Books: update reading progress",
  description: "Sets the page Andrea reached and/or the reading status of a book. Reaching the last page marks it read; starting stamps the start date.",
  input: schema({
    book: { type: "string", maxLength: 150, description: "Book id or title" },
    page: { type: "integer", minimum: 0, maximum: 100_000 },
    status: { type: "string", enum: ["not-started", "reading", "read", "abandoned"] },
  }, ["book"]),
  kind: "write",
  async run(ctx, a) {
    if (a.page === undefined && !a.status) throw new ToolError("Give a page or a status");
    const b = findBook((await library(ctx)).books, a.book);
    const { fields, events } = bookChange(b, { page: a.page, status: a.status }, ctx.now);
    if (Object.keys(fields).length === 0) return { book: bookOut(b), changed: false };
    const r = await callService<any>(ctx, "bookfrog", "bridge.php", { method: "POST", query: { action: "patchBook" }, body: { id: b.id, fields } });
    if (events.length) await callService(ctx, "bookfrog", "bridge.php", { method: "POST", query: { action: "addEvents" }, body: { events } }).catch(() => null);
    return { book: bookOut(r?.book ?? { ...b, ...fields }), changed: true };
  },
};

const booksRate: Tool = {
  name: "books_rate",
  title: "Books: rate a book",
  description: "Sets a book's rating, 1–5 stars (0 clears it).",
  input: schema({ book: { type: "string", maxLength: 150 }, rating: { type: "integer", minimum: 0, maximum: 5 } }, ["book", "rating"]),
  kind: "write",
  async run(ctx, a) {
    const b = findBook((await library(ctx)).books, a.book);
    const r = await callService<any>(ctx, "bookfrog", "bridge.php", { method: "POST", query: { action: "patchBook" }, body: { id: b.id, fields: { rating: a.rating } } });
    return { book: bookOut(r?.book ?? { ...b, rating: a.rating }) };
  },
};

export const libraryTools: Tool[] = [
  tvLibrary, tvNext, tvHistory, tvMarkWatched, tvAddWatchlist,
  moviesLists, moviesList, moviesSearch, moviesAdd, moviesWatched, moviesRate,
  booksList, booksProgress, booksRate,
];


