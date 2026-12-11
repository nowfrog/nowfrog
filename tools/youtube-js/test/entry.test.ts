import { beforeEach, describe, expect, it, vi } from 'vitest';

const calls: { method: string; args: unknown[] }[] = [];
vi.mock('../src/video', () => ({
  getVideo: vi.fn(async (yt: { tag: string }, id: string, _c: string[], maxHeight: number) => ({ id, tag: yt.tag, maxHeight })),
}));
vi.mock('../src/sf/youtube', () => ({
  YouTubeMusicSource: {
    create: vi.fn(async (opts: { clients?: string[] }) => ({
      clients: opts.clients,
      yt: { tag: 'session' },
      async searchSongs(q: string) { calls.push({ method: 'searchSongs', args: [q] }); return [{ id: 'fake0000001', title: q }]; },
      async getTrackDurations(ids: string[]) { return new Map(ids.map((i) => [i, 100])); },
      async getStream(id: string) { return { url: `https://a/${id}`, mimeType: 'audio/mp4', bitrate: 1, itag: 140, expiresAt: new Date(Date.UTC(2026, 0, 1)) }; },
      async getAlbum() { const e = new Error('gone'); e.name = 'StreamUnavailableError'; throw e; },
      async getPlaylist() { throw Object.assign(new Error('Nessun client (VISIONOS: timeout dopo 8000 ms)'), { name: 'StreamUnavailableError', reason: 'timeout' }); },
    })),
  },
}));

type Yt = { init(json: string, cb: (e: string | null, r: string | null) => void): void; call(m: string, a: string, cb: (e: string | null, r: string | null) => void): void };
const run = (f: (cb: (e: string | null, r: string | null) => void) => void) =>
  new Promise<{ e: string | null; r: string | null }>((resolve) => f((e, r) => resolve({ e, r })));

describe('entry', () => {
  let yt: Yt;
  beforeEach(async () => {
    vi.resetModules();
    calls.length = 0;
    await import('../src/entry');
    yt = (globalThis as unknown as { yt: Yt }).yt;
  });

  it('call before init is an error', async () => {
    const { e } = await run((cb) => yt.call('searchSongs', '["x"]', cb));
    expect(JSON.parse(e!).message).toMatch(/not initialised/);
  });

  it('dispatches allowed methods with JSON args and returns JSON', async () => {
    await run((cb) => yt.init('{"clients":["VISIONOS","IOS","YTMUSIC"]}', cb));
    const { e, r } = await run((cb) => yt.call('searchSongs', '["hello"]', cb));
    expect(e).toBeNull();
    expect(JSON.parse(r!)).toEqual([{ id: 'fake0000001', title: 'hello' }]);
    expect(calls).toEqual([{ method: 'searchSongs', args: ['hello'] }]);
  });

  it('serialises Map as object and Date as ISO', async () => {
    await run((cb) => yt.init('{}', cb));
    expect(JSON.parse((await run((cb) => yt.call('getTrackDurations', '[["a","b"]]', cb))).r!)).toEqual({ a: 100, b: 100 });
    expect(JSON.parse((await run((cb) => yt.call('getStream', '["v"]', cb))).r!).expiresAt).toBe('2026-01-01T00:00:00.000Z');
  });

  it('passes error name and message', async () => {
    await run((cb) => yt.init('{}', cb));
    const { e, r } = await run((cb) => yt.call('getAlbum', '["x"]', cb));
    expect(r).toBeNull();
    expect(JSON.parse(e!)).toEqual({ name: 'StreamUnavailableError', message: 'gone' });
  });

  it('passes the stream failure reason so the downloader can classify it', async () => {
    await run((cb) => yt.init('{}', cb));
    const { e } = await run((cb) => yt.call('getPlaylist', '["x"]', cb));
    expect(JSON.parse(e!)).toEqual({ name: 'StreamUnavailableError', message: 'Nessun client (VISIONOS: timeout dopo 8000 ms)', reason: 'timeout' });
  });

  it('rejects methods outside the list', async () => {
    await run((cb) => yt.init('{}', cb));
    for (const m of ['constructor', 'rememberCursor', 'toString', '__proto__']) {
      const { e } = await run((cb) => yt.call(m, '[]', cb));
      expect(JSON.parse(e!).message).toMatch(/unknown method/);
    }
  });

  it('video() gets a whole video with the same session and checks the id', async () => {
    await run((cb) => yt.init('{}', cb));
    const y = yt as unknown as { video(a: string, cb: (e: string | null, r: string | null) => void): void };
    const ok = await run((cb) => y.video('["aqz-KE-bpKQ"]', cb));
    expect(JSON.parse(ok.r!)).toEqual({ id: 'aqz-KE-bpKQ', tag: 'session', maxHeight: 1080 });
    const bad = await run((cb) => y.video('["../etc"]', cb));
    expect(JSON.parse(bad.e!).message).toMatch(/bad video id/);
  });
});
