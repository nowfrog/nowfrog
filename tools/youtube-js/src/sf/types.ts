// Vendored verbatim from spotifrog src/core/music/types.ts @ a12c6b2 — do not edit here; re-copy from Spotifrog.
export interface Track {
  id: string;
  title: string;
  artists: string[];
  album?: string;
  /** 0 significa "sconosciuta" (es. brani popolari di un artista): non va trattato come lunghezza reale. */
  durationSec: number;
  artworkUrl?: string;
  albumId?: string;
  artistId?: string;
}

/** Tipo di uscita, dal sottotitolo di YouTube Music ("Album • …", "Single • 2026", "EP • …"). */
export type ReleaseKind = 'album' | 'single' | 'ep';

export interface AlbumSummary {
  id: string;
  title: string;
  artists: string[];
  artistId?: string;
  year?: string;
  artworkUrl?: string;
  kind?: ReleaseKind;
}

export interface ArtistSummary {
  id: string;
  name: string;
  artworkUrl?: string;
}

/** Playlist di YouTube Music (di un utente, editoriale o di classifica). `id` come lo da' YouTube (di solito "VL…"). */
export interface RemotePlaylistSummary {
  id: string;
  title: string;
  /** Proprietario della playlist (es. "YouTube Music", "YouTube Charts", un canale). */
  subtitle?: string;
  artworkUrl?: string;
}

export interface RemotePlaylistDetail extends RemotePlaylistSummary {
  tracks: Track[];
}

export interface SearchResults {
  songs: Track[];
  albums: AlbumSummary[];
  artists: ArtistSummary[];
  playlists: RemotePlaylistSummary[];
}

/** Categoria di una ricerca filtrata, con il tipo dei suoi elementi. */
export type SearchKind = keyof SearchResults;
export type SearchItem<K extends SearchKind> = SearchResults[K][number];

/** Pagina successiva di una categoria: elementi nuovi (possono ripetere id gia' visti) e se ce ne sono altri. */
export interface SearchPage<K extends SearchKind> {
  items: SearchItem<K>[];
  hasMore: boolean;
}

export interface AlbumDetail extends AlbumSummary {
  tracks: Track[];
}

export interface ArtistDetail extends ArtistSummary {
  topTracks: Track[];
  albums: AlbumSummary[];
  singles: AlbumSummary[];
  /** Sezione "Fans might also like"; assente -> lista vuota. */
  similar: ArtistSummary[];
  /**
   * Riferimento opaco alla discografia completa (getDiscography) degli album / dei singoli ed EP: presente solo se
   * YouTube offre il link "More" nell'intestazione del carosello.
   */
  albumsMore?: string;
  singlesMore?: string;
}

/**
 * Classifiche di un paese: playlist dei video piu' visti e artisti piu' ascoltati (YouTube Music non ha una
 * classifica dei soli brani).
 */
export interface Charts {
  playlists: RemotePlaylistSummary[];
  topArtists: ArtistSummary[];
}

/** Mood o genere della pagina "Moods & genres"; `params` apre la sua pagina (getMoodPlaylists). Titolo in inglese. */
export interface MoodCategory {
  title: string;
  params: string;
  group: 'mood' | 'genre';
}

/** Scaffale di playlist nella pagina di un mood o genere. */
export interface MoodShelf {
  title: string;
  playlists: RemotePlaylistSummary[];
}

/** Opzioni di MusicSource.getArtist. */
export interface ArtistOptions {
  /**
   * Durate dei brani popolari (default true): costano una richiesta in piu' (la playlist dello scaffale). La scoperta
   * le salta e riempie solo le durate dei brani che sceglie.
   */
  topTrackDurations?: boolean;
}

export interface StreamInfo {
  url: string;
  mimeType: string;
  bitrate: number;
  itag: number;
  expiresAt: Date;
  contentLength?: number;
}

