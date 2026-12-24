import type { Fetcher } from "../../presence";

/**
 * YouTube Music catalog search from the Worker: one innertube POST to music.youtube.com/youtubei/v1/search with the
 * WEB_REMIX client and the filter of one category (songs, albums, artists), parsed like Spotifrog's YouTubeMusicSource
 * (tools/youtube-js). Ids are the ones the app stores: videoId for songs, MPRE… browseId for albums, UC… channel id
 * for artists. No account, no cookies: the same anonymous request the music.youtube.com page makes.
 */

export type MusicKind = "songs" | "albums" | "artists";

export interface MusicTrack {
  id: string;
  title: string;
  artists: string[];
  album?: string;
  albumId?: string;
  artistId?: string;
  durationSec?: number;
  artworkUrl?: string;
}

export interface MusicAlbum {
  id: string;
  title: string;
  artists: string[];
  artistId?: string;
  year?: string;
  kind?: string;
  artworkUrl?: string;
}

export interface MusicArtist {
  id: string;
  name: string;
  artworkUrl?: string;
}

export type MusicResults =
  | { kind: "songs"; items: MusicTrack[] }
  | { kind: "albums"; items: MusicAlbum[] }
  | { kind: "artists"; items: MusicArtist[] };

const ENDPOINT = "https://music.youtube.com/youtubei/v1/search?prettyPrint=false";
const CLIENT = { clientName: "WEB_REMIX", clientVersion: "1.20241211.07.00", hl: "en", gl: "IT" };
/** The search filters of music.youtube.com (Songs, Albums, Artists chips). */
const PARAMS: Record<MusicKind, string> = {
  songs: "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D",
  albums: "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D",
  artists: "EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D",
};

export class MusicSearchUnavailable extends Error {}

export async function searchMusic(fetcher: Fetcher, query: string, kind: MusicKind, limit = 10): Promise<MusicResults> {
  let r: Response;
  try {
    r = await fetcher(ENDPOINT, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Origin: "https://music.youtube.com",
        Referer: "https://music.youtube.com/",
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
        "X-YouTube-Client-Name": "67",
        "X-YouTube-Client-Version": CLIENT.clientVersion,
      },
      body: JSON.stringify({ context: { client: CLIENT }, query, params: PARAMS[kind] }),
      signal: AbortSignal.timeout(10_000),
    });
  } catch (e) {
    throw new MusicSearchUnavailable(`YouTube Music did not answer (${e instanceof Error ? e.message : String(e)})`);
  }
  if (!r.ok) {
    await r.body?.cancel();
    throw new MusicSearchUnavailable(`YouTube Music answered HTTP ${r.status}`);
  }
  let data: unknown;
  try {
    data = await r.json();
  } catch {
    throw new MusicSearchUnavailable("YouTube Music sent something that is not JSON");
  }
  return parseSearch(data, kind, limit);
}

// MARK: parsing (exported for the tests)

type Obj = Record<string, any>;

function obj(v: unknown): Obj | undefined {
  return v && typeof v === "object" && !Array.isArray(v) ? (v as Obj) : undefined;
}

function arr(v: unknown): unknown[] {
  return Array.isArray(v) ? v : [];
}

interface Run { text: string; browseId?: string; pageType?: string; videoId?: string }

function runs(text: unknown): Run[] {
  return arr(obj(text)?.runs).map((x) => {
    const r = obj(x) ?? {};
    const nav = obj(r.navigationEndpoint);
    const browse = obj(nav?.browseEndpoint);
    return {
      text: typeof r.text === "string" ? r.text : "",
      browseId: typeof browse?.browseId === "string" ? browse.browseId : undefined,
      pageType: browse?.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType,
      videoId: typeof nav?.watchEndpoint?.videoId === "string" ? nav.watchEndpoint.videoId : undefined,
    };
  });
}

function column(item: Obj, i: number): Run[] {
  return runs(obj(arr(item.flexColumns)[i])?.musicResponsiveListItemFlexColumnRenderer?.text);
}

function largestThumb(item: Obj): string | undefined {
  const list = arr(item.thumbnail?.musicThumbnailRenderer?.thumbnail?.thumbnails).map(obj).filter(Boolean) as Obj[];
  const best = list.reduce<Obj | undefined>((b, t) => (!b || (t.width ?? 0) > (b.width ?? 0) ? t : b), undefined);
  return typeof best?.url === "string" ? best.url : undefined;
}

const TYPE_LABELS = new Set(["song", "video", "album", "single", "ep", "artist", "playlist", "episode", "podcast", "profile"]);
const SEP = " • ";

