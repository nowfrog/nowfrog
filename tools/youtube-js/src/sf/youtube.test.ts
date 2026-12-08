import { afterEach, describe, expect, it, vi } from 'vitest';
import { AttemptTimeoutError } from './streamErrors';
import type { AlbumSummary } from './types';
import {
  answeredWithoutDuration,
  collectDiscography,
  collectDurations,
  decodeDiscographyRef,
  encodeDiscographyRef,
  parseChartsResponse,
  parseDiscographyResponse,
  parseMoodCategoriesResponse,
  parseMoodPlaylistsResponse,
  parseNewReleasesResponse,
  releaseKind,
  waitWhileBusy,
} from './youtube';

// Frammenti ridotti delle risposte /browse di YouTube Music (forme verificate dal PC il 2026-11-15).

const runs = (...texts: (string | [string, string])[]) => ({
  runs: texts.map((t) =>
    typeof t === 'string' ? { text: t } : { text: t[0], navigationEndpoint: { browseEndpoint: { browseId: t[1] } } },
  ),
});
const thumbs = (...sizes: number[]) => ({
  musicThumbnailRenderer: {
    thumbnail: { thumbnails: sizes.map((w) => ({ url: `https://img/${w}`, width: w, height: w })) },
  },
});
const page = (contents: unknown[]) => ({
  contents: {
    singleColumnBrowseResultsRenderer: {
      tabs: [{ tabRenderer: { content: { sectionListRenderer: { contents } } } }],
    },
  },
});
const carousel = (title: string, contents: unknown[]) => ({
  musicCarouselShelfRenderer: {
    header: { musicCarouselShelfBasicHeaderRenderer: { title: runs(title) } },
    contents,
  },
});
const twoRow = (title: string, browseId: string, pageType: string, subtitle: ReturnType<typeof runs>) => ({
  musicTwoRowItemRenderer: {
    thumbnailRenderer: thumbs(192, 576),
    title: runs(title),
    subtitle,
    navigationEndpoint: {
      browseEndpoint: {
        browseId,
        browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType } },
      },
    },
  },
});
const playlistItem = (title: string, id: string, ...sub: (string | [string, string])[]) =>
  twoRow(title, id, 'MUSIC_PAGE_TYPE_PLAYLIST', runs(...sub));

describe('releaseKind', () => {
  it('riconosce album, singolo ed EP dal sottotitolo', () => {
    expect(releaseKind('Album • Ultimo')).toBe('album');
    expect(releaseKind('Single • 2026')).toBe('single');
    expect(releaseKind('EP • Zavyre')).toBe('ep');
    expect(releaseKind('2025')).toBeUndefined();
    expect(releaseKind(undefined)).toBeUndefined();
  });
});

describe('parseChartsResponse', () => {
  it('legge le playlist di classifica e gli artisti piu ascoltati', () => {
    const data = page([
      { musicShelfRenderer: { contents: [] } },
      carousel('Video charts', [
        playlistItem('Trending 20 Italy', 'VLOLAK5uy_x', 'Chart', ' • ', ['YouTube Charts', 'FEmusic_charts']),
        playlistItem('Top 100 Music Videos Italy', 'VLPL4fGSI1', 'Chart', ' • ', 'YouTube Charts'),
      ]),
      carousel('Top artists', [
        {
          musicResponsiveListItemRenderer: {
            thumbnail: thumbs(60, 120),
            flexColumns: [
              { musicResponsiveListItemFlexColumnRenderer: { text: runs('Geolier') } },
              { musicResponsiveListItemFlexColumnRenderer: { text: runs('1.35M subscribers') } },
            ],
            navigationEndpoint: { browseEndpoint: { browseId: 'UCcVStX6y07F8' } },
          },
        },
      ]),
    ]);
    expect(parseChartsResponse(data)).toEqual({
      playlists: [
        { id: 'VLOLAK5uy_x', title: 'Trending 20 Italy', subtitle: 'YouTube Charts', artworkUrl: 'https://img/576' },
        { id: 'VLPL4fGSI1', title: 'Top 100 Music Videos Italy', subtitle: 'YouTube Charts', artworkUrl: 'https://img/576' },
      ],
      topArtists: [{ id: 'UCcVStX6y07F8', name: 'Geolier', artworkUrl: 'https://img/120' }],
    });
  });

  it('risposta inattesa: liste vuote', () => {
    expect(parseChartsResponse({})).toEqual({ playlists: [], topArtists: [] });
    expect(parseChartsResponse(null)).toEqual({ playlists: [], topArtists: [] });
  });
});

