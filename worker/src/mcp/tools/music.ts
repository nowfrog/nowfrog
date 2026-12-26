import type { Command } from "../../commands";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { readJSON, writeJSON } from "../util";
import { schema, type PropSchema } from "../validate";
import { matches, norm } from "./backend";
import { pendingCommands, pinned, queue, resolve, stillThere, type Named } from "./life-common";
import { hasFile, photoProps, releaseStaged, stagePhoto } from "./file-input";
import { docKey, requireSection } from "./phone";
import { MusicSearchUnavailable, searchMusic, type MusicAlbum, type MusicArtist, type MusicKind, type MusicTrack } from "./music-search";

/**
 * Music (Spotifrog): the library is read from the phone backup `Documents/Music/library.json` (Spotifrog backup format,
 * written by LibraryAutoBackup), with the `music.*` commands still waiting applied on top. Changes are queued for the
 * phone, which applies them through MusicLibrary like the screens do. Catalog search runs here (YouTube Music
 * innertube, music-search.ts). When it is not reachable, the write tools take "Title — Artist" and the phone finds the
 * song with its own search, recording what it picked in the command result. There is no playback tool, on purpose.
 */

const LIBRARY = "Music/library.json";
/** A library with years of plays is bigger than the other backup files. */
const MAX_LIBRARY = 40_000_000;
const SEEN_KEY = "mcp/music-seen.json";
const SEEN_MAX = 500;

// MARK: library state

interface RawLib {
  createdAt?: string;
  tracks?: { id: string; title: string; artists?: string[]; album?: string; albumId?: string; artistId?: string; durationSec?: number; artworkUrl?: string }[];
  liked?: { trackId: string; likedAt?: number }[];
  playlists?: { id: number; name: string; createdAt?: number; updatedAt?: number; tracks?: { trackId: string; addedAt?: number }[] }[];
  followedArtists?: { id: string; name: string; followedAt?: number; artworkUrl?: string }[];
  savedAlbums?: { id: string; title: string; artists?: string[]; savedAt?: number; artistId?: string; year?: string; artworkUrl?: string }[];
}

/** A song as the phone commands carry it: `id` missing = the phone looks it up by title and artist. */
export interface TrackArg {
  id?: string;
  title: string;
  artists: string[];
  album?: string;
  albumId?: string;
  artistId?: string;
  durationSec?: number;
  artworkUrl?: string;
}

interface Playlist extends Named {
  numId?: number;
  ref?: string;
  updatedAt?: number;
  tracks: TrackArg[];
}

interface Artist extends Named { artworkUrl?: string }
interface Album { id?: string; title: string; artists: string[]; artistId?: string; year?: string; artworkUrl?: string; pending?: boolean }

interface MusicState {
  /** false when the backup has no library.json yet (Music never opened, or no backup since). */
  present: boolean;
  backupAt?: string;
  tracks: Map<string, TrackArg>;
  liked: (TrackArg & { pending?: boolean })[];
  playlists: Playlist[];
  artists: Artist[];
  albums: Album[];
  waiting: number;
}

async function readLibrary(ctx: ToolCtx): Promise<RawLib | null> {
  const o = await ctx.env.BACKUP.get(docKey(LIBRARY));
  if (!o) return null;
  if (o.size > MAX_LIBRARY) {
    await o.body.cancel();
    throw new ToolError("The music library in the backup is too large to read.");
  }
  try {
    const v = JSON.parse(await o.text());
    return v && typeof v === "object" ? (v as RawLib) : null;
  } catch {
    return null;
  }
}

const str = (v: unknown): string | undefined => (typeof v === "string" && v ? v : undefined);
const strs = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : []);

function cleanTrack(t: any): TrackArg | undefined {
  if (!t || typeof t !== "object" || typeof t.title !== "string") return undefined;
  return {
    id: str(t.id), title: t.title, artists: strs(t.artists), album: str(t.album), albumId: str(t.albumId), artistId: str(t.artistId),
    durationSec: typeof t.durationSec === "number" && t.durationSec > 0 ? t.durationSec : undefined, artworkUrl: str(t.artworkUrl),
  };
}

function plId(p: { numId?: number; ref?: string }, a: Record<string, unknown>): boolean {
  return (typeof a.playlistId === "number" && a.playlistId === p.numId) || (typeof a.playlistRef === "string" && a.playlistRef === p.ref);
}

