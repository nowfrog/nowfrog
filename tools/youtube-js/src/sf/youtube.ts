// Vendored verbatim from spotifrog src/core/music/youtube.ts @ a12c6b2 — do not edit here; re-copy from Spotifrog.
import { Innertube, Misc, Platform, YTMusic, YTNodes } from 'youtubei.js';
import type { Types } from 'youtubei.js';
import { combineSearchParts } from './searchParts';
import type {
  AlbumDetail,
  AlbumSummary,
  ArtistDetail,
  ArtistOptions,
  ArtistSummary,
  Charts,
  MoodCategory,
  MoodShelf,
  MusicSource,
  ReleaseKind,
  RemotePlaylistDetail,
  RemotePlaylistSummary,
  SearchItem,
  SearchKind,
  SearchPage,
  SearchResults,
  StreamAttempt,
  StreamInfo,
  Track,
} from './types';
import { StreamUnavailableError } from './types';
import { pickAudioFormat, parseExpiry, type RawFormat } from './formats';
import {
  AttemptFailure,
  AttemptTimeoutError,
  aggregateStreamFailure,
  classifyProbeStatus,
  classifyStreamError,
  formatAttempts,
} from './streamErrors';

/*
 * Esito della prova (Node 24, Windows, IP residenziale, youtubei.js 18.3.0):
 * il client IOS restituisce URL diretti (itag 139/140, HTTP 206 su Range) SENZA PO token e SENZA decifratura,
 * MA (come YTMUSIC) gli stream dei brani musicali danno HTTP 403 dopo il primo 1 MiB (9/9 brani su Node).
 * VISIONOS scarica i brani per intero (9/9): per questo e' il primo client di default, e la probe in getStream
 * controlla l'accesso oltre il confine di 1 MiB (Range bytes=1048576-1048577) quando la dimensione e' nota.
 * YTMUSIC funziona senza PO token ma restituisce signatureCipher: serve la decifratura via `evaluate`.
 * WEB fallisce ("No valid URL to decipher").
 *
 * Nomi client InnerTube (type InnerTubeClient di youtubei.js 18): 'VISIONOS', 'IOS', 'YTMUSIC' esistono con questi nomi.
 * Altri disponibili: WEB, MWEB, ANDROID, ANDROID_VR, VISIONOS, YTMUSIC_ANDROID, TV, TV_EMBEDDED, WEB_EMBEDDED...
 *
 * Il file non importa nulla di React Native: in RN la sorgente si crea con createYouTubeSource
 * (src/platform/youtubeSource.ts), che passa sempre un `evaluate` (Platform.shim.eval) per decifrare gli URL.
 *
 * Il player JS viene scaricato sempre (retrieve_player predefinito): getBasicInfo manda il suo signatureTimestamp
 * e la decifratura (firma e parametro n) ne ha bisogno; caricarlo solo per YTMUSIC cambierebbe le richieste dei
 * client che oggi funzionano sul telefono.
 */

export type YtClient = Types.InnerTubeClient;

export interface YouTubeMusicSourceOptions {
  /** Ordine dei client InnerTube da provare in getStream. Default ['VISIONOS', 'IOS', 'YTMUSIC']. */
  clients?: YtClient[];
  /**
   * Valutatore JS per decifrare gli URL (Platform.shim.eval). Riceve il corpo di una funzione
   * (che può usare `env`) e `env`; deve eseguirlo e restituire l'oggetto risultante { sig?, n? }.
   * Default: `new Function('env', code)(env)`, installato solo se nessuna istanza ne ha gia' installato uno.
   */
  evaluate?: (code: string, env: Record<string, unknown>) => unknown;
}

const DEFAULT_CLIENTS: YtClient[] = ['VISIONOS', 'IOS', 'YTMUSIC'];
const ONE_MIB = 1048576;
/** Tempo massimo per ogni client in getStream (info + decifratura + probe); allo scadere si passa al successivo. */
const CLIENT_ATTEMPT_TIMEOUT_MS = 8000;

/** Rifiuta con AttemptTimeoutError se la promise non si risolve entro ms. Solo setTimeout: va su Node e React Native. */
function withTimeout<T>(p: Promise<T>, ms: number, onTimeout?: () => void): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => {
      onTimeout?.();
      reject(new AttemptTimeoutError(ms));
    }, ms);
  });
  return Promise.race([p, timeout]).finally(() => clearTimeout(timer));
}

const defaultEvaluate = (code: string, env: Record<string, unknown>): unknown =>
  new Function('env', code)(env);

/**
 * Platform.shim.eval e' stato globale di processo. Vero quando una create() lo ha gia' installato: una create()
 * successiva senza evaluate non lo sovrascrive. Si usa un flag e non il nome della funzione, che la minificazione cambia.
 */
let installedByUs = false;

interface Thumb {
  url: string;
  width?: number;
}

function largestThumb(thumbs?: Thumb[]): string | undefined {
  if (!thumbs || thumbs.length === 0) return undefined;
  return thumbs.reduce((b, t) => ((t.width ?? 0) > (b.width ?? 0) ? t : b)).url;
}

interface ArtistRef {
  name: string;
  channel_id?: string;
}

/** Brano come lo espongono gli elementi di YouTube Music (liste di ricerca/album/artista e pannello "Up next"). */
interface RawSong {
  id: string | undefined;
  title: string | undefined;
  artists: ArtistRef[] | undefined;
  album: { id?: string; name: string } | undefined;
  durationSec: number | undefined;
  thumbnails: { url: string; width?: number }[] | undefined;
}

/** Mappatura unica brano -> Track. `fallback` completa i campi che la pagina (album/artista) non da' per brano. */
function toTrack(raw: RawSong, fallback: Partial<Track> = {}): Track | undefined {
  if (!raw.id) return undefined;
  const artists = raw.artists?.length ? raw.artists : undefined;
  return {
    id: raw.id,
    title: raw.title ?? '',
    artists: artists ? artists.map((a) => a.name) : (fallback.artists ?? []),
    album: raw.album?.name ?? fallback.album,
    durationSec: raw.durationSec ?? 0,
    artworkUrl: largestThumb(raw.thumbnails) ?? fallback.artworkUrl,
    albumId: raw.album?.id ?? fallback.albumId,
    artistId: artists ? artists[0].channel_id : fallback.artistId,
  };
}

