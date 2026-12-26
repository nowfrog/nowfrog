import { readCapped } from "../../http";
import { safeFilename, SAVED_FILE_MAX_BYTES } from "../../saved";
import { readCommands } from "../../commands";
import { deleteStaged, stageCommandFile, StagedFull, stagedIdsOf } from "../../staged-files";
import { ToolError, type ToolCtx } from "../server";
import type { PropSchema } from "../validate";
import { stripPhotoMetadata } from "./photo-metadata";
import { decodeBase64 } from "./saved";

/**
 * Files Claude passes to a tool: their bytes (base64) or an http(s) address, at most 10 MB. Shared by every tool
 * that takes a file (games_set_save, games_add_screenshot, the photo parameters of the phone sections…), so the
 * limits, the fetch and the errors are the same everywhere.
 */

export const FILE_MAX = SAVED_FILE_MAX_BYTES;
/** 10 MB decoded is at most this many base64 characters. */
const FILE_MAX_BASE64 = Math.ceil(FILE_MAX / 3) * 4;
const FETCH_TIMEOUT_MS = 30_000;

export interface InFile { bytes: Uint8Array; filename: string }

export const sizeText = (n: number) => (n < 1024 * 1024 ? `${Math.max(1, Math.round(n / 1024))} KB` : `${(n / (1024 * 1024)).toFixed(1)} MB`);

/** Which arguments carry the file: `content_base64` / `url` for the file tools, `photo_base64` / `photo_url` for photo parameters. */
export interface FileKeys { base64: string; url: string }

export const CONTENT_KEYS: FileKeys = { base64: "content_base64", url: "url" };
export const PHOTO_KEYS: FileKeys = { base64: "photo_base64", url: "photo_url" };

/** True when the call carries a file under these keys (one or both: inputFile tells which is wrong). */
export function hasFile(a: Record<string, any>, keys: FileKeys = PHOTO_KEYS): boolean {
  return typeof a[keys.base64] === "string" || typeof a[keys.url] === "string";
}

/**
 * The file of a call: `keys.base64` or `keys.url` (exactly one), at most 10 MB. The name comes from `filename`
 * when given, else from the address, else `fallback`.
 */
export async function inputFile(
  ctx: ToolCtx, a: Record<string, any>, tool: string,
  o: { nameRequired: boolean; fallback: string; keys?: FileKeys },
): Promise<InFile> {
  const keys = o.keys ?? CONTENT_KEYS;
  const hasContent = typeof a[keys.base64] === "string";
  if (hasContent === (typeof a[keys.url] === "string")) {
    throw new ToolError(keys === CONTENT_KEYS ? "Give either content_base64 (with filename) or url, not both." : `Give either ${keys.base64} or ${keys.url}, not both.`);
  }
  const given = typeof a.filename === "string" && a.filename.trim() ? safeFilename(a.filename.trim()) : "";
  const tooBig = (n: number) => new ToolError(`The file is ${(n / (1024 * 1024)).toFixed(1)} MB; ${tool} takes at most 10 MB.`);
  if (hasContent) {
    if (!given && o.nameRequired) throw new ToolError("filename is required with content_base64: the file's original name with its extension (e.g. \"Pokemon Emerald.sav\").");
    const raw = a[keys.base64] as string;
    if (raw.replace(/\s+/g, "").length > FILE_MAX_BASE64 + 200) throw tooBig((raw.length * 3) / 4);
    const bytes = decodeBase64(raw);
    if (!bytes) throw new ToolError(`${keys.base64} is not valid base64.`);
    if (bytes.byteLength === 0) throw new ToolError("The file is empty.");
    if (bytes.byteLength > FILE_MAX) throw tooBig(bytes.byteLength);
    return { bytes, filename: given || o.fallback };
  }
  let url: URL;
  try {
    url = new URL(String(a[keys.url]).trim());
  } catch {
    throw new ToolError(`${keys.url} is not a valid address.`);
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") throw new ToolError("Only http and https addresses can be fetched.");
  let r: Response;
  try {
    r = await ctx.fetch(url.toString(), { redirect: "follow", headers: { Accept: "*/*" }, signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) });
  } catch {
    throw new ToolError(`${url.host} did not answer. Try again later, or pass the file as ${keys.base64}.`);
  }
  if (!r.ok) {
    await r.body?.cancel().catch(() => {});
    throw new ToolError(`${url.host} answered ${r.status} for that address.`);
  }
  let bytes: Uint8Array;
  try {
    bytes = await readCapped(r, FILE_MAX);
  } catch {
    throw new ToolError(`The file at that address is over 10 MB; ${tool} takes at most 10 MB.`);
  }
  if (bytes.byteLength === 0) throw new ToolError("The file at that address is empty.");
  let last = "";
  try {
    last = decodeURIComponent(url.pathname.split("/").pop() ?? "").trim();
  } catch {
    last = "";
  }
  return { bytes, filename: given || (last ? safeFilename(last) : o.fallback) };
}

// MARK: Photos

export type PhotoKind = "jpeg" | "png" | "heic" | "webp" | "gif";
export interface PhotoType { kind: PhotoKind; ext: string; mime: string }

const HEIC_BRANDS = new Set(["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs"]);
/** Generic HEIF brands: a HEIC only when one of its compatible brands says so (an AVIF uses them too). */
const HEIF_BRANDS = new Set(["mif1", "msf1"]);