/** Applies the waiting `music.*` commands, oldest first, so what Claude just queued is visible and usable at once. */
export function overlay(s: MusicState, commands: Command[]): void {
  const trackKey = (t: TrackArg) => t.id ?? `${norm(t.title)}|${norm(t.artists.join(","))}`;
  for (const c of commands) {
    const a = c.args as Record<string, any>;
    const pl = () => s.playlists.find((p) => plId(p, a));
    switch (c.type) {
      case "music.like":
        for (const t of (Array.isArray(a.tracks) ? a.tracks : []).map(cleanTrack).filter(Boolean) as TrackArg[]) {
          if (!s.liked.some((x) => trackKey(x) === trackKey(t))) s.liked.unshift({ ...t, pending: true });
        }
        break;
      case "music.unlike": {
        const ids = new Set(strs(a.trackIds));
        s.liked = s.liked.filter((t) => !t.id || !ids.has(t.id));
        break;
      }
      case "music.playlist_create":
        if (typeof a.playlistRef === "string") {
          s.playlists.unshift({
            id: a.playlistRef, ref: a.playlistRef, name: String(a.name ?? ""), pending: true,
            tracks: (Array.isArray(a.tracks) ? a.tracks : []).map(cleanTrack).filter(Boolean) as TrackArg[],
          });
        }
        break;
      case "music.playlist_rename": {
        const p = pl();
        if (p && typeof a.name === "string") p.name = a.name;
        break;
      }
      case "music.playlist_delete":
        s.playlists = s.playlists.filter((p) => !plId(p, a));
        break;
      case "music.playlist_add": {
        const p = pl();
        if (p) p.tracks.push(...((Array.isArray(a.tracks) ? a.tracks : []).map(cleanTrack).filter(Boolean) as TrackArg[]));
        break;
      }
      case "music.playlist_remove": {
        const p = pl();
        const ids = new Set(strs(a.trackIds));
        if (p) p.tracks = p.tracks.filter((t) => !t.id || !ids.has(t.id));
        break;
      }
      case "music.artist_follow": {
        const ar = a.artist ?? {};
        const name = String(ar.name ?? "");
        if (!s.artists.some((x) => (ar.id && x.id === ar.id) || norm(x.name) === norm(name))) {
          s.artists.unshift({ id: str(ar.id) ?? "", name, artworkUrl: str(ar.artworkUrl), pending: true });
        }
        break;
      }
      case "music.artist_unfollow":
        s.artists = s.artists.filter((x) => x.id !== a.artistId);
        break;
      case "music.album_save": {
        const al = a.album ?? {};
        if (!s.albums.some((x) => (al.id && x.id === al.id) || (norm(x.title) === norm(al.title) && norm(x.artists.join()) === norm(strs(al.artists).join())))) {
          s.albums.unshift({ id: str(al.id), title: String(al.title ?? ""), artists: strs(al.artists), year: str(al.year), pending: true });
        }
        break;
      }
      case "music.album_remove":
        s.albums = s.albums.filter((x) => x.id !== a.albumId);
        break;
    }
  }
}

export function stateFrom(lib: RawLib | null): MusicState {
  const tracks = new Map<string, TrackArg>();
  for (const t of Array.isArray(lib?.tracks) ? lib!.tracks! : []) {
    const c = cleanTrack(t);
    if (c?.id) tracks.set(c.id, c);
  }
  const track = (id: string): TrackArg => tracks.get(id) ?? { id, title: "(unknown song)", artists: [] };
  const byTime = <T>(list: T[] | undefined, at: (x: T) => number | undefined) =>
    (Array.isArray(list) ? list : []).slice().sort((x, y) => (at(y) ?? 0) - (at(x) ?? 0));
  return {
    present: !!lib,
    backupAt: str(lib?.createdAt),
    tracks,
    liked: byTime(lib?.liked, (l) => l.likedAt).filter((l) => typeof l?.trackId === "string").map((l) => track(l.trackId)),
    playlists: byTime(lib?.playlists, (p) => p.updatedAt).filter((p) => typeof p?.id === "number").map((p) => ({
      id: String(p.id), numId: p.id, name: String(p.name ?? ""), updatedAt: p.updatedAt,
      tracks: (Array.isArray(p.tracks) ? p.tracks : []).filter((e) => typeof e?.trackId === "string").map((e) => track(e.trackId)),
    })),
    artists: byTime(lib?.followedArtists, (a) => a.followedAt).filter((a) => typeof a?.id === "string")
      .map((a) => ({ id: a.id, name: String(a.name ?? ""), artworkUrl: str(a.artworkUrl) })),
    albums: byTime(lib?.savedAlbums, (a) => a.savedAt).filter((a) => typeof a?.id === "string")
      .map((a) => ({ id: a.id, title: String(a.title ?? ""), artists: strs(a.artists), artistId: str(a.artistId), year: str(a.year), artworkUrl: str(a.artworkUrl) })),
    waiting: 0,
  };
}