function listItemToTrack(it: YTNodes.MusicResponsiveListItem, fallback?: Partial<Track>): Track | undefined {
  return toTrack(
    {
      id: it.id,
      title: it.title,
      artists: it.artists,
      album: it.album,
      durationSec: it.duration?.seconds,
      thumbnails: it.thumbnails,
    },
    fallback,
  );
}

/**
 * Artisti di un brano di playlist. I video (es. le playlist di classifica) non hanno la colonna artisti: l'autore
 * e' nella seconda colonna, con link ai canali ("Shakira & Burna Boy") oppure solo testo.
 */
function listItemArtists(it: YTNodes.MusicResponsiveListItem): ArtistRef[] | undefined {
  if (it.artists?.length) return it.artists;
  if (it.author) return [it.author];
  const col = it.flex_columns?.[1]?.title;
  const linked: ArtistRef[] = [];
  for (const r of col?.runs ?? []) {
    if (!(r instanceof Misc.TextRun)) continue;
    const id: unknown = r.endpoint?.payload?.browseId;
    if (typeof id === 'string' && id.startsWith('UC')) linked.push({ name: r.text, channel_id: id });
  }
  if (linked.length > 0) return linked;
  const name = col?.toString().split(' • ')[0].trim();
  return name && name !== 'N/A' ? [{ name }] : undefined;
}

/** Brano di una playlist; senza nessun artista riconoscibile viene scartato (mai `artists: []`). */
function playlistItemToTrack(it: YTNodes.MusicResponsiveListItem): Track | undefined {
  const t = toTrack({
    id: it.id,
    title: it.title,
    artists: listItemArtists(it),
    album: it.album,
    durationSec: it.duration?.seconds,
    thumbnails: it.thumbnails,
  });
  return t && t.artists.length > 0 ? t : undefined;
}

function panelVideoToTrack(v: YTNodes.PlaylistPanelVideo): Track | undefined {
  return toTrack({
    id: v.video_id,
    title: v.title.toString(),
    artists: v.artists,
    album: v.album,
    durationSec: v.duration?.seconds,
    thumbnails: v.thumbnail,
  });
}

/** Tipo di uscita dalla prima parte del sottotitolo ("Album • Ultimo", "Single • 2026", "EP • …"). */
export function releaseKind(subtitle: string | undefined): ReleaseKind | undefined {
  const first = subtitle?.split('•')[0].trim().toLowerCase();
  return first === 'album' ? 'album' : first === 'single' ? 'single' : first === 'ep' ? 'ep' : undefined;
}

/**
 * Album da un elemento di ricerca (MusicResponsiveListItem) o da un carosello di pagina artista (MusicTwoRowItem).
 * Il tipo viene dal sottotitolo; se manca (es. "2025" nel carosello "Albums") vale `fallbackKind`.
 */
function albumToSummary(
  it: YTNodes.MusicResponsiveListItem | YTNodes.MusicTwoRowItem,
  fallbackKind?: ReleaseKind,
): AlbumSummary | undefined {
  if (!it.id) return undefined;
  const credit: ArtistRef[] = it.artists?.length ? it.artists : it.author ? [it.author] : [];
  const isRow = it instanceof YTNodes.MusicTwoRowItem;
  const subtitle = isRow ? it.subtitle?.toString() : it.flex_columns?.[1]?.title.toString();
  return {
    id: it.id,
    title: isRow ? it.title.toString() : (it.title ?? ''),
    artists: credit.map((a) => a.name),
    artistId: credit[0]?.channel_id,
    year: it.year,
    artworkUrl: largestThumb(isRow ? it.thumbnail : it.thumbnails),
    kind: releaseKind(subtitle) ?? fallbackKind,
  };
}

/**
 * Proprietario di una playlist dal sottotitolo ("Playlist • YouTube Music", "Chart • YouTube Charts",
 * "MEDLEY.DIONYSUS • 643K views"): si tolgono tipo, anno, conteggi e "N/A".
 */
function playlistOwner(subtitle: string | undefined): string | undefined {
  const parts = (subtitle ?? '')
    .split(' • ')
    .map((p) => p.trim())
    .filter(
      (p) =>
        p !== '' &&
        p !== 'N/A' &&
        !/^(playlist|chart|album|single|ep)$/i.test(p) &&
        !/^(19|20)\d{2}$/.test(p) &&
        !/\b(views?|subscribers?|tracks?|songs?|plays?)$/i.test(p),
    );
  return parts.length > 0 ? parts.join(' • ') : undefined;
}

/** Playlist da un risultato di ricerca. */
function playlistToSummary(it: YTNodes.MusicResponsiveListItem): RemotePlaylistSummary | undefined {
  if (!it.id) return undefined;
  return {
    id: it.id,
    title: it.title ?? it.flex_columns?.[0]?.title.toString() ?? '',
    subtitle: it.author?.name ?? playlistOwner(it.flex_columns?.[1]?.title.toString()),
    artworkUrl: largestThumb(it.thumbnails),
  };
}

function artistToSummary(it: YTNodes.MusicResponsiveListItem): ArtistSummary | undefined {
  if (!it.id) return undefined;
  return { id: it.id, name: it.name ?? it.title ?? '', artworkUrl: largestThumb(it.thumbnails) };
}

function collect<I, O>(items: readonly I[] | undefined, map: (i: I) => O | undefined, limit?: number): O[] {
  const out: O[] = [];
  for (const i of items ?? []) {
    const m = map(i);
    if (m !== undefined) out.push(m);
    if (limit !== undefined && out.length >= limit) break;
  }
  return out;
}

/** Primo link a un artista (browseId) in un testo con run, es. la riga "strapline" di un album. */
function textArtist(text: Misc.Text | undefined): ArtistRef | undefined {
  const name = text?.toString().trim();
  if (!name) return undefined;
  const channel_id = text?.runs
    ?.map((r) => (r instanceof Misc.TextRun ? r.endpoint?.payload?.browseId : undefined))
    .find((id): id is string => typeof id === 'string');
  return { name, channel_id };
}

