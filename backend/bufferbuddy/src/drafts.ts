// Draft validation (B-3d, B-7, B-9) and the typed v2 shape.

import { Draft, getDraft, getDraftByClientId } from './db';
import { HttpError, normIso, parseJson } from './util';

export interface MediaItem {
  url: string;
  type: 'image' | 'video';
  altText?: string;
}

const FILENAME = /^[A-Za-z0-9._-]{1,120}$/;

/** The R2 key of a media URL served by this Worker (`.../media/uploads/<file>`), or null for anything else. */
export function mediaKey(url: unknown): string | null {
  if (typeof url !== 'string') return null;
  let u: URL;
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  const m = u.pathname.match(/^\/media\/uploads\/([^/]+)$/);
  if (!m || !FILENAME.test(m[1])) return null;
  return `uploads/${m[1]}`;
}

/** R2 keys of a stored `media` JSON value; foreign or malformed URLs are ignored, never deleted (B-3d). */
export function mediaKeysOf(mediaJson: string | null | undefined): string[] {
  const list = parseJson<unknown>(mediaJson ?? '[]', []);
  const arr = typeof list === 'string' ? parseJson<unknown>(list, []) : list;
  if (!Array.isArray(arr)) return [];
  return arr.map(m => mediaKey((m as any)?.url)).filter((k): k is string => !!k);
}

/** Media must be this Worker's own uploads, at most 10 items, images or one video (B-3d, B-7). */
export function validateMedia(value: unknown, origin: string): MediaItem[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) throw new HttpError(400, 'media must be an array');
  if (value.length > 10) throw new HttpError(400, 'At most 10 media items per post');
  const out: MediaItem[] = [];
  for (const raw of value) {
    const m = raw as Record<string, unknown>;
    if (!m || typeof m !== 'object') throw new HttpError(400, 'Each media item must be an object');
    if (m.type !== 'image' && m.type !== 'video') throw new HttpError(400, 'media type must be image or video');
    const key = mediaKey(m.url);
    if (!key || new URL(String(m.url)).origin !== origin) {
      throw new HttpError(400, 'media url must be a file uploaded to this BufferBuddy');
    }
    const item: MediaItem = { url: String(m.url), type: m.type };
    const alt = m.altText ?? m.alt_text;
    if (typeof alt === 'string' && alt.trim()) item.altText = alt.trim().slice(0, 1000);
    out.push(item);
  }
  if (out.filter(m => m.type === 'video').length > 1) throw new HttpError(400, 'A post can have one video');
  return out;
}

const PLATFORMS = new Set(['instagram', 'tiktok', 'linkedin', 'facebook', 'pinterest', 'twitter', 'threads', 'bluesky',
  'mastodon', 'youtube', 'google', 'substack']);
const KEY = /^[A-Za-z][A-Za-z0-9_]{0,40}$/;

/** `{platform: {key: value}}` with known platform names and plain keys (B-8); a JSON string of an object is accepted. */
export function validateMetadata(value: unknown): Record<string, Record<string, unknown>> {
  if (value === undefined || value === null || value === '') return {};
  if (typeof value === 'string') value = parseJson<unknown>(value, null);
  if (typeof value === 'string') value = parseJson<unknown>(value, null);
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new HttpError(400, 'platform_metadata must be an object');
  const out: Record<string, Record<string, unknown>> = {};
  for (const [platform, settings] of Object.entries(value as Record<string, unknown>)) {
    if (!PLATFORMS.has(platform)) throw new HttpError(400, `Unknown platform in platform_metadata: ${platform.slice(0, 30)}`);
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) continue;
    const clean: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(settings as Record<string, unknown>)) {
      if (!KEY.test(k)) throw new HttpError(400, `Bad platform_metadata key: ${k.slice(0, 30)}`);
      if (v === null || v === undefined || v === '') continue;
      if (typeof v === 'string') clean[k] = v.slice(0, 5000);
      else if (typeof v === 'boolean' || typeof v === 'number') clean[k] = v;
      else if (Array.isArray(v)) clean[k] = v.slice(0, 25);
    }
    if (Object.keys(clean).length) out[platform] = clean;
  }
  return out;
}

/** Tags as an array or comma-separated text; stored as "a,b" without '#'. */
export function normalizeTags(value: unknown): string {
  if (value === undefined || value === null) return '';
  const list = Array.isArray(value) ? value : typeof value === 'string' ? value.split(',') : null;
  if (!list) throw new HttpError(400, 'tags must be text or an array');
  const out: string[] = [];
  const lower = new Set<string>();
  for (const t of list) {
    const tag = String(t).trim().replace(/^#+/, '');
    if (tag && !lower.has(tag.toLowerCase())) {
      lower.add(tag.toLowerCase());
      out.push(tag.slice(0, 100));
    }
  }
  return out.slice(0, 60).join(',');
}

export function validateText(value: unknown): string {
  if (typeof value !== 'string' || !value.trim()) throw new HttpError(400, 'Text is required');
  const text = value.trim();
  if (text.length > 10000) throw new HttpError(400, 'Text is too long (10,000 characters at most)');
  return text;
}

export function validateClientId(value: unknown): string | null {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || !/^[A-Za-z0-9-]{8,64}$/.test(value)) throw new HttpError(400, 'client_id must be a UUID');
  return value.toLowerCase();
}

export { normIso };

/** `123` or `c-<client uuid>`: a phone that created a draft offline can address it before it knows the server id. */
export async function findDraft(db: D1Database, ref: string): Promise<Draft | null> {
  if (/^\d+$/.test(ref)) return getDraft(db, Number(ref));
  if (ref.startsWith('c-')) return getDraftByClientId(db, ref.slice(2).toLowerCase());
  return null;
}

export async function requireDraft(db: D1Database, ref: string): Promise<Draft> {
  const d = await findDraft(db, ref);
  if (!d) throw new HttpError(404, 'Draft not found');
  return d;
}

/** The typed draft of the v2 API: decoded JSON, arrays instead of CSV, numbers instead of strings. */
export function serializeDraft(d: Draft) {
  let media = parseJson<unknown>(d.media, []);
  if (typeof media === 'string') media = parseJson<unknown>(media, []);
  let meta = parseJson<unknown>(d.platform_metadata, {});
  if (typeof meta === 'string') meta = parseJson<unknown>(meta, {});
  return {
    id: d.id,
    client_id: d.client_id ?? null,
    text: d.text,
    channel_id: d.channel_id,
    channel_name: d.channel_name ?? null,
    channel_service: d.channel_service ?? null,
    tags: (d.tags || '').split(',').map(t => t.trim()).filter(Boolean),
    media: Array.isArray(media) ? media : [],
    scheduled_at: d.scheduled_at,
    platform_metadata: meta && typeof meta === 'object' && !Array.isArray(meta) ? meta : {},
    created_at: d.created_at,
    updated_at: d.updated_at ?? null,
    posted_at: d.posted_at,
    published_at: d.published_at ?? null,
    buffer_post_id: d.buffer_post_id,
    status: d.status,
    last_error: d.last_error ?? null,
    attempts: d.attempts ?? 0,
  };
}