async function musicState(ctx: ToolCtx): Promise<MusicState> {
  requireSection(ctx, "music");
  const s = stateFrom(await readLibrary(ctx));
  const waiting = await pendingCommands(ctx, "music.");
  overlay(s, waiting);
  s.waiting = waiting.length;
  return s;
}

// MARK: what search showed (so writes can name a song by id alone)

interface Seen { tracks: MusicTrack[]; albums: MusicAlbum[]; artists: MusicArtist[] }

async function readSeen(ctx: ToolCtx): Promise<Seen> {
  const s = await readJSON<Partial<Seen>>(ctx.env.BACKUP, SEEN_KEY);
  return { tracks: Array.isArray(s?.tracks) ? s!.tracks! : [], albums: Array.isArray(s?.albums) ? s!.albums! : [], artists: Array.isArray(s?.artists) ? s!.artists! : [] };
}

async function remember(ctx: ToolCtx, kind: MusicKind, items: { id: string }[]): Promise<void> {
  if (!items.length) return;
  const seen = await readSeen(ctx);
  const ids = new Set(items.map((i) => i.id));
  const key = kind === "songs" ? "tracks" : kind;
  (seen as any)[key] = [...items, ...(seen as any)[key].filter((x: { id: string }) => !ids.has(x.id))].slice(0, SEEN_MAX);
  await writeJSON(ctx.env.BACKUP, SEEN_KEY, seen);
}

// MARK: references

const VIDEO_ID = /^[A-Za-z0-9_-]{11}$/;
const ALBUM_ID = /^MPRE[A-Za-z0-9_-]{5,40}$/;
const ARTIST_ID = /^UC[A-Za-z0-9_-]{22}$/;

/** "Title — Artist" (em or en dash, or " - " as the last separator) → title and artist; no separator: title only. */
export function splitRef(ref: string): { title: string; artist?: string } {
  const m = /^(.*\S)\s+[—–]\s+(\S.*)$/.exec(ref) ?? /^(.*\S)\s+-\s+(\S.*)$/.exec(ref);
  return m ? { title: m[1].trim(), artist: m[2].trim() } : { title: ref.trim() };
}

function trackLabel(t: TrackArg): string {
  return `“${t.title}”${t.artists.length ? ` by ${t.artists.join(", ")}` : ""}`;
}

function fromSearch(t: MusicTrack): TrackArg {
  return { id: t.id, title: t.title, artists: t.artists ?? [], album: t.album, albumId: t.albumId, artistId: t.artistId, durationSec: t.durationSec, artworkUrl: t.artworkUrl };
}

function sameSong(t: TrackArg, title: string, artist?: string): boolean {
  return norm(t.title) === norm(title) && (!artist || t.artists.some((a) => norm(a) === norm(artist)) || matches(artist, t.artists));
}

/** Songs to add: an id from music_search or the library (full details), or "Title — Artist" (the phone finds it). */
async function songsToAdd(ctx: ToolCtx, s: MusicState, refs: string[]): Promise<TrackArg[]> {
  if (!refs.length) throw new ToolError("Give at least one song.");
  let seen: Seen | undefined;
  const out: TrackArg[] = [];
  for (const ref of refs) {
    if (VIDEO_ID.test(ref)) {
      seen ??= await readSeen(ctx);
      const hit = s.tracks.get(ref) ?? s.liked.find((t) => t.id === ref) ?? seen.tracks.map(fromSearch).find((t) => t.id === ref);
      if (!hit) throw new ToolError(`Unknown song id "${ref}". Find it with music_search first, or pass "Title — Artist".`);
      out.push({ ...hit });
      continue;
    }
    const { title, artist } = splitRef(ref);
    const known = [...s.tracks.values()].find((t) => sameSong(t, title, artist));
    out.push(known ? { ...known } : { title, artists: artist ? [artist] : [] });
  }
  return out;
}