/** Titolo di una sezione della pagina artista (inglese: la lingua e' quella predefinita). */
function sectionTitle(sec: YTNodes.MusicCarouselShelf | YTNodes.MusicShelf): string {
  return (sec instanceof YTNodes.MusicCarouselShelf ? sec.header?.title : sec.title)?.toString() ?? '';
}

type ArtistSection = YTNodes.MusicCarouselShelf | YTNodes.MusicShelf;

function findCarousel(sections: readonly ArtistSection[], titleRe: RegExp): YTNodes.MusicCarouselShelf | undefined {
  return sections.find(
    (s): s is YTNodes.MusicCarouselShelf => s instanceof YTNodes.MusicCarouselShelf && titleRe.test(sectionTitle(s)),
  );
}

/** Album di una sezione a carosello scelta per titolo; sezione assente -> lista vuota. */
function carouselAlbums(sections: readonly ArtistSection[], titleRe: RegExp, fallbackKind: ReleaseKind): AlbumSummary[] {
  return collect(findCarousel(sections, titleRe)?.contents, (i) =>
    i instanceof YTNodes.MusicTwoRowItem && i.item_type === 'album' ? albumToSummary(i, fallbackKind) : undefined,
  );
}

/** Artisti di una sezione a carosello (es. "Fans might also like"); sezione assente -> lista vuota. */
function carouselArtists(sections: readonly ArtistSection[], titleRe: RegExp): ArtistSummary[] {
  return collect(findCarousel(sections, titleRe)?.contents, (i) =>
    i instanceof YTNodes.MusicTwoRowItem && i.id?.startsWith('UC')
      ? { id: i.id, name: i.title.toString(), artworkUrl: largestThumb(i.thumbnail) }
      : undefined,
  );
}

/*
 * Pagine senza parser in youtubei.js (classifiche, nuove uscite, mood e generi): si leggono dalla risposta grezza di
 * /browse (client YTMUSIC). Forme verificate il 2026-11-15: contents.singleColumnBrowseResultsRenderer.tabs[0]
 * .tabRenderer.content.sectionListRenderer.contents = sezioni musicCarouselShelfRenderer (contents) o gridRenderer
 * (items). Ogni lettura controlla il tipo: una forma inattesa da' liste vuote, non un'eccezione.
 */

function field(v: unknown, ...path: (string | number)[]): unknown {
  let cur = v;
  for (const k of path) {
    if (typeof k === 'number') cur = Array.isArray(cur) ? cur[k] : undefined;
    else if (typeof cur === 'object' && cur !== null && !Array.isArray(cur)) cur = (cur as Record<string, unknown>)[k];
    else cur = undefined;
  }
  return cur;
}

const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const str = (v: unknown): string | undefined => (typeof v === 'string' && v !== '' ? v : undefined);

interface RawRun {
  text: string;
  browseId?: string;
}

function rawRuns(text: unknown): RawRun[] {
  return list(field(text, 'runs')).flatMap((r) => {
    const t = field(r, 'text');
    if (typeof t !== 'string') return [];
    return [{ text: t, browseId: str(field(r, 'navigationEndpoint', 'browseEndpoint', 'browseId')) }];
  });
}

const rawText = (text: unknown): string =>
  rawRuns(text)
    .map((r) => r.text)
    .join('');

function rawThumb(thumbnailRenderer: unknown): string | undefined {
  const raw = list(field(thumbnailRenderer, 'musicThumbnailRenderer', 'thumbnail', 'thumbnails'));
  const thumbs = raw.flatMap((t): Thumb[] => {
    const url = str(field(t, 'url'));
    const width = field(t, 'width');
    return url ? [{ url, width: typeof width === 'number' ? width : undefined }] : [];
  });
  return largestThumb(thumbs);
}

function browseSections(data: unknown): unknown[] {
  const tab = field(data, 'contents', 'singleColumnBrowseResultsRenderer', 'tabs', 0, 'tabRenderer');
  return list(field(tab, 'content', 'sectionListRenderer', 'contents'));
}

/** Elementi di una sezione: carosello (contents) o griglia (items). */
function sectionItems(section: unknown): unknown[] {
  return [
    ...list(field(section, 'musicCarouselShelfRenderer', 'contents')),
    ...list(field(section, 'gridRenderer', 'items')),
  ];
}

function sectionHeader(section: unknown): string {
  return (
    rawText(field(section, 'musicCarouselShelfRenderer', 'header', 'musicCarouselShelfBasicHeaderRenderer', 'title')) ||
    rawText(field(section, 'gridRenderer', 'header', 'gridHeaderRenderer', 'title'))
  );
}

/** Destinazione (browseId e tipo di pagina) di un musicTwoRowItemRenderer. */
function twoRowTarget(r: unknown): { id?: string; pageType?: string } {
  const nav = field(r, 'navigationEndpoint', 'browseEndpoint');
  return {
    id: str(field(nav, 'browseId')),
    pageType: str(field(nav, 'browseEndpointContextSupportedConfigs', 'browseEndpointContextMusicConfig', 'pageType')),
  };
}

/** Playlist da un musicTwoRowItemRenderer; altri elementi (album, video) -> undefined. */
function rawPlaylist(item: unknown): RemotePlaylistSummary | undefined {
  const r = field(item, 'musicTwoRowItemRenderer');
  const { id, pageType } = twoRowTarget(r);
  if (!id || (pageType !== 'MUSIC_PAGE_TYPE_PLAYLIST' && !id.startsWith('VL'))) return undefined;
  return {
    id,
    title: rawText(field(r, 'title')),
    subtitle: playlistOwner(rawText(field(r, 'subtitle'))),
    artworkUrl: rawThumb(field(r, 'thumbnailRenderer')),
  };
}

