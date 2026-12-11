/*
 * Saved (Library): a whole YouTube video for offline viewing, with the same Innertube session Music uses.
 * Verified 2026-12-10 (youtubei.js 18.3.0, Node, residential IP): VISIONOS and IOS list H.264 adaptive formats up to
 * 1080p (and higher, VP9/AV1) with direct URLs, and 10 MB Range requests answer 206; ANDROID_VR also lists itag 18
 * (360p muxed). The phone downloads the picked H.264 video and the AAC audio in Range parts and muxes them.
 * Re-checked 2026-12-11 from a PC with the built bundle (watch, Shorts): VISIONOS answers, 10 MB parts answer 206 with
 * the Safari iPhone user agent too; Shorts are vertical, so formats are measured by their shorter side.
 */
import type { Innertube } from 'youtubei.js';

export interface VideoFormat {
  itag: number;
  mime_type: string;
  bitrate: number;
  url?: string;
  signature_cipher?: string;
  cipher?: string;
  width?: number;
  height?: number;
  fps?: number;
  content_length?: number;
  has_audio: boolean;
  has_video: boolean;
  is_drc?: boolean;
  audio_track?: { audio_is_default: boolean; display_name: string; id: string };
  decipher?: (player: unknown) => Promise<string> | string;
}

export interface PickedFormats {
  video?: VideoFormat;
  audio?: VideoFormat;
  muxed?: VideoFormat;
}

export interface VideoStream {
  url: string;
  mimeType: string;
  itag: number;
  height: number | null;
  contentLength: number | null;
}

export interface VideoResult {
  id: string;
  title: string;
  author: string | null;
  channelId: string | null;
  durationSec: number | null;
  description: string | null;
  publishDate: string | null;
  thumbnail: string | null;
  captions: { lang: string; name: string; url: string; auto: boolean }[];
  video: VideoStream | null;
  audio: VideoStream | null;
  muxed: VideoStream | null;
  client: string;
}

const usable = (f: VideoFormat) => !!f.url || !!f.signature_cipher || !!f.cipher;
const isH264 = (f: VideoFormat) => f.mime_type.startsWith('video/mp4') && /avc1/.test(f.mime_type);

/** The resolution class of a format: its shorter side, so a vertical 1080×1920 Short counts as 1080p (height alone says 1920). */
const side = (f: VideoFormat) => (f.width && f.height ? Math.min(f.width, f.height) : f.height ?? 0);

/**
 * Best H.264 video-only ≤ maxHeight (by the shorter side, then fps, then bitrate) and the AAC audio (default track, no DRC,
 * itag 140 first); the best muxed MP4 too, as the phone's fallback when joining video and sound fails.
 */
export function pickVideoFormats(adaptive: VideoFormat[], progressive: VideoFormat[], maxHeight = 1080): PickedFormats {
  const videos = adaptive.filter((f) => f.has_video && !f.has_audio && usable(f) && isH264(f) && side(f) <= maxHeight);
  const video = videos.sort((a, b) => side(b) - side(a) || (b.fps ?? 0) - (a.fps ?? 0) || b.bitrate - a.bitrate)[0];
  const audios = adaptive.filter((f) => f.has_audio && !f.has_video && usable(f) && f.mime_type.startsWith('audio/mp4'));
  const rank = (f: VideoFormat) => (f.audio_track && !f.audio_track.audio_is_default ? 4 : 0) + (f.is_drc ? 2 : 0) + (f.itag === 140 ? 0 : 1);
  const audio = audios.sort((a, b) => rank(a) - rank(b) || b.bitrate - a.bitrate)[0];
  const muxed = progressive
    .filter((f) => f.has_video && f.has_audio && usable(f) && f.mime_type.startsWith('video/mp4') && side(f) <= maxHeight)
    .sort((a, b) => side(b) - side(a) || b.bitrate - a.bitrate)[0];
  const picked: PickedFormats = {};
  if (video && audio) Object.assign(picked, { video, audio });
  if (muxed) picked.muxed = muxed;
  return picked;
}

