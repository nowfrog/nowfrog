import { Hono } from "hono";

/**
 * Notes inbox: notes Claude created or appended to through the connector, waiting for the app to apply them to the
 * Markdown files in Documents/Notes. The app reads the inbox when it opens, applies each op, then acknowledges the
 * ops it applied by id. The Worker never writes the notes themselves.
 */
export const NOTES_INBOX_KEY = "notes/inbox.json";
export const MAX_NOTE_OPS = 200;

export interface NoteOp {
  /** Random UUID of the op (what the app acknowledges). */
  id: string;
  op: "create" | "append";
  /** create: the new note's title. append: the target note's title when Claude resolved it. */
  title: string;
  /** Markdown in nowfrog's one-line-per-block format, without the `# Title` line. */
  text: string;
  /** create only: the folder under Notes (one level), absent for the top level. */
  folder?: string;
  /** append only: the target note's front-matter id (absent for a hand-made note without front matter). */
  noteId?: string;
  /** append only: the target file's path relative to Documents/Notes, e.g. "Ideas/Plan.md". */
  path?: string;
  addedAt: string;
}

type Bucket = { BACKUP: R2Bucket };

export async function readNoteInbox(bucket: R2Bucket): Promise<NoteOp[]> {
  const o = await bucket.get(NOTES_INBOX_KEY);
  if (!o) return [];
  try {
    const v = await o.json();
    return Array.isArray(v) ? (v as NoteOp[]) : [];
  } catch {
    return [];
  }
}

export async function writeNoteInbox(bucket: R2Bucket, ops: NoteOp[]): Promise<void> {
  await bucket.put(NOTES_INBOX_KEY, JSON.stringify(ops), { httpMetadata: { contentType: "application/json" } });
}

export const notes = new Hono<{ Bindings: Bucket }>();

/** Ops waiting for the app, oldest first. */
notes.get("/inbox", async (c) => c.json({ ops: await readNoteInbox(c.env.BACKUP) }));

/** The app applied these ops: drop them from the inbox. */
notes.post("/inbox/ack", async (c) => {
  let ids: unknown;
  try {
    ids = ((await c.req.json()) as { ids?: unknown }).ids;
  } catch {
    return c.json({ error: "Expected JSON {ids: [string]}" }, 400);
  }
  if (!Array.isArray(ids)) return c.json({ error: "Expected JSON {ids: [string]}" }, 400);
  const done = new Set(ids.filter((u): u is string => typeof u === "string"));
  const left = (await readNoteInbox(c.env.BACKUP)).filter((op) => !done.has(op.id));
  await writeNoteInbox(c.env.BACKUP, left);
  return c.json({ ops: left });
});