/** Album da un musicTwoRowItemRenderer ("Album • Ultimo", "Single • Zeno Music", "EP • A, B & C"). */
function rawAlbum(item: unknown): AlbumSummary | undefined {
  const r = field(item, 'musicTwoRowItemRenderer');
  const { id, pageType } = twoRowTarget(r);
  if (!id || (pageType !== 'MUSIC_PAGE_TYPE_ALBUM' && !id.startsWith('MPRE'))) return undefined;
  const runs = rawRuns(field(r, 'subtitle'));
  const subtitle = runs.map((x) => x.text).join('');
  const kind = releaseKind(subtitle);
  const parts = subtitle.split(' • ').map((p) => p.trim());
  const year = parts.find((p) => /^(19|20)\d{2}$/.test(p));
  const linked = runs.filter((x) => x.browseId?.startsWith('UC'));
  // Senza link ai canali, l'artista e' il testo dopo il tipo.
  const plain = parts.slice(kind ? 1 : 0).find((p) => p !== '' && p !== year);
  return {
    id,
    title: rawText(field(r, 'title')),
    artists: linked.length > 0 ? linked.map((x) => x.text) : plain ? [plain] : [],
    artistId: linked[0]?.browseId,
    year,
    artworkUrl: rawThumb(field(r, 'thumbnailRenderer')),
    kind,
  };
}

/** Artista da un musicResponsiveListItemRenderer (carosello "Top artists"). */
function rawArtist(item: unknown): ArtistSummary | undefined {
  const r = field(item, 'musicResponsiveListItemRenderer');
  const id = str(field(r, 'navigationEndpoint', 'browseEndpoint', 'browseId'));
  if (!id?.startsWith('UC')) return undefined;
  return {
    id,
    name: rawText(field(r, 'flexColumns', 0, 'musicResponsiveListItemFlexColumnRenderer', 'text')),
    artworkUrl: rawThumb(field(r, 'thumbnail')),
  };
}

/** Pagina FEmusic_charts: playlist dei video in classifica ("Video charts") e artisti ("Top artists"). */
export function parseChartsResponse(data: unknown): Charts {
  const items = browseSections(data).flatMap(sectionItems);
  return { playlists: collect(items, rawPlaylist), topArtists: collect(items, rawArtist) };
}

/** Pagina FEmusic_new_releases_albums: griglia di album, singoli ed EP. */
export function parseNewReleasesResponse(data: unknown): AlbumSummary[] {
  return collect(browseSections(data).flatMap(sectionItems), rawAlbum);
}

/** Pagina FEmusic_moods_and_genres: griglie "Moods & moments" e "Genres" di pulsanti con i `params` della pagina. */
export function parseMoodCategoriesResponse(data: unknown): MoodCategory[] {
  return browseSections(data).flatMap((sec) => {
    const group: MoodCategory['group'] = /genre/i.test(sectionHeader(sec)) ? 'genre' : 'mood';
    return collect(sectionItems(sec), (it): MoodCategory | undefined => {
      const b = field(it, 'musicNavigationButtonRenderer');
      const title = rawText(field(b, 'buttonText'));
      const params = str(field(b, 'clickCommand', 'browseEndpoint', 'params'));
      return title && params ? { title, params, group } : undefined;
    });
  });
}

/** Pagina di un mood o genere: scaffali di playlist (gli scaffali di brani, video o album vengono saltati). */
export function parseMoodPlaylistsResponse(data: unknown): MoodShelf[] {
  return collect(browseSections(data), (sec) => {
    const playlists = collect(sectionItems(sec), rawPlaylist);
    return playlists.length > 0 ? { title: sectionHeader(sec), playlists } : undefined;
  });
}

/**
 * Pagina della discografia completa di un artista (browseId "MPAD" + id del canale, params del filtro: album oppure
 * singoli ed EP). Verificato il 2026-11-16: e' il link "More" dell'intestazione dei caroselli "Albums" e
 * "Singles & EPs", presente solo quando YouTube ha altre uscite da mostrare.
 */
export interface DiscographyRef {
  browseId: string;
  params?: string;
}

/** Riferimento opaco per ArtistDetail.albumsMore / singlesMore: "browseId|params" (il browseId non contiene "|"). */
export function encodeDiscographyRef(r: DiscographyRef): string {
  return r.params ? `${r.browseId}|${r.params}` : r.browseId;
}

export function decodeDiscographyRef(ref: string): DiscographyRef | undefined {
  const sep = ref.indexOf('|');
  const browseId = sep < 0 ? ref : ref.slice(0, sep);
  const params = sep < 0 ? '' : ref.slice(sep + 1);
  if (browseId === '') return undefined;
  return params ? { browseId, params } : { browseId };
}

/** Una pagina della discografia: le uscite e il token della pagina successiva (se c'e'). */
export interface DiscographyPage {
  releases: AlbumSummary[];
  continuation?: string;
}

/**
 * Prima pagina (gridRenderer di musicTwoRowItemRenderer, sottotitolo "Single • 2020") o continuazione
 * (continuationContents.gridContinuation, da 100 uscite in su) della discografia.
 */
export function parseDiscographyResponse(data: unknown): DiscographyPage {
  const grids = [
    ...browseSections(data).map((sec) => field(sec, 'gridRenderer')),
    field(data, 'continuationContents', 'gridContinuation'),
  ];
  const releases = collect(
    grids.flatMap((g) => list(field(g, 'items'))),
    rawAlbum,
  );
  const continuation = grids
    .map((g) => str(field(g, 'continuations', 0, 'nextContinuationData', 'continuation')))
    .find((c) => c !== undefined);
  return continuation ? { releases, continuation } : { releases };
}

/** Uscite massime lette da getDiscography (prima pagina + continuazioni). */
const MAX_DISCOGRAPHY = 200;
/** Pagine massime lette da getDiscography, compresa la prima. */
const MAX_DISCOGRAPHY_PAGES = 10;

/**
 * Uscite della prima pagina e delle continuazioni (`next`), senza ripetizioni. Si ferma senza continuazione, a 200
 * uscite, a 10 pagine o quando una pagina non aggiunge nessuna uscita nuova (continuazione che si ripete).
 */