/** Songs already in a list (liked, a playlist): by id, or "Title — Artist" / title matched among them. */
function songsIn(list: TrackArg[], refs: string[], where: string): TrackArg[] {
  if (!refs.length) throw new ToolError("Give at least one song.");
  const out = new Map<string, TrackArg>();
  for (const ref of refs) {
    const byId = list.find((t) => t.id === ref);
    if (byId) {
      out.set(byId.id!, byId);
      continue;
    }
    if (VIDEO_ID.test(ref)) throw new ToolError(`The song id "${ref}" is not in ${where} (as of the last backup).`);
    const { title, artist } = splitRef(ref);
    let hits = list.filter((t) => t.id && sameSong(t, title, artist));
    if (!hits.length) hits = list.filter((t) => t.id && matches(title, t.title) && (!artist || matches(artist, t.artists)));
    const ids = new Set(hits.map((t) => t.id));
    if (!ids.size) throw new ToolError(`No song matching "${ref}" in ${where}.`);
    if (ids.size > 1) throw new ToolError(`Several songs in ${where} match "${ref}": ${hits.slice(0, 8).map((t) => `${trackLabel(t)} (id ${t.id})`).join(", ")}. Pass the id.`);
    out.set(hits[0].id!, hits[0]);
  }
  return [...out.values()];
}

function findPlaylist(s: MusicState, ref: string): Playlist {
  const hint = `Playlists: ${s.playlists.map((p) => `${p.name} (id ${p.id})`).join(", ") || "(none)"}`;
  return resolve(s.playlists, ref.trim(), "playlist", hint);
}

function playlistArg(p: Playlist): Record<string, unknown> {
  return p.numId !== undefined ? { playlistId: p.numId } : { playlistRef: p.ref };
}

const playlistFp = (p: Playlist) => JSON.stringify([p.name, p.tracks.length]);

// MARK: output

function trackOut(t: TrackArg & { pending?: boolean }) {
  return {
    id: t.id, title: t.title, artist: t.artists.join(", ") || undefined, album: t.album,
    duration: t.durationSec ? `${Math.floor(t.durationSec / 60)}:${String(t.durationSec % 60).padStart(2, "0")}` : undefined,
    pending: t.pending || undefined,
  };
}

const songsProp = (max: number): PropSchema => ({
  type: "array", maxItems: max, items: { type: "string", maxLength: 300 },
  description: "Each one a song id from music_search or music_library (best), or \"Title — Artist\" (the phone finds the song when it applies the change and command_status shows which one it picked)",
});
const playlistProp: PropSchema = { type: "string", maxLength: 200, description: "Playlist name or id (from music_library; a playlist Claude just created works too)" };

// MARK: read tools

