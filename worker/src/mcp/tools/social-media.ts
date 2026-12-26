import { ToolError, type ToolCtx } from "../server";
import type { PropSchema } from "../validate";
import { callService } from "./backend";
import { hasFile, inputPhoto, photoProps, type PhotoKind } from "./file-input";

/**
 * Photos of Social drafts (BufferBuddy 2), sent like the app's `URLSessionSocialUploader`: each image is PUT raw to
 * `api/v2/media` (its type in Content-Type), the answer's URL goes into the draft's `media` list. Videos stay with the app.
 */

const V2 = "api/v2/";

/**
 * The app keeps JPEG, PNG, GIF and WebP as they are and converts anything else (HEIC…) to JPEG, which the Worker
 * cannot do. GIF is left out: its metadata (comments, XMP) is not removed by stripPhotoMetadata.
 */
export const SOCIAL_PHOTO_KINDS: readonly PhotoKind[] = ["jpeg", "png", "webp"];
/** BufferBuddy's validateMedia: at most 10 items per post, whatever the network allows. */
const SERVER_MAX = 10;
const UPLOAD_TIMEOUT_MS = 60_000;

interface MediaRules { name: string; maxMedia: number; mediaRequired: boolean; videoOnly: boolean }

/** The media part of SocialServiceRules (NowfrogCore/Social/SocialRules.swift). */
const RULES: Record<string, MediaRules> = {
  tiktok: { name: "TikTok", maxMedia: 35, mediaRequired: true, videoOnly: false },
  instagram: { name: "Instagram", maxMedia: 10, mediaRequired: true, videoOnly: false },
  linkedin: { name: "LinkedIn", maxMedia: 9, mediaRequired: false, videoOnly: false },
  facebook: { name: "Facebook", maxMedia: 10, mediaRequired: false, videoOnly: false },
  twitter: { name: "X", maxMedia: 4, mediaRequired: false, videoOnly: false },
  threads: { name: "Threads", maxMedia: 10, mediaRequired: false, videoOnly: false },
  bluesky: { name: "Bluesky", maxMedia: 4, mediaRequired: false, videoOnly: false },
  mastodon: { name: "Mastodon", maxMedia: 4, mediaRequired: false, videoOnly: false },
  pinterest: { name: "Pinterest", maxMedia: 1, mediaRequired: true, videoOnly: false },
  youtube: { name: "YouTube", maxMedia: 1, mediaRequired: true, videoOnly: true },
};

export function mediaRules(service: unknown): MediaRules {
  const s = typeof service === "string" ? service : "";
  return RULES[s] ?? { name: s ? s.charAt(0).toUpperCase() + s.slice(1) : "Channel", maxMedia: 10, mediaRequired: false, videoOnly: false };
}

export interface MediaItem { url: string; type: "image" | "video"; altText?: string }

/** The draft's stored media (BufferBuddy's serializeDraft), kept exactly as they are. */
export function mediaOf(d: any): MediaItem[] {
  return (Array.isArray(d?.media) ? d.media : []).filter((m: any) => m && typeof m.url === "string" && (m.type === "image" || m.type === "video"));
}

/**
 * SocialValidation's media checks for a post's media on a network: what the app refuses (blocking) and what it only
 * warns about. `meta` is the draft's platform_metadata (an Instagram Story takes exactly one item, a Reel a video).
 */
export function mediaIssues(service: unknown, kinds: ("image" | "video")[], meta?: any): { blocking: string[]; warnings: string[] } {
  const r = mediaRules(service);
  const blocking: string[] = [];
  const warnings: string[] = [];
  const max = Math.min(r.maxMedia, SERVER_MAX);
  if (r.mediaRequired && !kinds.length) warnings.push(`${r.name} needs ${r.videoOnly ? "a video" : "a photo or a video"} before the post can go out.`);
  if (r.videoOnly && kinds.includes("image")) blocking.push(`${r.name} takes video only.`);
  if (kinds.length > max) blocking.push(`${r.name} takes at most ${max} media item${max === 1 ? "" : "s"}; this post would have ${kinds.length}.`);
  if (kinds.includes("video") && kinds.includes("image")) warnings.push("Photos and a video together: most networks keep only one kind.");
  const igType = service === "instagram" ? meta?.instagram?.type : undefined;
  if (igType === "story" && kinds.length !== 1) blocking.push("An Instagram Story takes exactly one photo or video.");
  if (igType === "reel" && !kinds.includes("video")) blocking.push("An Instagram Reel needs a video.");
  return { blocking, warnings };
}