export async function collectDiscography(
  first: DiscographyPage,
  next: (continuation: string) => Promise<DiscographyPage>,
): Promise<AlbumSummary[]> {
  const out: AlbumSummary[] = [];
  const seen = new Set<string>();
  /** Aggiunge le uscite nuove di una pagina; restituisce quante. */
  const add = (releases: AlbumSummary[]): number => {
    let added = 0;
    for (const r of releases) {
      if (out.length >= MAX_DISCOGRAPHY) break;
      if (seen.has(r.id)) continue;
      seen.add(r.id);
      out.push(r);
      added++;
    }
    return added;
  };
  let page = first;
  let added = add(page.releases);
  let pages = 1;
  while (page.continuation && added > 0 && out.length < MAX_DISCOGRAPHY && pages < MAX_DISCOGRAPHY_PAGES) {
    page = await next(page.continuation);
    pages++;
    added = add(page.releases);
  }
  return out;
}
/**
 * Tempo massimo della richiesta in piu' per le durate dei brani popolari: oltre, la pagina artista esce senza.
 * La pagina si mostra solo dopo questa richiesta: 2 s bastano (di solito meno di 1 s) e con la rete lenta non la
 * bloccano a lungo.
 */
const SHELF_PLAYLIST_TIMEOUT_MS = 2000;
/** Richieste contemporanee massime di getTrackDurations. */
const DURATION_CONCURRENCY = 3;
/** Ogni quanto si ricontrolla se gli stream in corso sono finiti (waitWhileBusy). */
const BUSY_POLL_MS = 250;
/** Con uno stream in corso una richiesta di durata aspetta al massimo questo tempo, poi parte comunque. */
const DURATION_YIELD_MAX_MS = 8000;

/** Attende finche' `busy()` e' vero, ricontrollando ogni `pollMs` (default 250, massimo 500 ms), al piu' `maxMs`. */
export async function waitWhileBusy(busy: () => boolean, opts: { maxMs: number; pollMs?: number }): Promise<void> {
  const poll = Math.min(opts.pollMs ?? BUSY_POLL_MS, 500);
  const end = Date.now() + opts.maxMs;
  while (busy()) {
    const left = end - Date.now();
    if (left <= 0) return;
    await new Promise<void>((resolve) => setTimeout(resolve, Math.min(poll, left)));
  }
}

/**
 * Durata di ciascun id (senza ripetizioni), al massimo `concurrency` richieste alla volta; prima di ogni richiesta si
 * attende `waitTurn` (es. la fine degli stream in corso). Nella mappa ogni id per cui `durationOf` risponde (0 =
 * YouTube non da' la durata); un id la cui richiesta lancia manca.
 */
export async function collectDurations(
  ids: readonly string[],
  durationOf: (id: string) => Promise<number>,
  concurrency = DURATION_CONCURRENCY,
  waitTurn?: () => Promise<void>,
): Promise<Map<string, number>> {
  const pending = [...new Set(ids)];
  const out = new Map<string, number>();
  const worker = async (): Promise<void> => {
    for (let id = pending.shift(); id !== undefined; id = pending.shift()) {
      if (waitTurn) await waitTurn();
      try {
        out.set(id, Math.max(0, await durationOf(id)));
      } catch {
        // richiesta fallita: l'id manca dalla mappa
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, pending.length) }, worker));
  return out;
}

/**
 * Vero se l'errore di getBasicInfo e' una risposta di YouTube senza durata (video non disponibile o non
 * riproducibile), falso se e' la richiesta a essere fallita (rete, blocco 403/429, tempo scaduto).
 */
export function answeredWithoutDuration(e: unknown): boolean {
  return classifyStreamError(e).reason === 'unplayable';
}

/**
 * Riferimento alla discografia completa dal carosello scelto per titolo: link "More" dell'intestazione (o del
 * titolo) verso una pagina "MPAD…". Senza link -> undefined.
 */
function carouselMore(sections: readonly ArtistSection[], titleRe: RegExp): string | undefined {
  const h = findCarousel(sections, titleRe)?.header;
  if (!(h instanceof YTNodes.MusicCarouselShelfBasicHeader)) return undefined;
  const payload: unknown = h.more_content?.endpoint?.payload ?? h.title.endpoint?.payload;
  const browseId = str(field(payload, 'browseId'));
  if (!browseId?.startsWith('MPAD')) return undefined;
  return encodeDiscographyRef({ browseId, params: str(field(payload, 'params')) });
}

function mapPart<T, U>(p: PromiseSettledResult<T>, f: (v: T) => U): PromiseSettledResult<U> {
  return p.status === 'fulfilled' ? { status: 'fulfilled', value: f(p.value) } : p;
}

/** Filtro di youtubei.js per ogni categoria della ricerca. */
const SEARCH_TYPE = { songs: 'song', albums: 'album', artists: 'artist', playlists: 'playlist' } as const;

/** Ricerche filtrate ricordate per searchMore (query × categoria): poche, in memoria. */
const MAX_SEARCH_CURSORS = 30;

/** Prima pagina di una ricerca filtrata o una sua continuazione: entrambe hanno has_continuation/getContinuation. */
type SearchCursor = YTMusic.Search | Awaited<ReturnType<YTMusic.Search['getContinuation']>>;

/** Elementi di una pagina di ricerca filtrata (prima pagina o continuazione) convertiti nella categoria. */
function searchItems<K extends SearchKind>(kind: K, nodes: readonly unknown[] | undefined): SearchItem<K>[] {
  const rows = (nodes ?? []).filter((n): n is YTNodes.MusicResponsiveListItem => n instanceof YTNodes.MusicResponsiveListItem);
  const items: (Track | AlbumSummary | ArtistSummary | RemotePlaylistSummary)[] =
    kind === 'songs'
      ? collect(rows, (it) => listItemToTrack(it))
      : kind === 'albums'
        ? collect(rows, (it) => albumToSummary(it))
        : kind === 'artists'
          ? collect(rows, artistToSummary)
          : collect(rows, playlistToSummary);
  return items as SearchItem<K>[];
}