describe('parseNewReleasesResponse', () => {
  it('legge album, tipo e artisti dalla griglia', () => {
    const data = page([
      {
        gridRenderer: {
          items: [
            twoRow('Altrove', 'MPREb_1', 'MUSIC_PAGE_TYPE_ALBUM', runs('Album', ' • ', ['Ultimo', 'UCv-Fu'])),
            twoRow('Neve', 'MPREb_2', 'MUSIC_PAGE_TYPE_ALBUM', runs('Single', ' • ', 'Zeno Music')),
            twoRow(
              'Insieme',
              'MPREb_3',
              'MUSIC_PAGE_TYPE_ALBUM',
              runs('EP', ' • ', ['CH-SAONY', 'UC1'], ', ', ['BuchZuch', 'UC2'], ' & ', ['ALONE', 'UC3']),
            ),
            playlistItem('Non un album', 'VLPL1', 'Playlist'),
          ],
        },
      },
    ]);
    expect(parseNewReleasesResponse(data)).toEqual([
      { id: 'MPREb_1', title: 'Altrove', artists: ['Ultimo'], artistId: 'UCv-Fu', kind: 'album', artworkUrl: 'https://img/576' },
      { id: 'MPREb_2', title: 'Neve', artists: ['Zeno Music'], kind: 'single', artworkUrl: 'https://img/576' },
      {
        id: 'MPREb_3',
        title: 'Insieme',
        artists: ['CH-SAONY', 'BuchZuch', 'ALONE'],
        artistId: 'UC1',
        kind: 'ep',
        artworkUrl: 'https://img/576',
      },
    ]);
  });
});

describe('parseMoodCategoriesResponse', () => {
  it('legge mood e generi con i loro params', () => {
    const button = (text: string, params: string) => ({
      musicNavigationButtonRenderer: {
        buttonText: runs(text),
        clickCommand: { browseEndpoint: { browseId: 'FEmusic_moods_and_genres_category', params } },
      },
    });
    const data = page([
      { gridRenderer: { header: { gridHeaderRenderer: { title: runs('Moods & moments') } }, items: [button('Chill', 'p1')] } },
      { gridRenderer: { header: { gridHeaderRenderer: { title: runs('Genres') } }, items: [button('Rock', 'p2')] } },
    ]);
    expect(parseMoodCategoriesResponse(data)).toEqual([
      { title: 'Chill', params: 'p1', group: 'mood' },
      { title: 'Rock', params: 'p2', group: 'genre' },
    ]);
  });
});

describe('parseMoodPlaylistsResponse', () => {
  it('tiene solo le playlist e salta gli scaffali senza playlist', () => {
    const data = page([
      carousel('Coffee shop blends', [
        playlistItem('Coffee Shop Blend', 'VLRDCLAK5uy_n', 'Playlist', ' • ', 'YouTube Music'),
        twoRow('Un album', 'MPREb_9', 'MUSIC_PAGE_TYPE_ALBUM', runs('Album', ' • ', 'X')),
      ]),
      carousel('Albums', [twoRow('Un album', 'MPREb_9', 'MUSIC_PAGE_TYPE_ALBUM', runs('Album', ' • ', 'X'))]),
    ]);
    expect(parseMoodPlaylistsResponse(data)).toEqual([
      {
        title: 'Coffee shop blends',
        playlists: [
          { id: 'VLRDCLAK5uy_n', title: 'Coffee Shop Blend', subtitle: 'YouTube Music', artworkUrl: 'https://img/576' },
        ],
      },
    ]);
  });
});

