/*
 * Bridge between Swift (JavaScriptCore) and Spotifrog's YouTubeMusicSource (vendored in ./sf).
 * Swift calls yt.init(optionsJSON, cb) once, then yt.call(method, argsJSON, cb); cb(errorJSON | null, resultJSON | null).
 * Only the methods listed in METHODS can be called. Map → plain object, Date → ISO string.
 */
import './polyfills';
import { YouTubeMusicSource } from './sf/youtube';

type Callback = (error: string | null, result: string | null) => void;

const METHODS = [
  'searchSongs', 'search', 'searchMore', 'searchArtists', 'getAlbum', 'getArtist', 'getDiscography', 'getTrackDurations',
  'getPlaylist', 'getCharts', 'getMoodCategories', 'getMoodPlaylists', 'getNewReleases', 'getStream', 'getRadio',
] as const;
const ALLOWED = new Set<string>(METHODS);

let source: Record<string, (...args: unknown[]) => Promise<unknown>> | null = null;

const encode = (v: unknown): string =>
  JSON.stringify(v ?? null, (_k, x) => (x instanceof Map ? Object.fromEntries(x) : x));

const fail = (cb: Callback, e: unknown) => {
  const err: Record<string, string> = e instanceof Error ? { name: e.name, message: e.message } : { name: 'Error', message: String(e) };
  // StreamUnavailableError.reason (network, timeout, blocked, unplayable…): the Swift downloader classifies on it (SF queue.ts)
  const reason = (e as { reason?: unknown } | null)?.reason;
  if (typeof reason === 'string') err.reason = reason;
  cb(JSON.stringify(err), null);
};

function evaluate(code: string, env: Record<string, unknown>): unknown {
  // eslint-disable-next-line no-new-func
  return new Function('env', code)(env);
}

const yt = {
  init(optionsJSON: string, cb: Callback): void {
    const opts = JSON.parse(optionsJSON || '{}') as { clients?: string[] };
    YouTubeMusicSource.create({ clients: opts.clients as never, evaluate })
      .then((s) => {
        source = s as unknown as typeof source;
        cb(null, 'true');
      })
      .catch((e) => fail(cb, e));
  },
  call(method: string, argsJSON: string, cb: Callback): void {
    if (!source) return fail(cb, new Error('youtube source not initialised'));
    if (!ALLOWED.has(method) || typeof source[method] !== 'function') return fail(cb, new Error(`unknown method ${method}`));
    let args: unknown[];
    try {
      args = JSON.parse(argsJSON || '[]') as unknown[];
      if (!Array.isArray(args)) throw new Error('args must be a JSON array');
    } catch (e) {
      return fail(cb, e);
    }
    source[method](...args).then((r) => cb(null, encode(r))).catch((e) => fail(cb, e));
  },
};

(globalThis as unknown as { yt: typeof yt }).yt = yt;