export class YouTubeMusicSource implements MusicSource {
  /** Ultima pagina vista per `${kind}\u001f${query}`: searchMore ne chiede la continuazione. */
  private readonly cursors = new Map<string, SearchCursor>();
  /**
   * getStream in corso: le richieste di durata (stessa richiesta getBasicInfo, stesso client) aspettano che finiscano,
   * cosi' una raffica di durate (Mix, Scoperte, riparazione) non rallenta ne' fa bloccare la riproduzione.
   */
  private streamsInFlight = 0;

  private constructor(
    private readonly yt: Innertube,
    private readonly clients: YtClient[],
  ) {}

  private rememberCursor(query: string, kind: SearchKind, cursor: SearchCursor): void {
    const key = `${kind}\u001f${query}`;
    this.cursors.delete(key);
    this.cursors.set(key, cursor);
    if (this.cursors.size > MAX_SEARCH_CURSORS) this.cursors.delete(this.cursors.keys().next().value as string);
  }

  private async filteredSearch(query: string, kind: SearchKind): Promise<YTMusic.Search> {
    const res = await this.yt.music.search(query, { type: SEARCH_TYPE[kind] });
    this.rememberCursor(query, kind, res);
    return res;
  }

  static async create(opts: YouTubeMusicSourceOptions = {}): Promise<YouTubeMusicSource> {
    // Un evaluate esplicito sostituisce sempre quello installato; senza evaluate si installa il default solo se
    // nessuna create() precedente ne ha installato uno.
    if (opts.evaluate || !installedByUs) {
      const evaluate = opts.evaluate ?? defaultEvaluate;
      Platform.shim.eval = async (data, env) => {
        const code = `${data.output}\nreturn process(env.n, env.sp, env.sig);`;
        return (await evaluate(code, env)) as never;
      };
      installedByUs = true;
    }
    // location IT = catalogo italiano. La lingua resta quella predefinita (inglese): youtubei.js riconosce alcune
    // sezioni dal titolo in inglese (es. Search.songs cerca lo scaffale 'Songs'); con lang 'it' la ricerca e' vuota.
    const yt = await Innertube.create({ location: 'IT' });
    return new YouTubeMusicSource(yt, opts.clients ?? DEFAULT_CLIENTS);
  }

  async searchSongs(query: string, limit = 20): Promise<Track[]> {
    const res = await this.yt.music.search(query, { type: 'song' });
    return collect(res.songs?.contents, (it) => listItemToTrack(it), limit);
  }

  /**
   * Ricerca completa. La ricerca senza filtro (verificata su 18.3.0) restituisce una lista piatta e mista in cui
   * l'artista migliore e' solo nella card in cima: quattro ricerche filtrate in parallelo danno liste ordinate per
   * pertinenza.
   */
  async search(query: string): Promise<SearchResults> {
    const [songs, albums, artists, playlists] = await Promise.allSettled([
      this.filteredSearch(query, 'songs'),
      this.filteredSearch(query, 'albums'),
      this.filteredSearch(query, 'artists'),
      this.filteredSearch(query, 'playlists'),
    ]);
    // Una sotto-ricerca fallita non azzera le altre; se falliscono tutte si rilancia il primo errore.
    return combineSearchParts(
      mapPart(songs, (r) => collect(r.songs?.contents, (it) => listItemToTrack(it))),
      mapPart(albums, (r) => collect(r.albums?.contents, (it) => albumToSummary(it))),
      mapPart(artists, (r) => collect(r.artists?.contents, artistToSummary)),
      mapPart(playlists, (r) => collect(r.playlists?.contents, playlistToSummary)),
    );
  }

  /**
   * Pagina successiva di una categoria: continuazione dell'ultima pagina ricordata da search()/searchMore().
   * Senza pagina ricordata si rifa' la ricerca filtrata (pagina 1, scartata) e si continua da li'.
   */
  async searchMore<K extends SearchKind>(query: string, kind: K): Promise<SearchPage<K>> {
    const key = `${kind}\u001f${query}`;
    const cursor = this.cursors.get(key) ?? (await this.filteredSearch(query, kind));
    // Nella prima pagina filtrata youtubei.js prende la continuazione dallo scaffale dei risultati.
    if (!cursor.has_continuation) return { items: [], hasMore: false };
    const next = await cursor.getContinuation();
    this.rememberCursor(query, kind, next);
    return { items: searchItems(kind, next.contents?.contents), hasMore: next.has_continuation };
  }

  async searchArtists(query: string): Promise<ArtistSummary[]> {
    const res = await this.filteredSearch(query, 'artists');
    return collect(res.artists?.contents, artistToSummary);
  }

  async getAlbum(albumId: string): Promise<AlbumDetail> {
    const page = await this.yt.music.getAlbum(albumId);
    const h = page.header;
    let title = '';
    let credit: ArtistRef | undefined;
    let year: string | undefined;
    let artworkUrl: string | undefined;
    if (h instanceof YTNodes.MusicResponsiveHeader) {
      title = h.title.toString();
      credit = textArtist(h.strapline_text_one);
      year = h.subtitle.toString().match(/\b(?:19|20)\d{2}\b/)?.[0];
      artworkUrl = largestThumb(h.thumbnail?.contents);
    } else if (h instanceof YTNodes.MusicDetailHeader) {
      title = h.title.toString();
      credit = h.author;
      year = h.year;
      artworkUrl = largestThumb(h.thumbnails);
    }
    // I brani della pagina album non hanno artista, copertina, album: si ereditano dall'intestazione.
    const fallback: Partial<Track> = {
      album: title,
      albumId,
      artists: credit ? [credit.name] : [],
      artistId: credit?.channel_id,
      artworkUrl,
    };
    return {
      id: albumId,
      title,
      artists: fallback.artists ?? [],
      artistId: credit?.channel_id,
      year,
      artworkUrl,
      tracks: collect(page.contents, (it) => listItemToTrack(it, fallback)),
    };
  }