const musicLibrary: Tool = {
  name: "music_library",
  title: "Music: library",
  description: "Andrea's music library (Spotifrog in nowfrog) from the latest phone backup: liked songs (newest first), playlists with their songs, followed artists, saved albums. " +
    "Changes Claude queued and the phone has not applied yet show with pending: true. Use `playlist` for one playlist's full song list, `query` to filter by title or artist.",
  input: schema({
    section: { type: "string", enum: ["all", "liked", "playlists", "artists", "albums"], description: "Default all" },
    playlist: playlistProp,
    query: { type: "string", maxLength: 100 },
    limit: { type: "integer", minimum: 1, maximum: 200, description: "Max songs per list (default 25)" },
    offset: { type: "integer", minimum: 0, maximum: 100_000, description: "Skip this many songs of each list (paging)" },
  }),
  kind: "read",
  async run(ctx, a) {
    const s = await musicState(ctx);
    if (!s.present && !s.waiting) {
      throw new ToolError("There is no music library in the backup yet: Andrea needs to open Music in nowfrog once (and the backup to run).");
    }
    const limit = a.limit ?? 25;
    const offset = a.offset ?? 0;
    const page = <T>(l: T[]) => l.slice(offset, offset + limit);
    const songFilter = (l: TrackArg[]) => l.filter((t) => matches(a.query, t.title, t.artists, t.album));
    const base = { backup_at: s.backupAt, waiting_changes: s.waiting || undefined };
    if (a.playlist) {
      const p = findPlaylist(s, a.playlist);
      const list = songFilter(p.tracks);
      return { ...base, playlist: { id: p.id, name: p.name, pending: p.pending, track_count: p.tracks.length, matching: a.query ? list.length : undefined, tracks: page(list).map(trackOut) } };
    }
    const sec = a.section ?? "all";
    const show = (k: string) => sec === "all" || sec === k;
    const liked = songFilter(s.liked);
    const playlists = s.playlists.filter((p) => !a.query || matches(a.query, p.name) || songFilter(p.tracks).length);
    const artists = s.artists.filter((x) => matches(a.query, x.name));
    const albums = s.albums.filter((x) => matches(a.query, x.title, x.artists));
    return {
      ...base,
      counts: { liked: s.liked.length, playlists: s.playlists.length, followed_artists: s.artists.length, saved_albums: s.albums.length },
      liked: show("liked") ? { total: liked.length, tracks: page(liked).map(trackOut) } : undefined,
      playlists: show("playlists") ? playlists.map((p) => {
        const list = a.query && !matches(a.query, p.name) ? songFilter(p.tracks) : p.tracks;
        return { id: p.id, name: p.name, pending: p.pending, track_count: p.tracks.length, tracks: page(list).map(trackOut) };
      }) : undefined,
      followed_artists: show("artists") ? artists.map((x) => ({ id: x.id || undefined, name: x.name, pending: x.pending })) : undefined,
      saved_albums: show("albums") ? albums.map((x) => ({ id: x.id, title: x.title, artist: x.artists.join(", ") || undefined, year: x.year, pending: x.pending })) : undefined,
    };
  },
};

const musicSearch: Tool = {
  name: "music_search",
  title: "Music: search the catalog",
  description: "Searches YouTube Music (the catalog Spotifrog plays): songs (default), albums or artists, with the ids the other music tools take. " +
    "If the search is not reachable, the write tools also take \"Title — Artist\" and the phone finds the song itself.",
  input: schema({
    query: { type: "string", minLength: 1, maxLength: 200 },
    kind: { type: "string", enum: ["songs", "albums", "artists"], description: "Default songs" },
    limit: { type: "integer", minimum: 1, maximum: 20, description: "Default 10" },
  }, ["query"]),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "music");
    const kind = (a.kind ?? "songs") as MusicKind;
    let res;
    try {
      res = await searchMusic(ctx.fetch, a.query, kind, a.limit ?? 10);
    } catch (e) {
      if (!(e instanceof MusicSearchUnavailable)) throw e;
      throw new ToolError(`${e.message}. Search is not available from the server right now: pass "Title — Artist" to the music write tools instead, and the phone finds the song when it applies the change (command_status shows which one it picked).`);
    }
    await remember(ctx, kind, res.items);
    const s = await musicState(ctx).catch(() => null);
    const likedIds = new Set(s?.liked.map((t) => t.id).filter(Boolean));
    if (res.kind === "songs") {
      return { kind, results: res.items.map((t) => ({ ...trackOut(fromSearch(t)), album_id: t.albumId, artist_id: t.artistId, liked: likedIds.has(t.id) || undefined })) };
    }
    if (res.kind === "albums") {
      const saved = new Set(s?.albums.map((x) => x.id));
      return { kind, results: res.items.map((x) => ({ id: x.id, title: x.title, artist: x.artists.join(", ") || undefined, year: x.year, type: x.kind, saved: saved.has(x.id) || undefined })) };
    }
    const followed = new Set(s?.artists.map((x) => x.id));
    return { kind, results: res.items.map((x) => ({ id: x.id, name: x.name, followed: followed.has(x.id) || undefined })) };
  },
};

// MARK: write tools