const ONE_MIB = 1048576;
const ATTEMPT_MS = 15000;

function timeout<T>(p: Promise<T>, ms: number): Promise<T> {
  let t: ReturnType<typeof setTimeout> | undefined;
  return Promise.race([
    p.finally(() => clearTimeout(t)),
    new Promise<never>((_, reject) => {
      t = setTimeout(() => reject(new Error(`timeout after ${ms} ms`)), ms);
    }),
  ]);
}

type Probe = (url: string, init: RequestInit) => Promise<Response>;

async function stream(f: VideoFormat | undefined, player: unknown): Promise<VideoStream | null> {
  if (!f) return null;
  const url = f.decipher ? await f.decipher(player) : f.url;
  if (!url) throw new Error(`empty URL after deciphering itag ${f.itag}`);
  return { url, mimeType: f.mime_type, itag: f.itag, height: f.height ?? null, contentLength: f.content_length ?? null };
}

/** Tries the clients in order; the first that gives playable streams (checked past the first MiB) wins. */
export async function getVideo(
  yt: Innertube,
  id: string,
  clients: string[] = ['VISIONOS', 'IOS', 'ANDROID_VR'],
  maxHeight = 1080,
  probe: Probe = (url, init) => fetch(url, init),
): Promise<VideoResult> {
  const failures: string[] = [];
  for (const client of clients) {
    try {
      return await timeout(attempt(yt, id, client, maxHeight, probe), ATTEMPT_MS);
    } catch (e) {
      failures.push(`${client}: ${e instanceof Error ? e.message : String(e)}`);
    }
  }
  const err = new Error(`No client gave a video (${failures.join('; ')})`);
  err.name = 'StreamUnavailableError';
  throw err;
}

async function attempt(yt: Innertube, id: string, client: string, maxHeight: number, probe: Probe): Promise<VideoResult> {
  const info = (await yt.getBasicInfo(id, { client: client as never })) as unknown as {
    playability_status?: { status: string; reason?: string };
    basic_info: { title?: string; author?: string; channel_id?: string; duration?: number; short_description?: string; thumbnail?: { url: string; width?: number }[] };
    captions?: { caption_tracks?: { base_url: string; language_code: string; name?: { text?: string }; kind?: string }[] };
    streaming_data?: { formats?: VideoFormat[]; adaptive_formats?: VideoFormat[] };
  };
  const status = info.playability_status;
  if (status && status.status !== 'OK') throw new Error(status.status + (status.reason ? ': ' + status.reason : ''));
  const picked = pickVideoFormats(info.streaming_data?.adaptive_formats ?? [], info.streaming_data?.formats ?? [], maxHeight);
  if (!picked.muxed && !picked.video) throw new Error('no H.264 or muxed MP4 format');
  const player = (yt as unknown as { session: { player: unknown } }).session.player;
  const video = await stream(picked.video, player);
  const audio = await stream(picked.audio, player);
  const muxed = await stream(picked.muxed, player);
  const main = video ?? muxed!;
  const range = main.contentLength !== null && main.contentLength > ONE_MIB + 1 ? `bytes=${ONE_MIB}-${ONE_MIB + 1}` : 'bytes=0-1';
  const r = await probe(main.url, { headers: { Range: range } });
  await r.body?.cancel();
  if (r.status !== 200 && r.status !== 206) throw new Error('HTTP ' + r.status);
  const b = info.basic_info;
  const thumbs = [...(b.thumbnail ?? [])].sort((x, y) => (y.width ?? 0) - (x.width ?? 0));
  return {
    id,
    title: b.title ?? id,
    author: b.author ?? null,
    channelId: b.channel_id ?? null,
    durationSec: b.duration ?? null,
    description: b.short_description ?? null,
    publishDate: null,
    thumbnail: thumbs[0]?.url ?? null,
    captions: (info.captions?.caption_tracks ?? []).map((t) => ({
      lang: t.language_code,
      name: t.name?.text ?? t.language_code,
      url: t.base_url,
      auto: t.kind === 'asr',
    })),
    video,
    audio,
    muxed,
    client,
  };
}