  /**
   * Pagina artista. I brani popolari dello scaffale non hanno durata: si prende dalla playlist collegata allo
   * scaffale (una richiesta in piu', saltata con `topTrackDurations: false`); se non riesce o e' saltata,
   * durationSec resta 0, che qui significa "sconosciuta" (vedi Track.durationSec). Sezioni albums/singles/simili
   * assenti -> liste vuote; albumsMore/singlesMore solo se YouTube offre la discografia completa.
   */
  async getArtist(artistId: string, opts: ArtistOptions = {}): Promise<ArtistDetail> {
    const page = await this.yt.music.getArtist(artistId);
    const h = page.header;
    let artworkUrl: string | undefined;
    if (h instanceof YTNodes.MusicImmersiveHeader) artworkUrl = largestThumb(h.thumbnail?.contents);
    else if (h instanceof YTNodes.MusicVisualHeader) artworkUrl = largestThumb(h.thumbnail);
    const topShelf = page.sections.find((s): s is YTNodes.MusicShelf => s instanceof YTNodes.MusicShelf);
    const shelfTracks = collect(topShelf?.contents, (it) => listItemToTrack(it, { artistId }));
    const durations =
      opts.topTrackDurations === false ? new Map<string, number>() : await this.shelfDurations(topShelf, shelfTracks);
    const topTracks = shelfTracks.map((t) =>
      t.durationSec > 0 || !durations.has(t.id) ? t : { ...t, durationSec: durations.get(t.id) ?? 0 },
    );
    const singlesRe = /single|singol|\bep\b/i;
    const albumsMore = carouselMore(page.sections, /^albums?$/i);
    const singlesMore = carouselMore(page.sections, singlesRe);
    return {
      id: artistId,
      name: h?.title?.toString() ?? '',
      artworkUrl,
      topTracks,
      albums: carouselAlbums(page.sections, /^albums?$/i, 'album'),
      singles: carouselAlbums(page.sections, singlesRe, 'single'),
      similar: carouselArtists(page.sections, /^fans might also like$/i),
      ...(albumsMore ? { albumsMore } : {}),
      ...(singlesMore ? { singlesMore } : {}),
    };
  }

  /**
   * Durate dei brani popolari dalla playlist dello scaffale ("Top songs" -> "VLOLAK…", verificato il 2026-11-16: la
   * prima pagina contiene i brani dello scaffale con la durata). Mappa vuota se non serve, se lo scaffale non ha la
   * playlist o se la richiesta fallisce o tarda: la pagina artista non fallisce mai per questo.
   */
  private async shelfDurations(shelf: YTNodes.MusicShelf | undefined, tracks: Track[]): Promise<Map<string, number>> {
    const out = new Map<string, number>();
    const browseId = str(field(shelf?.endpoint?.payload, 'browseId'));
    if (!browseId?.startsWith('VL') || !tracks.some((t) => t.durationSec === 0)) return out;
    try {
      const playlist = await withTimeout(this.yt.music.getPlaylist(browseId), SHELF_PLAYLIST_TIMEOUT_MS);
      for (const it of playlist.contents ?? []) {
        const sec = it instanceof YTNodes.MusicResponsiveListItem ? it.duration?.seconds : undefined;
        if (it instanceof YTNodes.MusicResponsiveListItem && it.id && sec) out.set(it.id, sec);
      }
    } catch {
      // durate sconosciute, come senza la playlist
    }
    return out;
  }

  /**
   * Discografia completa (riferimento da albumsMore/singlesMore): prima pagina e continuazioni (collectDiscography).
   * Le continuazioni vanno chieste con la stessa sessione della prima pagina.
   */
  async getDiscography(ref: string): Promise<AlbumSummary[]> {
    const target = decodeDiscographyRef(ref);
    if (!target) throw new Error('Riferimento alla discografia non valido');
    const first = parseDiscographyResponse(
      await this.browse(target.browseId, target.params ? { params: target.params } : {}),
    );
    return collectDiscography(first, async (continuation) => {
      const res = await this.yt.actions.execute('/browse', { continuation, client: 'YTMUSIC' });
      return parseDiscographyResponse(res.data);
    });
  }

  /**
   * Durate dei brani, con la richiesta piu' leggera che la da' (verificato il 2026-11-16: getBasicInfo col primo
   * client degli stream, VISIONOS, ~120 ms; basic_info.duration in secondi). Al massimo 3 richieste alla volta.
   * Un video non disponibile ("This video is unavailable") vale 0: YouTube ha risposto senza durata. Le richieste
   * fallite (rete, blocco, tempo scaduto) mancano dalla mappa. Con uno stream in corso ogni richiesta aspetta che
   * finisca (al massimo 8 s): la riproduzione ha la precedenza.
   */
  async getTrackDurations(ids: string[]): Promise<Map<string, number>> {
    const client = this.clients[0] ?? 'VISIONOS';
    return collectDurations(
      ids,
      async (id) => {
        try {
          const info = await withTimeout(this.yt.getBasicInfo(id, { client }), CLIENT_ATTEMPT_TIMEOUT_MS);
          return info.basic_info.duration ?? 0;
        } catch (e) {
          if (answeredWithoutDuration(e)) return 0;
          throw e;
        }
      },
      DURATION_CONCURRENCY,
      () => waitWhileBusy(() => this.streamsInFlight > 0, { maxMs: DURATION_YIELD_MAX_MS }),
    );
  }

  /**
   * Brani di una playlist (youtubei.js aggiunge da solo il prefisso "VL"), seguendo le continuazioni fino a `limit`.
   * I brani senza artista riconoscibile vengono scartati.
   */
  async getPlaylist(id: string, limit = 100): Promise<RemotePlaylistDetail> {
    let page = await this.yt.music.getPlaylist(id);
    const h = page.header;
    let title = '';
    let subtitle: string | undefined;
    let artworkUrl: string | undefined;
    if (h instanceof YTNodes.MusicResponsiveHeader) {
      title = h.title.toString();
      subtitle = playlistOwner(h.strapline_text_one?.toString());
      artworkUrl = largestThumb(h.thumbnail?.contents);
    } else if (h instanceof YTNodes.MusicDetailHeader) {
      title = h.title.toString();
      subtitle = h.author?.name;
      artworkUrl = largestThumb(h.thumbnails);
    }
    const tracks: Track[] = [];
    /** Aggiunge i brani di una pagina; restituisce quante righe aveva (0 = pagina vuota: ci si ferma). */
    const add = (items: readonly unknown[] | undefined): number => {
      const rows = (items ?? []).filter(
        (n): n is YTNodes.MusicResponsiveListItem => n instanceof YTNodes.MusicResponsiveListItem,
      );
      for (const it of rows) {
        if (tracks.length >= limit) break;
        const t = playlistItemToTrack(it);
        if (t) tracks.push(t);
      }
      return rows.length;
    };
    let rows = add(page.contents);
    while (rows > 0 && tracks.length < limit && page.has_continuation) {
      page = await page.getContinuation();
      rows = add(page.contents);
    }
    return { id, title, subtitle, artworkUrl, tracks };
  }