/** The column's text split on " • ", with the run of each part kept (a part made of one linked run keeps its link). */
function parts(rs: Run[]): Run[][] {
  const out: Run[][] = [[]];
  for (const r of rs) {
    if (r.text === SEP || r.text.trim() === "•") out.push([]);
    else out[out.length - 1].push(r);
  }
  return out.filter((p) => p.length && p.map((r) => r.text).join("").trim());
}

function partText(p: Run[]): string {
  return p.map((r) => r.text).join("").trim();
}

export function durationOf(text: string): number | undefined {
  const m = /^(?:(\d+):)?(\d{1,2}):(\d{2})$/.exec(text.trim());
  if (!m) return undefined;
  return Number(m[1] ?? 0) * 3600 + Number(m[2]) * 60 + Number(m[3]);
}

function shelfItems(data: unknown): Obj[] {
  const out: Obj[] = [];
  const tabs = arr(obj(obj(data)?.contents)?.tabbedSearchResultsRenderer?.tabs);
  for (const t of tabs) {
    for (const s of arr(obj(t)?.tabRenderer?.content?.sectionListRenderer?.contents)) {
      for (const c of arr(obj(s)?.musicShelfRenderer?.contents)) {
        const it = obj(obj(c)?.musicResponsiveListItemRenderer);
        if (it) out.push(it);
      }
    }
  }
  return out;
}

function trackOf(it: Obj): MusicTrack | undefined {
  const title = column(it, 0);
  const id = it.playlistItemData?.videoId ?? title.find((r) => r.videoId)?.videoId;
  if (typeof id !== "string" || !id) return undefined;
  const ps = parts(column(it, 1));
  if (ps.length && ps[0].length === 1 && !ps[0][0].browseId && TYPE_LABELS.has(partText(ps[0]).toLowerCase())) ps.shift();
  const linkedArtists = ps.flat().filter((r) => r.pageType === "MUSIC_PAGE_TYPE_ARTIST" || r.browseId?.startsWith("UC"));
  const albumRun = ps.flat().find((r) => r.pageType === "MUSIC_PAGE_TYPE_ALBUM" || r.browseId?.startsWith("MPRE"));
  const durPart = ps.find((p) => durationOf(partText(p)) !== undefined);
  // Without links the artists are the first part ("A, B & C").
  const artists = linkedArtists.length ? linkedArtists.map((r) => r.text.trim()).filter(Boolean)
    : ps[0] && ps[0] !== durPart ? partText(ps[0]).split(/,\s*|\s+&\s+/).filter(Boolean) : [];
  return {
    id, title: title.map((r) => r.text).join("").trim(), artists,
    album: albumRun?.text.trim() || undefined, albumId: albumRun?.browseId,
    artistId: linkedArtists[0]?.browseId,
    durationSec: durPart ? durationOf(partText(durPart)) : undefined,
    artworkUrl: largestThumb(it),
  };
}

function albumOf(it: Obj): MusicAlbum | undefined {
  const id = it.navigationEndpoint?.browseEndpoint?.browseId;
  if (typeof id !== "string" || !id.startsWith("MPRE")) return undefined;
  const ps = parts(column(it, 1));
  let kind: string | undefined;
  if (ps.length && TYPE_LABELS.has(partText(ps[0]).toLowerCase())) kind = partText(ps.shift()!).toLowerCase();
  const yearPart = ps.find((p) => /^(1[89]|20)\d{2}$/.test(partText(p)));
  const linked = ps.flat().filter((r) => r.browseId?.startsWith("UC"));
  const plain = ps.filter((p) => p !== yearPart).map(partText).filter(Boolean);
  return {
    id, title: partText(column(it, 0)), artists: linked.length ? linked.map((r) => r.text.trim()) : plain.slice(0, 1),
    artistId: linked[0]?.browseId, year: yearPart ? partText(yearPart) : undefined, kind, artworkUrl: largestThumb(it),
  };
}

function artistOf(it: Obj): MusicArtist | undefined {
  const id = it.navigationEndpoint?.browseEndpoint?.browseId;
  if (typeof id !== "string" || !id.startsWith("UC")) return undefined;
  return { id, name: partText(column(it, 0)), artworkUrl: largestThumb(it) };
}

export function parseSearch(data: unknown, kind: MusicKind, limit = 10): MusicResults {
  const items = shelfItems(data);
  const take = <T>(f: (x: Obj) => T | undefined): T[] => {
    const out: T[] = [];
    const seen = new Set<string>();
    for (const it of items) {
      const v = f(it) as (T & { id: string }) | undefined;
      if (!v || seen.has(v.id)) continue;
      seen.add(v.id);
      out.push(v);
      if (out.length >= limit) break;
    }
    return out;
  };
  if (kind === "songs") return { kind, items: take(trackOf) };
  if (kind === "albums") return { kind, items: take(albumOf) };
  return { kind, items: take(artistOf) };
}
