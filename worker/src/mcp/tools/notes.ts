import { MAX_NOTE_OPS, readNoteInbox, writeNoteInbox, type NoteOp } from "../../notes";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { limitProp, matches } from "./backend";
import { docKey, MAX_FILES, requireSection } from "./phone";

/**
 * Notes, read from the latest phone backup (`documents/Notes/[<Folder>/]<name>.md`), and written through an inbox
 * (`notes/inbox.json`) that the app applies when it next opens. Locked notes never leave this file: they are dropped
 * right after parsing, so no tool lists, counts by title, searches, reads or appends to them. Anything that looks like
 * front matter but cannot be parsed safely counts as locked.
 */

const ROOT = "Notes";
/** Enough for the front matter, the title and the preview. */
const HEAD_BYTES = 16_384;
/** Body bytes read when searching or reading one note. */
const BODY_BYTES = 200_000;
const MAX_TEXT = 40_000;
const MAX_PREVIEW = 140;
/** A pending create can grow through appends up to this size. */
const MAX_PENDING_TEXT = 60_000;

export interface ParsedNote {
  locked: boolean;
  id?: string;
  created?: string;
  modified?: string;
  pinned: boolean;
  /** The Markdown body, front matter removed. */
  body: string;
}

/** Splits front matter from the body. Fails closed: unclosed front matter, or `locked:` with any value but false. */
export function parseNote(raw: string): ParsedNote {
  const lines = raw.replace(/^﻿/, "").replace(/\r\n?/g, "\n").split("\n");
  let first = 0;
  while (first < lines.length && lines[first].trim() === "") first++;
  if (first >= lines.length || lines[first].trim() !== "---") return { locked: false, pinned: false, body: lines.join("\n") };
  let end = -1;
  for (let i = first + 1; i < lines.length; i++) {
    if (lines[i].trim() === "---") {
      end = i;
      break;
    }
  }
  if (end < 0) return { locked: true, pinned: false, body: "" };
  const out: ParsedNote = { locked: false, pinned: false, body: lines.slice(end + 1).join("\n") };
  for (const l of lines.slice(first + 1, end)) {
    const at = l.indexOf(":");
    if (at < 0) continue;
    const key = l.slice(0, at).trim().toLowerCase();
    const value = l.slice(at + 1).trim();
    if (key === "locked" && value.toLowerCase() !== "false") out.locked = true;
    else if (key === "pinned") out.pinned = value.toLowerCase() === "true";
    else if (key === "id" && value && value.length <= 100) out.id = value;
    else if (key === "created" && value.length <= 40) out.created = value || undefined;
    else if (key === "modified" && value.length <= 40) out.modified = value || undefined;
  }
  if (out.locked) out.body = "";
  return out;
}

/** Images and attachment links become placeholders: attachments are never returned. */
export function hideAttachments(s: string): string {
  return s
    .replace(/!\[[^\]\n]*\]\([^)\n]*\)/g, "[image]")
    .replace(/\[([^\]\n]*)\]\(([^)\n]*_Attachments\/[^)\n]*)\)/g, (_m, text: string, url: string) => {
      let name = text.trim();
      if (!name) {
        const last = url.split(/[?#]/)[0].split("/").pop() ?? "";
        try {
          name = decodeURIComponent(last);
        } catch {
          name = last;
        }
      }
      return `[attachment: ${name || "file"}]`;
    });
}