  /** Risposta grezza di /browse con il client YTMUSIC (pagine senza parser in youtubei.js). */
  private async browse(
    browseId: string,
    opts: { params?: string; formData?: { selectedValues: string[] } } = {},
  ): Promise<unknown> {
    const res = await this.yt.actions.execute('/browse', { browseId, ...opts, client: 'YTMUSIC' });
    return res.data;
  }

  /** Il paese va nel formData della richiesta, come il selettore "Select a country" del sito ('ZZ' = Global). */
  async getCharts(country: 'IT' | 'ZZ'): Promise<Charts> {
    return parseChartsResponse(await this.browse('FEmusic_charts', { formData: { selectedValues: [country] } }));
  }

  async getMoodCategories(): Promise<MoodCategory[]> {
    return parseMoodCategoriesResponse(await this.browse('FEmusic_moods_and_genres'));
  }

  async getMoodPlaylists(params: string): Promise<MoodShelf[]> {
    return parseMoodPlaylistsResponse(await this.browse('FEmusic_moods_and_genres_category', { params }));
  }

  async getNewReleases(): Promise<AlbumSummary[]> {
    return parseNewReleasesResponse(await this.browse('FEmusic_new_releases_albums'));
  }

  async getStream(trackId: string): Promise<StreamInfo> {
    this.streamsInFlight++;
    try {
      return await this.streamWithFallback(trackId);
    } finally {
      this.streamsInFlight--;
    }
  }

  /** Prova i client nell'ordine: vince il primo che da' uno stream; se nessuno ci riesce, StreamUnavailableError. */
  private async streamWithFallback(trackId: string): Promise<StreamInfo> {
    const attempts: StreamAttempt[] = [];
    for (const client of this.clients) {
      const controller = new AbortController();
      try {
        return await withTimeout(this.tryClient(trackId, client, controller.signal), CLIENT_ATTEMPT_TIMEOUT_MS, () =>
          controller.abort(),
        );
      } catch (e) {
        controller.abort();
        attempts.push({ client, ...classifyStreamError(e) });
      }
    }
    const lastStatus = [...attempts].reverse().find((x) => x.status !== undefined)?.status;
    throw new StreamUnavailableError(
      'Nessun client ha fornito uno stream (' + (formatAttempts(attempts) || 'nessun client provato') + ')',
      { reason: aggregateStreamFailure(attempts), attempts, status: lastStatus },
    );
  }

  /** Un tentativo con un solo client: restituisce lo stream oppure lancia (AttemptFailure se gia' classificato). */
  private async tryClient(trackId: string, client: YtClient, signal: AbortSignal): Promise<StreamInfo> {
    const info = await this.yt.getBasicInfo(trackId, { client });
    const playability = info.playability_status;
    if (playability && playability.status !== 'OK') {
      throw new AttemptFailure('unplayable', playability.status + (playability.reason ? ': ' + playability.reason : ''));
    }
    const adaptive = info.streaming_data?.adaptive_formats ?? [];
    const audio = adaptive.filter((f) => f.has_audio && !f.has_video && f.mime_type.startsWith('audio/mp4'));
    // Scelta sui metadati, poi si decifra solo il formato scelto.
    const raws: RawFormat[] = audio.map((f) => ({
      itag: f.itag,
      mimeType: f.mime_type,
      bitrate: f.bitrate,
      url: f.url || undefined,
      ciphered: !!(f.signature_cipher || f.cipher),
      contentLength: f.content_length,
      hasVideo: f.has_video,
      hasAudio: f.has_audio,
    }));
    const picked = pickAudioFormat(raws);
    const url = await audio[raws.indexOf(picked)].decipher(this.yt.session.player);
    if (!url) throw new AttemptFailure('unplayable', 'URL vuoto dopo la decifratura (itag ' + picked.itag + ')');
    // Gli stream di IOS/YTMUSIC muoiono con 403 dopo 1 MiB: se il file e' piu' grande, la probe va oltre quel confine.
    const range =
      picked.contentLength !== undefined && picked.contentLength > ONE_MIB + 1 ? `bytes=${ONE_MIB}-${ONE_MIB + 1}` : 'bytes=0-1';
    const probe = await fetch(url, { headers: { Range: range }, signal });
    await probe.body?.cancel();
    if (probe.status !== 200 && probe.status !== 206) {
      throw new AttemptFailure(classifyProbeStatus(probe.status), 'HTTP ' + probe.status, probe.status);
    }
    return {
      url,
      mimeType: picked.mimeType,
      bitrate: picked.bitrate,
      itag: picked.itag,
      expiresAt: parseExpiry(url),
      contentLength: picked.contentLength,
    };
  }

  async getRadio(seedTrackId: string, limit = 25): Promise<Track[]> {
    const panel = await this.yt.music.getUpNext(seedTrackId, true);
    const tracks: Track[] = [];
    for (const n of panel.contents) {
      // PlaylistPanelVideoWrapper contiene il video in `primary`; AutomixPreviewVideo viene ignorato.
      const v = n instanceof YTNodes.PlaylistPanelVideoWrapper ? n.primary : n;
      if (!(v instanceof YTNodes.PlaylistPanelVideo)) continue;
      const t = panelVideoToTrack(v);
      if (t) tracks.push(t);
    }
    if (tracks[0]?.id === seedTrackId) tracks.shift();
    return tracks.slice(0, limit);
  }
}