/** The image type from its first bytes (magic numbers), whatever its name or the address says; null when unknown. */
export function photoType(b: Uint8Array): PhotoType | null {
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return { kind: "jpeg", ext: "jpg", mime: "image/jpeg" };
  if (b.length >= 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 && b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a) {
    return { kind: "png", ext: "png", mime: "image/png" };
  }
  const ascii = (from: number, to: number) => String.fromCharCode(...b.subarray(from, to));
  if (b.length >= 6 && (ascii(0, 6) === "GIF87a" || ascii(0, 6) === "GIF89a")) return { kind: "gif", ext: "gif", mime: "image/gif" };
  if (b.length >= 12 && ascii(0, 4) === "RIFF" && ascii(8, 12) === "WEBP") return { kind: "webp", ext: "webp", mime: "image/webp" };
  if (b.length >= 12 && ascii(4, 8) === "ftyp") {
    const boxSize = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
    const end = Math.min(b.length, Math.max(12, boxSize));
    const major = ascii(8, 12);
    const compatible: string[] = [];
    for (let i = 16; i + 4 <= end; i += 4) compatible.push(ascii(i, i + 4));
    if (HEIC_BRANDS.has(major) || (HEIF_BRANDS.has(major) && compatible.some((x) => HEIC_BRANDS.has(x)))) {
      return { kind: "heic", ext: "heic", mime: "image/heic" };
    }
  }
  return null;
}

const KIND_NAMES: Record<PhotoKind, string> = { jpeg: "JPEG", png: "PNG", heic: "HEIC", webp: "WebP", gif: "GIF" };

export function kindsText(kinds: readonly PhotoKind[]): string {
  const names = kinds.map((k) => KIND_NAMES[k]);
  return names.length > 1 ? `${names.slice(0, -1).join(", ")} or ${names[names.length - 1]}` : names[0];
}

/** Photos the phone takes as they are: its own pipeline (Vision, downscaling, colours) reads all three. */
export const PHONE_PHOTO_KINDS: readonly PhotoKind[] = ["jpeg", "png", "heic"];

export interface InPhoto extends InFile { type: PhotoType }

/**
 * A photo parameter's file, checked by its magic bytes against `kinds`, with its location and camera metadata
 * removed (EXIF / GPS, XMP, IPTC, text chunks: `stripPhotoMetadata`) before any tool sends or stages it.
 */
export async function inputPhoto(
  ctx: ToolCtx, a: Record<string, any>, tool: string,
  o: { kinds?: readonly PhotoKind[]; keys?: FileKeys; fallback?: string } = {},
): Promise<InPhoto> {
  const kinds = o.kinds ?? PHONE_PHOTO_KINDS;
  const f = await inputFile(ctx, a, tool, { nameRequired: false, fallback: o.fallback ?? "photo", keys: o.keys ?? PHOTO_KEYS });
  const type = photoType(f.bytes);
  if (!type || !kinds.includes(type.kind)) {
    throw new ToolError(`That is not a ${kindsText(kinds)} image${type ? ` (it is ${KIND_NAMES[type.kind]})` : ""}. Convert it to JPEG first.`);
  }
  return { ...f, bytes: stripPhotoMetadata(f.bytes, type.kind), type };
}

/** The photo parameters of a tool (`photo_base64` or `photo_url`), described for what they do there. */
export function photoProps(what: string, kinds: readonly PhotoKind[] = PHONE_PHOTO_KINDS): Record<string, PropSchema> {
  return {
    photo_base64: { type: "string", maxLength: 20_000_000, description: `${what}: the image's bytes in base64 (${kindsText(kinds)}, at most 10 MB decoded). Give this or photo_url, not both.` },
    photo_url: { type: "string", format: "uri", maxLength: 2000, description: `${what}: instead of photo_base64, the image's http(s) address (${kindsText(kinds)}, at most 10 MB)` },
  };
}

/** What a phone command carries for a photo staged for it: the phone downloads `fileId` with its app token, then deletes it. */
export interface StagedPhotoArg { fileId: string; mime: string; bytes: number }

/**
 * Validates a photo parameter and keeps it in the private staging area (`commands/files/`, behind the app token)
 * for the phone command that will use it. Returns the command argument, or undefined when the call has no photo.
 */
export async function stagePhoto(
  ctx: ToolCtx, a: Record<string, any>, tool: string, meta: { section: string; ref?: string },
): Promise<StagedPhotoArg | undefined> {
  if (!hasFile(a)) return undefined;
  const p = await inputPhoto(ctx, a, tool);
  try {
    const id = await stageCommandFile(ctx.env.BACKUP, p.bytes, { mime: p.type.mime, section: meta.section, ref: meta.ref }, ctx.now);
    return { fileId: id, mime: p.type.mime, bytes: p.bytes.byteLength };
  } catch (e) {
    if (e instanceof StagedFull) throw new ToolError(`${e.message}. Ask Andrea to open nowfrog so the phone takes them, then try again.`);
    throw e;
  }
}

/**
 * Runs `queueIt` (the commands that name a staged photo); when it fails the photo is deleted at once instead of
 * waiting for the sweep. A partial failure (a later command refused after the photo's was queued) keeps it.
 */
export async function releaseStaged<T>(ctx: ToolCtx, staged: StagedPhotoArg | undefined, queueIt: () => Promise<T>): Promise<T> {
  try {
    return await queueIt();
  } catch (e) {
    if (staged && !(await commandNames(ctx, staged.fileId))) await deleteStaged(ctx.env.BACKUP, [staged.fileId]).catch(() => {});
    throw e;
  }
}

async function commandNames(ctx: ToolCtx, fileId: string): Promise<boolean> {
  return (await readCommands(ctx.env.BACKUP)).some((c) => stagedIdsOf(c.args).includes(fileId));
}