function plain(line: string): string {
  return hideAttachments(line)
    .replace(/^\s*(#{1,6}\s+|>\s*|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|\d+[.)]\s+)/, "")
    .replace(/\[([^\]\n]*)\]\([^)\n]*\)/g, "$1")
    .replace(/(\*\*|__|~~|`)/g, "")
    .replace(/(^|\s)[*_](\S)/g, "$1$2")
    .replace(/(\S)[*_](\s|$)/g, "$1$2")
    .trim();
}

export function titleAndPreview(body: string): { title?: string; preview?: string } {
  const lines = body.split("\n").map((l) => l.trim()).filter(Boolean);
  const title = lines[0]?.replace(/^#+\s*/, "").trim() || undefined;
  const next = lines[1] ? plain(lines[1]) : "";
  return { title, preview: next ? (next.length > MAX_PREVIEW ? next.slice(0, MAX_PREVIEW - 1) + "…" : next) : undefined };
}

interface NoteFile {
  /** Front-matter id, or the path for a hand-made note without one. */
  id: string;
  noteId?: string;
  /** Relative to Documents/Notes, e.g. "Ideas/Plan.md". */
  path: string;
  title: string;
  folder?: string;
  created?: string;
  modified?: string;
  pinned: boolean;
  preview?: string;
  /** Present only when the scan was asked for bodies. */
  body?: string;
}

/** Note files in the backup, most recently uploaded first: `Notes/x.md` and `Notes/<Folder>/x.md`, no hidden or attachment paths. */
async function noteKeys(ctx: ToolCtx): Promise<string[]> {
  const prefix = docKey(ROOT) + "/";
  const found: { rel: string; at: number }[] = [];
  let cursor: string | undefined;
  do {
    const page = await ctx.env.BACKUP.list({ prefix, cursor });
    for (const o of page.objects) {
      const rel = o.key.slice(prefix.length);
      const parts = rel.split("/");
      if (parts.length > 2 || parts.some((p) => p === "" || p.startsWith("."))) continue;
      if (parts.length === 2 && parts[0].toLowerCase() === "_attachments") continue;
      if (!/\.md$/i.test(rel)) continue;
      found.push({ rel, at: o.uploaded.getTime() });
    }
    cursor = page.truncated && found.length < 5000 ? page.cursor : undefined;
  } while (cursor);
  return found.sort((a, b) => b.at - a.at).map((f) => f.rel);
}

async function readNoteFile(ctx: ToolCtx, rel: string, bytes: number): Promise<{ parsed: ParsedNote; cut: boolean } | null> {
  const o = await ctx.env.BACKUP.get(docKey(`${ROOT}/${rel}`), { range: { offset: 0, length: bytes } });
  if (!o) return null;
  return { parsed: parseNote(await o.text()), cut: o.size > bytes };
}

function noteFile(rel: string, p: ParsedNote, withBody: boolean): NoteFile {
  const parts = rel.split("/");
  const base = parts[parts.length - 1].replace(/\.md$/i, "");
  const { title, preview } = titleAndPreview(p.body);
  return {
    id: p.id ?? rel, noteId: p.id, path: rel, title: title ?? base, folder: parts.length > 1 ? parts[0] : undefined,
    created: p.created, modified: p.modified, pinned: p.pinned, preview, body: withBody ? p.body : undefined,
  };
}

/** Every unlocked note (up to MAX_FILES files read). Locked ones are only counted. */
export async function scanNotes(ctx: ToolCtx, withBody: boolean): Promise<{ notes: NoteFile[]; locked: number; truncated: boolean }> {
  const keys = await noteKeys(ctx);
  const notes: NoteFile[] = [];
  let locked = 0;
  for (const rel of keys.slice(0, MAX_FILES)) {
    const r = await readNoteFile(ctx, rel, withBody ? BODY_BYTES : HEAD_BYTES);
    if (!r) continue;
    if (r.parsed.locked) {
      locked++;
      continue;
    }
    notes.push(noteFile(rel, r.parsed, withBody));
  }
  return { notes, locked, truncated: keys.length > MAX_FILES };
}

export function findNote<T extends { id: string; title: string }>(list: T[], q: string, fuzzy = true): T | undefined {
  const lower = q.toLowerCase();
  return list.find((n) => n.id === q) ?? list.find((n) => n.title.toLowerCase() === lower) ?? (fuzzy ? list.find((n) => matches(q, n.title)) : undefined);
}

export function noMatch(q: string): ToolError {
  return new ToolError(`No note matching "${q}". Locked notes are never available to Claude.`);
}

export function cleanTitle(s: string): string {
  return s.replace(/[\r\n\t]+/g, " ").replace(/^#+\s*/, "").trim();
}

/** One folder under Notes: no slashes, not hidden, not the attachments folder. */
export function cleanFolder(raw: string | undefined): string | undefined {
  if (raw === undefined) return undefined;
  const f = raw.normalize("NFC").trim();
  if (!f) return undefined;
  if (/[/\\\0\r\n]/.test(f) || f.startsWith(".") || f.toLowerCase() === "_attachments") {
    throw new ToolError("A folder is one name inside Notes: no slashes, not starting with a dot, not _Attachments.");
  }
  return f;
}

const listNotes: Tool = {
  name: "list_notes",
  title: "Notes: list and search",
  description: "Andrea's notes from nowfrog Notes in the latest phone backup (only if he shared Notes): title, folder, dates, pinned, a one-line preview; pinned first, then newest. `query` searches titles and text. Locked notes are never included. Notes Claude created that the phone has not picked up yet appear with pending: true.",
  input: schema({
    query: { type: "string", maxLength: 100 },
    folder: { type: "string", maxLength: 80 },
    pinned: { type: "boolean", description: "Only pinned notes" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    const { notes, locked, truncated } = await scanNotes(ctx, !!a.query);
    const folder = typeof a.folder === "string" ? a.folder.toLowerCase() : undefined;
    const hits = notes.filter((n) => (!a.pinned || n.pinned) && (!folder || (n.folder ?? "").toLowerCase() === folder)
      && matches(a.query, n.title, n.body));
    hits.sort((x, y) => String(y.modified ?? "").localeCompare(String(x.modified ?? "")));
    const pending = a.pinned ? [] : (await readNoteInbox(ctx.env.BACKUP)).filter((op) => op.op === "create"
      && (!folder || (op.folder ?? "").toLowerCase() === folder) && matches(a.query, op.title, op.text))
      .reverse()
      .map((op) => ({ pending: true, title: op.title, folder: op.folder, added_at: op.addedAt }));
    // Pinned first, then what Claude just created (newest), then the rest by modification date.
    const all = [...hits.filter((n) => n.pinned).map(out), ...pending, ...hits.filter((n) => !n.pinned).map(out)];
    return {
      total: all.length,
      truncated: truncated || undefined,
      locked_hidden: locked || undefined,
      folders: [...new Set(notes.map((n) => n.folder).filter((f): f is string => !!f))].sort(),
      notes: all.slice(0, a.limit ?? 25),
    };
  },
};

function out(n: NoteFile) {
  return { id: n.id, title: n.title, folder: n.folder, modified: n.modified, created: n.created, pinned: n.pinned || undefined, preview: n.preview };
}

const readNote: Tool = {
  name: "read_note",
  title: "Notes: read one note",
  description: "The full text of one note (by id or title) as Markdown: \"- [ ] \" / \"- [x] \" checklists, \"- \" bullets, \"1. \" numbered, \"## \" headings, \"> \" quotes, **bold**. Images and attachments appear as [image] / [attachment: name]. Locked notes are never available.",
  input: schema({ note: { type: "string", maxLength: 200, description: "Note id or title" } }, ["note"]),
  kind: "read",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    const { notes } = await scanNotes(ctx, false);
    const n = findNote(notes, a.note);
    if (!n) throw noMatch(a.note);
    const r = await readNoteFile(ctx, n.path, BODY_BYTES);
    if (!r || r.parsed.locked) throw noMatch(a.note);
    const text = hideAttachments(r.parsed.body.replace(/^\s*\n/, "")).trimEnd();
    const cut = r.cut || text.length > MAX_TEXT;
    return { id: n.id, title: n.title, folder: n.folder, modified: n.modified, text: text.slice(0, MAX_TEXT), truncated: cut || undefined };
  },
};

async function pushOp(ctx: ToolCtx, ops: NoteOp[], op: NoteOp): Promise<void> {
  if (ops.length >= MAX_NOTE_OPS) {
    throw new ToolError(`The Notes inbox is full (${MAX_NOTE_OPS} changes waiting). Ask Andrea to open nowfrog so the app picks them up, then try again.`);
  }
  ops.push(op);
  await writeNoteInbox(ctx.env.BACKUP, ops);
}

const createNote: Tool = {
  name: "create_note",
  title: "Notes: create a note",
  description: "Creates a note in nowfrog Notes (only if Andrea shared Notes). `text` is Markdown, one line per block: \"- [ ] item\" checklists, \"- \" bullets, \"1. \" numbered, \"## \" headings, \"> \" quotes, **bold**, *italic*. Do not repeat the title in the text. The note appears in the app the next time it opens.",
  input: schema({
    title: { type: "string", minLength: 1, maxLength: 200 },
    text: { type: "string", maxLength: 20_000 },
    folder: { type: "string", maxLength: 80, description: "A folder inside Notes (created if missing); omit for the top level" },
  }, ["title"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    const title = cleanTitle(a.title);
    if (!title) throw new ToolError("The title is empty");
    const folder = cleanFolder(a.folder);
    const ops = await readNoteInbox(ctx.env.BACKUP);
    const op: NoteOp = { id: crypto.randomUUID(), op: "create", title, text: typeof a.text === "string" ? a.text : "", addedAt: ctx.now.toISOString() };
    if (folder) op.folder = folder;
    await pushOp(ctx, ops, op);
    return { created: true, pending: true, title, folder, note: "It appears in nowfrog Notes the next time Andrea opens the app." };
  },
};

const appendNote: Tool = {
  name: "append_note",
  title: "Notes: add to a note",
  description: "Adds Markdown lines at the end of an existing note (by id or title; only if Andrea shared Notes), e.g. new \"- [ ] item\" lines on a list. The app applies it the next time it opens. Locked notes cannot be changed.",
  input: schema({
    note: { type: "string", maxLength: 200, description: "Note id or title" },
    text: { type: "string", minLength: 1, maxLength: 20_000 },
  }, ["note", "text"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    const ops = await readNoteInbox(ctx.env.BACKUP);
    const creates = ops.filter((op) => op.op === "create");
    const mergeInto = async (target: { id: string }) => {
      const op = ops.find((o) => o.id === target.id)!;
      const merged = op.text ? `${op.text.replace(/\n+$/, "")}\n${a.text}` : a.text;
      if (merged.length > MAX_PENDING_TEXT) throw new ToolError("That note is too long to add more before the app picks it up.");
      op.text = merged;
      await writeNoteInbox(ctx.env.BACKUP, ops);
      return { appended: true, pending: true, title: op.title, note: "Added to the new note, which appears in nowfrog Notes the next time Andrea opens the app." };
    };
    // A note Claude just created and the phone has not picked up yet wins on an exact match.
    const exactPending = findNote(creates, a.note, false);
    if (exactPending) return mergeInto(exactPending);
    const { notes } = await scanNotes(ctx, false);
    const n = findNote(notes, a.note);
    if (!n) {
      const fuzzyPending = creates.find((op) => matches(a.note, op.title));
      if (fuzzyPending) return mergeInto(fuzzyPending);
      throw noMatch(a.note);
    }
    const op: NoteOp = { id: crypto.randomUUID(), op: "append", title: n.title, text: a.text, path: n.path, addedAt: ctx.now.toISOString() };
    if (n.noteId) op.noteId = n.noteId;
    await pushOp(ctx, ops, op);
    return { appended: true, pending: true, id: n.id, title: n.title, note: "The app adds it to the note the next time Andrea opens it." };
  },
};

export const notesTools: Tool[] = [listNotes, readNote, createNote, appendNote];