function many(n: number, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

function songsText(list: TrackArg[]): string {
  return list.length <= 3 ? list.map(trackLabel).join(", ") : many(list.length, "song");
}

const musicLike: Tool = {
  name: "music_like",
  title: "Music: like songs",
  description: "Adds songs to Andrea's Liked songs.",
  input: schema({ tracks: songsProp(50) }, ["tracks"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const list = await songsToAdd(ctx, s, a.tracks);
    return queue(ctx, "music.like", { tracks: list }, `Like ${songsText(list)}`);
  },
};

const musicUnlike: Tool = {
  name: "music_unlike",
  title: "Music: unlike songs",
  description: "Removes songs from Liked songs (by id or \"Title — Artist\" among the liked ones).",
  input: schema({ tracks: songsProp(50) }, ["tracks"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const list = songsIn(s.liked, a.tracks, "Liked songs");
    return queue(ctx, "music.unlike", { trackIds: list.map((t) => t.id) }, `Unlike ${songsText(list)}`);
  },
};

const musicCreatePlaylist: Tool = {
  name: "music_create_playlist",
  title: "Music: new playlist",
  description: "Creates a playlist, optionally with songs. Returns its playlist_id, usable at once by the other playlist tools.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 100 }, tracks: songsProp(200) }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const list = a.tracks?.length ? await songsToAdd(ctx, s, a.tracks) : [];
    const ref = crypto.randomUUID();
    return queue(ctx, "music.playlist_create", { playlistRef: ref, name: a.name, tracks: list.length ? list : undefined },
      `Create playlist “${a.name}”${list.length ? ` with ${songsText(list)}` : ""}`, { playlist_id: ref });
  },
};

const musicRenamePlaylist: Tool = {
  name: "music_rename_playlist",
  title: "Music: rename playlist",
  description: "Renames a playlist (by name or id).",
  input: schema({ playlist: playlistProp, name: { type: "string", minLength: 1, maxLength: 100 } }, ["playlist", "name"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const p = findPlaylist(s, a.playlist);
    return queue(ctx, "music.playlist_rename", { ...playlistArg(p), name: a.name }, `Rename playlist “${p.name}” to “${a.name}”`);
  },
};

const musicSetPlaylistCover: Tool = {
  name: "music_set_playlist_cover",
  title: "Music: playlist photo",
  description:
    "Sets a playlist's photo (by name or id; a playlist Claude just created works too), as Choose Photo on the playlist page: the phone crops it " +
    "square (at most 1024 px, JPEG) and the previous photo is replaced. Give photo_base64 or photo_url: JPEG, PNG or HEIC, at most 10 MB. " +
    "The photo waits privately for the phone and is deleted once applied.",
  input: schema({ playlist: playlistProp, ...photoProps("The playlist's photo") }, ["playlist"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    if (!hasFile(a)) throw new ToolError("Give the photo as photo_base64 or photo_url.");
    const p = findPlaylist(await musicState(ctx), a.playlist);
    const photo = await stagePhoto(ctx, a, "music_set_playlist_cover", { section: "music", ref: p.id });
    return releaseStaged(ctx, photo, () => queue(ctx, "music.playlist_cover", { ...playlistArg(p), photo }, `Set the photo of playlist “${p.name}”`));
  },
};

const musicDeletePlaylist: Tool = {
  name: "music_delete_playlist",
  title: "Music: delete playlist",
  description: "Prepares deleting a playlist. The songs stay in Liked songs and other playlists. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ playlist: playlistProp }, ["playlist"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await musicState(ctx);
    const p = findPlaylist(s, a.playlist);
    return pinned(`Delete the playlist “${p.name}” (${many(p.tracks.length, "song")})`, { id: p.id, fp: playlistFp(p) });
  },
  async run(ctx, a) {
    const s = await musicState(ctx);
    const p = stillThere(s.playlists, a.target, playlistFp, "playlist");
    return queue(ctx, "music.playlist_delete", { ...playlistArg(p), name: p.name }, `Delete playlist “${p.name}”`);
  },
};

const musicAddToPlaylist: Tool = {
  name: "music_add_to_playlist",
  title: "Music: add to playlist",
  description: "Adds songs at the end of a playlist.",
  input: schema({ playlist: playlistProp, tracks: songsProp(200) }, ["playlist", "tracks"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const p = findPlaylist(s, a.playlist);
    const list = await songsToAdd(ctx, s, a.tracks);
    const already = list.filter((t) => t.id && p.tracks.some((x) => x.id === t.id));
    return queue(ctx, "music.playlist_add", { ...playlistArg(p), tracks: list }, `Add ${songsText(list)} to playlist “${p.name}”`,
      already.length ? { warning: `Already in the playlist (added again): ${already.map(trackLabel).join(", ")}` } : {});
  },
};

const musicRemoveFromPlaylist: Tool = {
  name: "music_remove_from_playlist",
  title: "Music: remove from playlist",
  description: "Takes songs out of a playlist (every copy of each). The songs stay in Liked songs and other playlists.",
  input: schema({ playlist: playlistProp, tracks: songsProp(200) }, ["playlist", "tracks"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const p = findPlaylist(s, a.playlist);
    const list = songsIn(p.tracks, a.tracks, `the playlist “${p.name}”`);
    return queue(ctx, "music.playlist_remove", { ...playlistArg(p), trackIds: list.map((t) => t.id) }, `Remove ${songsText(list)} from playlist “${p.name}”`);
  },
};

const artistProp: PropSchema = { type: "string", minLength: 1, maxLength: 200, description: "Artist id from music_search (kind artists) or music_library, or the artist's name" };
const albumProp: PropSchema = { type: "string", minLength: 1, maxLength: 300, description: "Album id from music_search (kind albums) or music_library, or \"Album — Artist\"" };

const musicFollowArtist: Tool = {
  name: "music_follow_artist",
  title: "Music: follow artist",
  description: "Follows an artist. With a name instead of an id, the phone picks the best match of its own artist search.",
  input: schema({ artist: artistProp }, ["artist"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    let artist: { id?: string; name: string; artworkUrl?: string };
    if (ARTIST_ID.test(a.artist)) {
      const hit = s.artists.find((x) => x.id === a.artist) ?? (await readSeen(ctx)).artists.find((x) => x.id === a.artist);
      if (!hit) throw new ToolError(`Unknown artist id "${a.artist}". Find it with music_search (kind artists) first, or pass the name.`);
      artist = { id: hit.id, name: hit.name, artworkUrl: hit.artworkUrl };
    } else {
      const seen = (await readSeen(ctx)).artists.filter((x) => norm(x.name) === norm(a.artist));
      artist = seen.length === 1 ? { id: seen[0].id, name: seen[0].name, artworkUrl: seen[0].artworkUrl } : { name: a.artist };
    }
    const already = s.artists.some((x) => (artist.id && x.id === artist.id) || norm(x.name) === norm(artist.name));
    return queue(ctx, "music.artist_follow", { artist }, `Follow ${artist.name}`, already ? { warning: "Andrea already follows this artist." } : {});
  },
};

const musicUnfollowArtist: Tool = {
  name: "music_unfollow_artist",
  title: "Music: unfollow artist",
  description: "Stops following an artist (by id or name among the followed ones).",
  input: schema({ artist: artistProp }, ["artist"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const list = s.artists.filter((x) => x.id);
    const hit = resolve(list, a.artist, "followed artist", `Followed: ${list.map((x) => x.name).join(", ") || "(none)"}`);
    return queue(ctx, "music.artist_unfollow", { artistId: hit.id, name: hit.name }, `Unfollow ${hit.name}`);
  },
};

const musicSaveAlbum: Tool = {
  name: "music_save_album",
  title: "Music: save album",
  description: "Saves an album to the library. With \"Album — Artist\" instead of an id, the phone picks the best match of its own album search.",
  input: schema({ album: albumProp }, ["album"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    let album: Album;
    if (ALBUM_ID.test(a.album)) {
      const seen = (await readSeen(ctx)).albums.find((x) => x.id === a.album);
      const hit = s.albums.find((x) => x.id === a.album) ?? seen;
      if (!hit) throw new ToolError(`Unknown album id "${a.album}". Find it with music_search (kind albums) first, or pass "Album — Artist".`);
      album = { id: hit.id, title: hit.title, artists: hit.artists ?? [], artistId: hit.artistId, year: hit.year, artworkUrl: hit.artworkUrl };
    } else {
      const { title, artist } = splitRef(a.album);
      const seen = (await readSeen(ctx)).albums.filter((x) => norm(x.title) === norm(title) && (!artist || x.artists.some((n) => norm(n) === norm(artist))));
      album = seen.length === 1 ? { id: seen[0].id, title: seen[0].title, artists: seen[0].artists, artistId: seen[0].artistId, year: seen[0].year, artworkUrl: seen[0].artworkUrl } : { title, artists: artist ? [artist] : [] };
    }
    const label = `“${album.title}”${album.artists.length ? ` by ${album.artists.join(", ")}` : ""}`;
    const already = album.id && s.albums.some((x) => x.id === album.id);
    return queue(ctx, "music.album_save", { album: { id: album.id, title: album.title, artists: album.artists, artistId: album.artistId, year: album.year, artworkUrl: album.artworkUrl } },
      `Save album ${label}`, already ? { warning: "The album is already saved." } : {});
  },
};

const musicRemoveAlbum: Tool = {
  name: "music_remove_album",
  title: "Music: remove saved album",
  description: "Removes an album from the saved albums (by id or \"Album — Artist\" among the saved ones). Its download, if any, is removed with it.",
  input: schema({ album: albumProp }, ["album"]),
  kind: "write",
  async run(ctx, a) {
    const s = await musicState(ctx);
    const list = s.albums.filter((x) => x.id).map((x) => ({ ...x, id: x.id!, name: x.title }));
    const { title, artist } = splitRef(a.album);
    let hit = list.find((x) => x.id === a.album);
    if (!hit && artist) {
      const l = list.filter((x) => norm(x.title) === norm(title) && x.artists.some((n) => matches(artist, n)));
      if (l.length === 1) hit = l[0];
    }
    hit ??= resolve(list, a.album, "saved album", `Saved albums: ${list.map((x) => x.title).join(", ") || "(none)"}`);
    return queue(ctx, "music.album_remove", { albumId: hit.id, title: hit.title }, `Remove saved album “${hit.title}”`);
  },
};

const musicDownload: Tool = {
  name: "music_download",
  title: "Music: download for offline",
  description: "Queues an offline download on the phone: songs, a playlist, an album (saved to the library first, as in the app) or all Liked songs. Give exactly one of them. " +
    "A downloaded playlist, album or Liked songs keeps following its changes. The phone downloads when it has a connection and space.",
  input: schema({
    tracks: songsProp(100),
    playlist: playlistProp,
    album: albumProp,
    liked: { type: "boolean", description: "true: download all Liked songs" },
  }),
  kind: "write",
  async run(ctx, a) {
    const given = [a.tracks?.length ? 1 : 0, a.playlist ? 1 : 0, a.album ? 1 : 0, a.liked ? 1 : 0].reduce((x, y) => x + y, 0);
    if (given !== 1) throw new ToolError("Give exactly one of: tracks, playlist, album, liked: true.");
    const s = await musicState(ctx);
    if (a.liked) return queue(ctx, "music.download", { liked: true }, `Download Liked songs (${many(s.liked.length, "song")})`);
    if (a.playlist) {
      const p = findPlaylist(s, a.playlist);
      return queue(ctx, "music.download", playlistArg(p), `Download playlist “${p.name}” (${many(p.tracks.length, "song")})`);
    }
    if (a.album) {
      let album: { id?: string; title: string; artists: string[]; artistId?: string; year?: string; artworkUrl?: string };
      const known = s.albums.find((x) => x.id === a.album) ?? (await readSeen(ctx)).albums.find((x) => x.id === a.album);
      if (known) album = { id: known.id, title: known.title, artists: known.artists ?? [], artistId: known.artistId, year: known.year, artworkUrl: known.artworkUrl };
      else if (ALBUM_ID.test(a.album)) throw new ToolError(`Unknown album id "${a.album}". Find it with music_search (kind albums) first, or pass "Album — Artist".`);
      else {
        const { title, artist } = splitRef(a.album);
        const saved = s.albums.find((x) => x.id && norm(x.title) === norm(title) && (!artist || x.artists.some((n) => matches(artist, n))));
        album = saved ? { ...saved } : { title, artists: artist ? [artist] : [] };
      }
      return queue(ctx, "music.download", { album }, `Download album “${album.title}”${album.artists.length ? ` by ${album.artists.join(", ")}` : ""}`);
    }
    const list = await songsToAdd(ctx, s, a.tracks);
    return queue(ctx, "music.download", { tracks: list }, `Download ${songsText(list)}`);
  },
};

export const musicTools: Tool[] = [
  musicLibrary, musicSearch, musicLike, musicUnlike, musicCreatePlaylist, musicRenamePlaylist, musicSetPlaylistCover, musicDeletePlaylist,
  musicAddToPlaylist, musicRemoveFromPlaylist, musicFollowArtist, musicUnfollowArtist, musicSaveAlbum, musicRemoveAlbum, musicDownload,
];
