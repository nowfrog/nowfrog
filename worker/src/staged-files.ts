/**
 * Files staged for phone commands (a wardrobe photo Claude sent, a note's image…): kept in R2 under
 * `commands/files/<id>` only until the phone applies the command that names them. Private: they are served only
 * behind the app token (`GET /commands/files/:id`), never to the connector or anyone else, and they leave R2 as
 * soon as the phone took them (`DELETE /commands/files/:id`), when the command is acknowledged whatever its result,
 * or at the latest after STAGED_TTL_MS (a command that never reached the phone).
 */

export const STAGED_PREFIX = "commands/files/";
export const STAGED_MAX_FILES = 50;
export const STAGED_TOTAL_MAX = 200 * 1024 * 1024;
export const STAGED_TTL_MS = 30 * 24 * 3600 * 1000;

const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export function isStagedId(id: unknown): id is string {
  return typeof id === "string" && ID.test(id);
}

export class StagedFull extends Error {}

/** Staged files older than STAGED_TTL_MS: their command never reached the phone (or was dropped). */
export async function sweepStaged(bucket: R2Bucket, now = new Date()): Promise<number> {
  const cutoff = now.getTime() - STAGED_TTL_MS;
  const list = await bucket.list({ prefix: STAGED_PREFIX, limit: 500, include: ["customMetadata"] });
  const stale = list.objects.filter((o) => (Number(o.customMetadata?.staged) || o.uploaded.getTime()) < cutoff).map((o) => o.key);
  if (stale.length) await bucket.delete(stale);
  return stale.length;
}

/** Keeps the bytes for the phone and returns their id; refused when too many or too much is already waiting. */
export async function stageCommandFile(
  bucket: R2Bucket, body: Uint8Array, meta: { mime: string; section: string; ref?: string }, now = new Date(),
): Promise<string> {
  await sweepStaged(bucket, now).catch(() => 0);
  const list = await bucket.list({ prefix: STAGED_PREFIX, limit: 500 });
  if (list.objects.length >= STAGED_MAX_FILES) throw new StagedFull(`${list.objects.length} files are already waiting for the phone`);
  const waiting = list.objects.reduce((n, o) => n + o.size, 0);
  if (waiting + body.byteLength > STAGED_TOTAL_MAX) throw new StagedFull("Too much is waiting for the phone (200 MB)");
  const id = crypto.randomUUID();
  await bucket.put(STAGED_PREFIX + id, body, {
    httpMetadata: { contentType: meta.mime },
    customMetadata: { staged: String(now.getTime()), section: meta.section, ...(meta.ref ? { ref: meta.ref } : {}) },
  });
  return id;
}

/** Every staged file id a command's args name (`fileId` at any depth, e.g. `photo.fileId`). */
export function stagedIdsOf(args: unknown, out: string[] = []): string[] {
  if (Array.isArray(args)) {
    for (const v of args) stagedIdsOf(v, out);
  } else if (args && typeof args === "object") {
    for (const [k, v] of Object.entries(args)) {
      if (k === "fileId" && isStagedId(v)) out.push(v);
      else if (v && typeof v === "object") stagedIdsOf(v, out);
    }
  }
  return out;
}

export async function deleteStaged(bucket: R2Bucket, ids: string[]): Promise<void> {
  const keys = [...new Set(ids.filter(isStagedId))].map((id) => STAGED_PREFIX + id);
  if (keys.length) await bucket.delete(keys);
}