export interface MusicSource {
  searchSongs(query: string, limit?: number): Promise<Track[]>;
  getStream(trackId: string): Promise<StreamInfo>;
  getRadio(seedTrackId: string, limit?: number): Promise<Track[]>;
  search(query: string): Promise<SearchResults>;
  /**
   * Pagina successiva di una categoria della ricerca `query` (gia' normalizzata). La prima chiamata dopo search()
   * restituisce la pagina 2, le successive le pagine seguenti; `hasMore: false` quando non ce ne sono altre.
   * Se la sorgente non ricorda piu' la ricerca (es. dopo un riavvio) la rifa' e restituisce comunque la pagina 2.
   */
  searchMore<K extends SearchKind>(query: string, kind: K): Promise<SearchPage<K>>;
  /** Solo artisti (una ricerca filtrata, la prima pagina): per la scelta degli artisti del primo avvio. */
  searchArtists(query: string): Promise<ArtistSummary[]>;
  getAlbum(albumId: string): Promise<AlbumDetail>;
  getArtist(artistId: string, opts?: ArtistOptions): Promise<ArtistDetail>;
  /** Brani di una playlist (id con o senza prefisso "VL"), seguendo le continuazioni fino a `limit` (default 100). */
  getPlaylist(id: string, limit?: number): Promise<RemotePlaylistDetail>;
  /** Classifiche dell'Italia ('IT') o mondiali ('ZZ'). */
  getCharts(country: 'IT' | 'ZZ'): Promise<Charts>;
  getMoodCategories(): Promise<MoodCategory[]>;
  getMoodPlaylists(params: string): Promise<MoodShelf[]>;
  /** Nuove uscite (album, singoli, EP) di YouTube Music. */
  getNewReleases(): Promise<AlbumSummary[]>;
  /** Discografia completa (album, oppure singoli ed EP) da ArtistDetail.albumsMore / singlesMore, fino a 200 uscite. */
  getDiscography(ref: string): Promise<AlbumSummary[]>;
  /**
   * Durate in secondi dei brani indicati. Nella mappa ogni brano per cui YouTube ha risposto (0 = YouTube non da' la
   * durata, es. video non disponibile); i brani la cui richiesta e' fallita (rete, blocco, tempo scaduto) mancano.
   */
  getTrackDurations(ids: string[]): Promise<Map<string, number>>;
}

export class NoAudioFormatError extends Error {
  constructor(message = 'Nessun formato audio riproducibile disponibile') {
    super(message);
    this.name = 'NoAudioFormatError';
  }
}

/**
 * Perche' uno stream non e' disponibile:
 * - network: la rete non risponde (DNS, connessione, 5xx);
 * - timeout: il tentativo ha superato il tempo massimo;
 * - unplayable: il video non e' riproducibile (playability_status non OK, nessun formato audio, decifratura fallita);
 * - blocked: YouTube rifiuta le richieste (HTTP 403/429).
 */
export type StreamFailureReason = 'network' | 'unplayable' | 'blocked' | 'timeout';

/** Esito di un tentativo fallito con un client InnerTube. */
export interface StreamAttempt {
  client: string;
  reason: StreamFailureReason;
  status?: number;
  message: string;
}

export class StreamUnavailableError extends Error {
  /** Motivo complessivo, ricavato dai tentativi (vedi aggregateStreamFailure). */
  public readonly reason: StreamFailureReason;
  /** Un elemento per client provato, nell'ordine dei tentativi. */
  public readonly attempts: StreamAttempt[];
  /** Ultimo status HTTP visto tra i tentativi (compatibilita'). */
  public readonly status?: number;

  constructor(message: string, opts: { reason: StreamFailureReason; attempts: StreamAttempt[]; status?: number }) {
    super(message);
    this.name = 'StreamUnavailableError';
    this.reason = opts.reason;
    this.attempts = opts.attempts;
    this.status = opts.status;
  }
}
