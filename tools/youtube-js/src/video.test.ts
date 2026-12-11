import { describe, expect, it, vi } from 'vitest';
import { getVideo, pickVideoFormats, type VideoFormat } from './video';

const f = (o: Partial<VideoFormat> & { itag: number; mime_type: string }): VideoFormat => ({
  bitrate: 1000,
  has_audio: false,
  has_video: false,
  url: `https://rr.test/${o.itag}`,
  ...o,
});

const adaptive: VideoFormat[] = [
  f({ itag: 401, mime_type: 'video/mp4; codecs="av01.0.12M.08"', has_video: true, height: 2160 }),
  f({ itag: 315, mime_type: 'video/webm; codecs="vp9"', has_video: true, height: 2160 }),
  f({ itag: 299, mime_type: 'video/mp4; codecs="avc1.64002a"', has_video: true, height: 1080, fps: 60, bitrate: 9000, content_length: 280 }),
  f({ itag: 137, mime_type: 'video/mp4; codecs="avc1.640028"', has_video: true, height: 1080, fps: 30, bitrate: 4000 }),
  f({ itag: 303, mime_type: 'video/webm; codecs="vp9"', has_video: true, height: 1080 }),
  f({ itag: 298, mime_type: 'video/mp4; codecs="avc1.4d4020"', has_video: true, height: 720, fps: 60 }),
  f({ itag: 140, mime_type: 'audio/mp4; codecs="mp4a.40.2"', has_audio: true, bitrate: 130000, is_drc: true, content_length: 10 }),
  f({ itag: 140, mime_type: 'audio/mp4; codecs="mp4a.40.2"', has_audio: true, bitrate: 129000, content_length: 11 }),
  f({ itag: 139, mime_type: 'audio/mp4; codecs="mp4a.40.5"', has_audio: true, bitrate: 48000 }),
  f({ itag: 251, mime_type: 'audio/webm; codecs="opus"', has_audio: true, bitrate: 160000 }),
];

describe('pickVideoFormats', () => {
  it('takes the best H.264 up to 1080p and the AAC track without loudness normalisation', () => {
    const p = pickVideoFormats(adaptive, []);
    expect(p.video?.itag).toBe(299);
    expect(p.audio?.itag).toBe(140);
    expect(p.audio?.content_length).toBe(11);
    expect(p.muxed).toBeUndefined();
  });

  it('respects a lower ceiling', () => {
    expect(pickVideoFormats(adaptive, [], 720).video?.itag).toBe(298);
  });

  it('prefers the default audio track when a video has several languages', () => {
    const dubbed = [
      f({ itag: 298, mime_type: 'video/mp4; codecs="avc1"', has_video: true, height: 720 }),
      f({ itag: 140, mime_type: 'audio/mp4', has_audio: true, bitrate: 200, audio_track: { audio_is_default: false, display_name: 'Italian', id: 'it.3' } }),
      f({ itag: 140, mime_type: 'audio/mp4', has_audio: true, bitrate: 100, audio_track: { audio_is_default: true, display_name: 'English original', id: 'en.4' } }),
    ];
    expect(pickVideoFormats(dubbed, []).audio?.bitrate).toBe(100);
  });

  it('falls back to a muxed stream without separate H.264', () => {
    const progressive = [f({ itag: 18, mime_type: 'video/mp4; codecs="avc1.42001E, mp4a.40.2"', has_video: true, has_audio: true, height: 360 })];
    const p = pickVideoFormats([adaptive[1], adaptive[6]], progressive);
    expect(p.video).toBeUndefined();
    expect(p.muxed?.itag).toBe(18);
  });

  it('measures a vertical video (Shorts) by its shorter side', () => {
    const shorts = [
      f({ itag: 137, mime_type: 'video/mp4; codecs="avc1.640028"', has_video: true, width: 1080, height: 1920 }),
      f({ itag: 136, mime_type: 'video/mp4; codecs="avc1.4d401f"', has_video: true, width: 720, height: 1280 }),
      f({ itag: 135, mime_type: 'video/mp4; codecs="avc1.4d401f"', has_video: true, width: 480, height: 854 }),
      f({ itag: 140, mime_type: 'audio/mp4; codecs="mp4a.40.2"', has_audio: true }),
    ];
    expect(pickVideoFormats(shorts, []).video?.itag).toBe(137);
    expect(pickVideoFormats(shorts, [], 720).video?.itag).toBe(136);
  });

  it('keeps the muxed stream as a fallback next to the separate ones', () => {
    const progressive = [f({ itag: 18, mime_type: 'video/mp4; codecs="avc1.42001E, mp4a.40.2"', has_video: true, has_audio: true, height: 360 })];
    const p = pickVideoFormats(adaptive, progressive);
    expect(p.video?.itag).toBe(299);
    expect(p.audio?.itag).toBe(140);
    expect(p.muxed?.itag).toBe(18);
  });

  it('ignores formats without an address', () => {
    const p = pickVideoFormats([f({ itag: 299, mime_type: 'video/mp4; codecs="avc1"', has_video: true, height: 1080, url: undefined })], []);
    expect(p.video).toBeUndefined();
  });
});

describe('getVideo', () => {
  const info = (status = 'OK') => ({
    playability_status: { status },
    basic_info: {
      title: 'Big Buck Bunny', author: 'Blender', channel_id: 'UC1', duration: 635, short_description: 'A short film.',
      thumbnail: [{ url: 'https://i.ytimg.com/s.jpg', width: 120 }, { url: 'https://i.ytimg.com/max.jpg', width: 1280 }],
    },
    captions: { caption_tracks: [{ base_url: 'https://www.youtube.com/api/timedtext?v=x', language_code: 'en', name: { text: 'English' }, kind: 'asr' }] },
    streaming_data: {
      formats: [],
      adaptive_formats: adaptive.map((a) => ({ ...a, decipher: async () => a.url })),
    },
  });

  it('tries the clients in order and returns details, captions and the picked streams', async () => {
    const calls: string[] = [];
    const yt = {
      session: { player: {} },
      getBasicInfo: vi.fn(async (_id: string, o: { client: string }) => { calls.push(o.client); return o.client === 'VISIONOS' ? info('LOGIN_REQUIRED') : info(); }),
    };
    const probe = vi.fn(async () => new Response(null, { status: 206 }));
    const v = await getVideo(yt as never, 'aqz-KE-bpKQ', ['VISIONOS', 'IOS'], 1080, probe);
    expect(calls).toEqual(['VISIONOS', 'IOS']);
    expect(v.client).toBe('IOS');
    expect(v.title).toBe('Big Buck Bunny');
    expect(v.thumbnail).toBe('https://i.ytimg.com/max.jpg');
    expect(v.captions).toEqual([{ lang: 'en', name: 'English', url: 'https://www.youtube.com/api/timedtext?v=x', auto: true }]);
    expect(v.video).toMatchObject({ itag: 299, height: 1080, url: 'https://rr.test/299', contentLength: 280 });
    expect(v.audio).toMatchObject({ itag: 140, contentLength: 11 });
    expect(v.muxed).toBeNull();
    expect(probe).toHaveBeenCalledTimes(1);
  });

  it('a refused probe moves to the next client, and no client is an error', async () => {
    const yt = { session: { player: {} }, getBasicInfo: vi.fn(async () => info()) };
    const probe = vi.fn(async () => new Response(null, { status: 403 }));
    await expect(getVideo(yt as never, 'x', ['VISIONOS', 'IOS'], 1080, probe)).rejects.toMatchObject({ name: 'StreamUnavailableError' });
    expect(yt.getBasicInfo).toHaveBeenCalledTimes(2);
  });
});