describe('parseDiscographyResponse', () => {
  const single = twoRow('Blue Jeans', 'MPREb_1', 'MUSIC_PAGE_TYPE_ALBUM', runs('Single', ' • ', '2020'));
  const ep = twoRow('Mainstream Demo - EP', 'MPREb_2', 'MUSIC_PAGE_TYPE_ALBUM', runs('EP', ' • ', '2017'));
  const album = twoRow('RELAX', 'MPREb_3', 'MUSIC_PAGE_TYPE_ALBUM', runs('Album', ' • ', '2023'));

  it('prima pagina: griglia di uscite con tipo e anno, piu la continuazione', () => {
    const data = page([
      { gridRenderer: { items: [single, ep, album], continuations: [{ nextContinuationData: { continuation: 'CT1' } }] } },
    ]);
    expect(parseDiscographyResponse(data)).toEqual({
      releases: [
        { id: 'MPREb_1', title: 'Blue Jeans', artists: [], year: '2020', kind: 'single', artworkUrl: 'https://img/576' },
        { id: 'MPREb_2', title: 'Mainstream Demo - EP', artists: [], year: '2017', kind: 'ep', artworkUrl: 'https://img/576' },
        { id: 'MPREb_3', title: 'RELAX', artists: [], year: '2023', kind: 'album', artworkUrl: 'https://img/576' },
      ],
      continuation: 'CT1',
    });
  });

  it('pagina di continuazione (gridContinuation), senza altre pagine', () => {
    const data = { continuationContents: { gridContinuation: { items: [single] } } };
    expect(parseDiscographyResponse(data)).toEqual({
      releases: [{ id: 'MPREb_1', title: 'Blue Jeans', artists: [], year: '2020', kind: 'single', artworkUrl: 'https://img/576' }],
    });
  });

  it('risposta inattesa: nessuna uscita', () => {
    expect(parseDiscographyResponse({})).toEqual({ releases: [] });
    expect(parseDiscographyResponse(null)).toEqual({ releases: [] });
  });
});

describe('riferimento alla discografia', () => {
  it('codifica e decodifica browseId e params', () => {
    const ref = encodeDiscographyRef({ browseId: 'MPADUCmUrlA_x25EXhvlsRHmC3bw', params: 'ggMIegYIAhoCAQI%3D' });
    expect(decodeDiscographyRef(ref)).toEqual({ browseId: 'MPADUCmUrlA_x25EXhvlsRHmC3bw', params: 'ggMIegYIAhoCAQI%3D' });
    expect(decodeDiscographyRef(decodeURIComponent(encodeURIComponent(ref)))?.browseId).toBe('MPADUCmUrlA_x25EXhvlsRHmC3bw');
  });

  it('senza params o con un riferimento non valido', () => {
    expect(decodeDiscographyRef(encodeDiscographyRef({ browseId: 'MPADUC1' }))).toEqual({ browseId: 'MPADUC1' });
    expect(decodeDiscographyRef('')).toBeUndefined();
  });
});

describe('collectDurations', () => {
  it('tiene le risposte (anche 0 = YouTube senza durata) e salta le richieste fallite', async () => {
    const known: Record<string, number> = { a: 180, b: 0, d: 240 };
    const out = await collectDurations(['a', 'b', 'c', 'd', 'a'], async (id) => {
      if (!(id in known)) throw new Error('fetch failed');
      return known[id];
    });
    expect(out).toEqual(
      new Map([
        ['a', 180],
        ['b', 0],
        ['d', 240],
      ]),
    );
  });

  it('al massimo 3 richieste in parallelo, una sola per id', async () => {
    let active = 0;
    let peak = 0;
    const calls: string[] = [];
    const out = await collectDurations(['a', 'b', 'c', 'd', 'e', 'f', 'a'], async (id) => {
      calls.push(id);
      active++;
      peak = Math.max(peak, active);
      await new Promise((r) => setTimeout(r, 5));
      active--;
      return 100;
    });
    expect(peak).toBe(3);
    expect(calls.sort()).toEqual(['a', 'b', 'c', 'd', 'e', 'f']);
    expect(out.size).toBe(6);
  });
});