export function refuseBlocking(issues: { blocking: string[] }): void {
  if (issues.blocking.length) throw new ToolError(issues.blocking.join(" "));
}

/** The photo parameters of the draft tools: one photo by content or address, more by address. */
export function socialPhotoProps(what: string): Record<string, PropSchema> {
  return {
    ...photoProps(what, SOCIAL_PHOTO_KINDS),
    photo_urls: {
      type: "array", items: { type: "string", maxLength: 2000 }, maxItems: SERVER_MAX,
      description: "More photos by http(s) address, in order, after photo_base64 / photo_url (JPEG, PNG or WebP, at most 10 MB each)",
    },
  };
}

/** How many photos the call carries. */
export function photoCount(a: Record<string, any>): number {
  return (hasFile(a) ? 1 : 0) + (Array.isArray(a.photo_urls) ? a.photo_urls.length : 0);
}

/** Uploads the call's photos one at a time (never all in memory); on any failure the ones already sent are removed. */
export async function uploadPhotos(ctx: ToolCtx, a: Record<string, any>, tool: string): Promise<MediaItem[]> {
  const sources: Record<string, any>[] = [];
  if (hasFile(a)) sources.push({ photo_base64: a.photo_base64, photo_url: a.photo_url });
  for (const u of Array.isArray(a.photo_urls) ? a.photo_urls : []) sources.push({ photo_url: u });
  const out: MediaItem[] = [];
  try {
    for (const [i, src] of sources.entries()) {
      let p;
      try {
        p = await inputPhoto(ctx, src, tool, { kinds: SOCIAL_PHOTO_KINDS });
      } catch (e) {
        if (e instanceof ToolError && sources.length > 1) throw new ToolError(`Photo ${i + 1}: ${e.message}`);
        throw e;
      }
      const r = await callService<any>(ctx, "bufferbuddy", `${V2}media`, {
        method: "PUT", raw: { bytes: p.bytes, type: p.type.mime }, timeoutMs: UPLOAD_TIMEOUT_MS,
      });
      if (typeof r?.url !== "string" || !r.url) throw new ToolError("BufferBuddy did not return the uploaded photo's address.");
      out.push({ url: r.url, type: "image" });
    }
    return out;
  } catch (e) {
    await discardUploads(ctx, out);
    throw e;
  }
}

/** Removes uploads no draft uses (the app's deleteUpload); BufferBuddy keeps a file another draft still references. */
export async function discardUploads(ctx: ToolCtx, items: MediaItem[]): Promise<void> {
  for (const m of items) {
    await callService(ctx, "bufferbuddy", `${V2}media`, { method: "DELETE", query: { url: m.url } }).catch(() => {});
  }
}

/** The channel a draft goes to: the given id, else the default (active) channel; refused when retired or unknown. */
export async function draftChannel(ctx: ToolCtx, id: string | undefined): Promise<any> {
  // The state has the channels (as api/v2/channels) and the default one.
  const s = await callService<any>(ctx, "bufferbuddy", `${V2}state`);
  const all = (Array.isArray(s?.channels) ? s.channels : []).filter((c: any) => !c.retired_at);
  const want = id || (typeof s?.active_channel_id === "string" && s.active_channel_id ? s.active_channel_id : undefined);
  if (!want) throw new ToolError("There is no default channel: pass channel_id (from social_channels).");
  const c = all.find((x: any) => String(x.id) === want);
  if (!c) throw new ToolError(`No channel ${want}. Channels: ${all.map((x: any) => `${x.id} (${x.label || x.display_name || x.name || x.service})`).join(", ") || "none"}.`);
  return c;
}