describe('richieste di durata durante uno stream', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('waitWhileBusy: subito se libero; altrimenti controlla al massimo ogni 500 ms, fino a maxMs', async () => {
    vi.useFakeTimers();
    let busy = false;
    let checks = 0;
    const isBusy = () => {
      checks++;
      return busy;
    };
    await waitWhileBusy(isBusy, { maxMs: 8000 });
    expect(checks).toBe(1);

    busy = true;
    checks = 0;
    let done = false;
    void waitWhileBusy(isBusy, { maxMs: 8000 }).then(() => (done = true));
    await vi.advanceTimersByTimeAsync(2000);
    expect(done).toBe(false);
    expect(checks).toBeGreaterThanOrEqual(4); // almeno ogni 500 ms
    busy = false;
    await vi.advanceTimersByTimeAsync(500);
    expect(done).toBe(true);

    busy = true;
    done = false;
    void waitWhileBusy(isBusy, { maxMs: 3000 }).then(() => (done = true));
    await vi.advanceTimersByTimeAsync(2999);
    expect(done).toBe(false);
    await vi.advanceTimersByTimeAsync(1);
    expect(done).toBe(true);
  });

  it('collectDurations aspetta il proprio turno prima di ogni richiesta', async () => {
    let open: () => void = () => {};
    const gate = new Promise<void>((r) => (open = r));
    const calls: string[] = [];
    const p = collectDurations(
      ['a', 'b'],
      async (id) => {
        calls.push(id);
        return 100;
      },
      3,
      () => gate,
    );
    await new Promise((r) => setTimeout(r, 5));
    expect(calls).toEqual([]);
    open();
    expect((await p).size).toBe(2);
  });
});

describe('collectDiscography', () => {
  const rel = (id: string): AlbumSummary => ({ id, title: id, artists: [] });

  it('si ferma quando una pagina non aggiunge uscite nuove (continuazione che si ripete)', async () => {
    let calls = 0;
    const out = await collectDiscography({ releases: [rel('a'), rel('b')], continuation: 'C' }, async () => {
      calls++;
      return { releases: [rel('a'), rel('b')], continuation: 'C' };
    });
    expect(out.map((r) => r.id)).toEqual(['a', 'b']);
    expect(calls).toBe(1);
  });

  it('al massimo 10 pagine', async () => {
    let n = 0;
    const out = await collectDiscography({ releases: [rel('p0')], continuation: 'C' }, async () => {
      n++;
      return { releases: [rel(`p${n}`)], continuation: 'C' };
    });
    expect(n).toBe(9);
    expect(out).toHaveLength(10);
  });

  it('al massimo 200 uscite, senza ripetizioni, e si ferma senza continuazione', async () => {
    const page = (from: number, more: boolean) => ({
      releases: Array.from({ length: 100 }, (_, i) => rel(`r${from + i}`)),
      ...(more ? { continuation: 'C' } : {}),
    });
    let n = 0;
    const out = await collectDiscography(page(0, true), async () => page(++n * 90, true));
    expect(out).toHaveLength(200);
    expect(new Set(out.map((r) => r.id)).size).toBe(200);
    let calls = 0;
    const short = await collectDiscography(page(0, false), async () => {
      calls++;
      return page(100, false);
    });
    expect(short).toHaveLength(100);
    expect(calls).toBe(0);
  });
});

describe('answeredWithoutDuration', () => {
  it('video non disponibile: YouTube ha risposto, senza durata', () => {
    expect(answeredWithoutDuration(new Error('This video is unavailable'))).toBe(true);
  });

  it('rete, blocco o tempo scaduto: errore della richiesta', () => {
    expect(answeredWithoutDuration(new TypeError('fetch failed'))).toBe(false);
    expect(answeredWithoutDuration(new Error('Network request failed'))).toBe(false);
    expect(answeredWithoutDuration(new Error('Request to https://x failed with status code 429'))).toBe(false);
    expect(answeredWithoutDuration(new AttemptTimeoutError(8000))).toBe(false);
  });
});
