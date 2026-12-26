import { Hono } from "hono";
import { deleteStaged, isStagedId, STAGED_PREFIX, stagedIdsOf } from "./staged-files";

/**
 * Claude's command inbox for the phone-only sections (Reminders, Calendar, Counters, Subscriptions, Finance, Notes,
 * Voice Memos, Wardrobe, RSS read state, Saved, Photos, Games play sessions, Music library). The connector's tools queue typed commands in `commands/inbox.json`; the app
 * pulls them when it starts or becomes active (`GET /commands/inbox`), applies each one through the section's own store
 * (so notifications, activity logs, search and the backup follow as for a change made by hand), and reports one result
 * per command (`POST /commands/ack`). Results stay in `commands/results.json` so Claude can tell Andrea "applied" or
 * "failed: reason" (tool `command_status`).
 *
 * The full contract (every type and its args) is in worker/MCP-COVERAGE.md. Rules:
 * - `id` is a random UUID and the idempotency key: the app keeps a ledger of the ids it applied and never applies one
 *   twice (a replay is acknowledged again with the stored result).
 * - Items Claude creates get their UUID here (`reminderId`, `eventId`…), so later commands can point at them before
 *   the phone has applied the creation. Commands are applied oldest first.
 * - Local times are wall-clock strings in the phone's current time zone: days "YYYY-MM-DD", times "HH:MM" (24 h).
 * - Amounts are decimal strings ("12.50"); transactions are signed (negative = money out).
 * - There is no Journal/Diary type, and the app rejects any type whose section is journal or diary.
 * - A photo Claude sent travels as a staged file (`{fileId, mime, bytes}` in the args, the bytes in
 *   `commands/files/<fileId>`, see staged-files.ts): the phone downloads it, applies it, deletes it; the ack deletes
 *   whatever is left of the command's staged files.
 */

export const COMMANDS_INBOX_KEY = "commands/inbox.json";
export const COMMANDS_RESULTS_KEY = "commands/results.json";
export const MAX_COMMANDS = 300;
export const MAX_RESULTS = 300;
/** The phone's time zone, sent with every ack, so the tools can show and read local times. */
export const COMMANDS_DEVICE_KEY = "commands/device.json";

export interface DeviceInfo {
  timeZone: string;
  seenAt: string;
}

export async function readDevice(bucket: R2Bucket): Promise<DeviceInfo | null> {
  const o = await bucket.get(COMMANDS_DEVICE_KEY);
  if (!o) return null;
  try {
    const v = (await o.json()) as DeviceInfo;
    return typeof v?.timeZone === "string" ? v : null;
  } catch {
    return null;
  }
}

/** A valid IANA zone name, or null. */
export function cleanTimeZone(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 64 || !/^[A-Za-z][\w+\-/]*$/.test(raw)) return null;
  try {
    new Intl.DateTimeFormat("en-GB", { timeZone: raw });
    return raw;
  } catch {
    return null;
  }
}

export const COMMAND_TYPES = [
  "reminders.list_create", "reminders.list_update", "reminders.list_delete",
  "reminders.create", "reminders.update", "reminders.complete", "reminders.delete",
  "calendar.calendar_create", "calendar.calendar_update", "calendar.calendar_delete",
  "calendar.create", "calendar.update", "calendar.delete", "calendar.occurrence_delete",
  "counters.create", "counters.update", "counters.add", "counters.set", "counters.undo", "counters.archive", "counters.delete",
  "subscriptions.create", "subscriptions.update", "subscriptions.delete",
  "finance.account_create", "finance.account_update", "finance.account_delete",
  "finance.transaction_create", "finance.transaction_update", "finance.transaction_delete",
  "finance.transfer", "finance.budget_set", "finance.set_balance",
  "finance.holding_create", "finance.holding_update", "finance.holding_delete",
  "finance.plan_create", "finance.plan_update", "finance.plan_delete", "finance.plan_execution_update", "finance.plan_execution_delete",
  "notes.update", "notes.move", "notes.pin", "notes.delete", "notes.restore", "notes.erase",
  "notes.add_image",
  "notes.folder_create", "notes.folder_rename", "notes.folder_delete",
  "voiceMemos.rename", "voiceMemos.move", "voiceMemos.favorite", "voiceMemos.duplicate", "voiceMemos.delete", "voiceMemos.restore", "voiceMemos.erase",
  "voiceMemos.folder_create", "voiceMemos.folder_rename", "voiceMemos.folder_delete",
  "wardrobe.item_create", "wardrobe.item_update", "wardrobe.item_delete", "wardrobe.item_favorite", "wardrobe.item_archive",
  "wardrobe.item_photo",
  "wardrobe.look_create", "wardrobe.look_favorite", "wardrobe.look_delete",
  "inventory.item_create", "inventory.item_update", "inventory.item_photo", "inventory.item_photo_remove", "inventory.item_delete",
  "rss.set_read", "rss.mark_all_read", "rss.star", "rss.unsubscribe", "rss.feed_update",
  "rss.folder_create", "rss.folder_rename", "rss.folder_delete",
  "saved.update", "saved.delete",
  "photos.set_title", "photos.favorite", "photos.album_create", "photos.album_rename", "photos.album_delete",
  "photos.album_add", "photos.album_remove", "photos.album_cover", "photos.person_name", "photos.send",
  "photos.delete", "photos.set_date", "photos.set_location", "photos.rotate", "photos.revert",
  "games.logSession", "games.deleteSession",
  "music.like", "music.unlike", "music.playlist_create", "music.playlist_rename", "music.playlist_delete",
  "music.playlist_add", "music.playlist_remove", "music.artist_follow", "music.artist_unfollow",
  "music.album_save", "music.album_remove", "music.download",
  "music.playlist_cover",
] as const;

export type CommandType = (typeof COMMAND_TYPES)[number];

export interface Command {
  /** Random UUID: the idempotency key the app acknowledges. */
  id: string;
  type: CommandType;
  args: Record<string, unknown>;
  /** One readable line ("Create reminder “Call mum” on 2026-12-11 09:00"), shown in command_status. */
  summary: string;
  addedAt: string;
}

export type CommandStatus = "applied" | "failed" | "rejected";

export interface CommandResult {
  id: string;
  type: string;
  summary: string;
  status: CommandStatus;
  /** Why it failed or was rejected, or a short note ("moved to the next occurrence"). */
  message?: string;
  at: string;
}

export async function readCommands(bucket: R2Bucket): Promise<Command[]> {
  return readArray<Command>(bucket, COMMANDS_INBOX_KEY);
}

export async function readResults(bucket: R2Bucket): Promise<CommandResult[]> {
  return readArray<CommandResult>(bucket, COMMANDS_RESULTS_KEY);
}

async function readArray<T>(bucket: R2Bucket, key: string): Promise<T[]> {
  const o = await bucket.get(key);
  if (!o) return [];
  try {
    const v = await o.json();
    return Array.isArray(v) ? (v as T[]) : [];
  } catch {
    return [];
  }
}

async function write(bucket: R2Bucket, key: string, value: unknown): Promise<void> {
  await bucket.put(key, JSON.stringify(value), { httpMetadata: { contentType: "application/json" } });
}

export class InboxFull extends Error {}

/** Appends commands (in order) to the inbox; refuses all of them if the inbox would pass MAX_COMMANDS. */
export async function enqueueCommands(bucket: R2Bucket, add: Omit<Command, "id" | "addedAt">[], now = new Date()): Promise<Command[]> {
  for (const c of add) {
    if (!(COMMAND_TYPES as readonly string[]).includes(c.type) || /^(journal|diary)\./i.test(c.type)) throw new Error(`Unknown command type ${c.type}`);
  }
  const list = await readCommands(bucket);
  if (list.length + add.length > MAX_COMMANDS) throw new InboxFull(`The phone inbox is full (${MAX_COMMANDS} changes waiting)`);
  const made = add.map((c) => ({ id: crypto.randomUUID(), ...c, addedAt: now.toISOString() }) as Command);
  await write(bucket, COMMANDS_INBOX_KEY, [...list, ...made]);
  return made;
}

const STATUSES: CommandStatus[] = ["applied", "failed", "rejected"];

/** Takes the app's results: drops those commands from the inbox and records the results (newest last, capped). */
export async function acknowledge(bucket: R2Bucket, raw: unknown, now = new Date()): Promise<{ recorded: number; left: number } | null> {
  if (!Array.isArray(raw)) return null;
  const inbox = await readCommands(bucket);
  const byId = new Map(inbox.map((c) => [c.id, c]));
  const results = await readResults(bucket);
  const seen = new Set(results.map((r) => r.id));
  const done = new Set<string>();
  let recorded = 0;
  for (const r of raw.slice(0, 1000)) {
    if (!r || typeof r !== "object") continue;
    const { id, status, message } = r as { id?: unknown; status?: unknown; message?: unknown };
    if (typeof id !== "string" || !STATUSES.includes(status as CommandStatus)) continue;
    const c = byId.get(id);
    done.add(id);
    // Only commands that were waiting are recorded; a replayed ack of an old id changes nothing.
    if (!c || seen.has(id)) continue;
    seen.add(id);
    recorded++;
    results.push({
      id, type: c.type, summary: c.summary, status: status as CommandStatus,
      message: typeof message === "string" && message ? message.slice(0, 300) : undefined, at: now.toISOString(),
    });
  }
  const left = inbox.filter((c) => !done.has(c.id));
  if (left.length !== inbox.length) await write(bucket, COMMANDS_INBOX_KEY, left);
  // The phone deletes a staged file once it took it; whatever is left (a failed or rejected command) goes now.
  const staged = inbox.filter((c) => done.has(c.id)).flatMap((c) => stagedIdsOf(c.args));
  if (staged.length) await deleteStaged(bucket, staged).catch(() => {});
  if (recorded) await write(bucket, COMMANDS_RESULTS_KEY, results.slice(-MAX_RESULTS));
  return { recorded, left: left.length };
}

type Bucket = { BACKUP: R2Bucket };

/** Behind the app token (see index.ts). */
export const commands = new Hono<{ Bindings: Bucket }>();

/** Commands waiting for the app, oldest first. */
commands.get("/inbox", async (c) => c.json({ commands: await readCommands(c.env.BACKUP) }));

/** `{results: [{id, status: "applied"|"failed"|"rejected", message?}], timeZone?: "Europe/Rome"}` */
commands.post("/ack", async (c) => {
  let body: { results?: unknown; timeZone?: unknown };
  try {
    body = (await c.req.json()) as { results?: unknown; timeZone?: unknown };
  } catch {
    return c.json({ error: "Expected JSON {results: [{id, status, message?}]}" }, 400);
  }
  const r = await acknowledge(c.env.BACKUP, body?.results);
  const zone = cleanTimeZone(body?.timeZone);
  if (r && zone) await write(c.env.BACKUP, COMMANDS_DEVICE_KEY, { timeZone: zone, seenAt: new Date().toISOString() });
  if (!r) return c.json({ error: "Expected JSON {results: [{id, status, message?}]}" }, 400);
  return c.json(r);
});

/** A staged file of a waiting command (a photo Claude sent), for the phone to apply. */
commands.get("/files/:id", async (c) => {
  const id = c.req.param("id");
  if (!isStagedId(id)) return c.json({ error: "Not found" }, 404);
  const o = await c.env.BACKUP.get(STAGED_PREFIX + id);
  if (!o) return c.json({ error: "Not found" }, 404);
  return new Response(o.body, {
    headers: { "Content-Type": o.httpMetadata?.contentType ?? "application/octet-stream", "Content-Length": String(o.size), "Cache-Control": "no-store" },
  });
});

/** The phone took the staged file: it leaves R2 at once. */
commands.delete("/files/:id", async (c) => {
  const id = c.req.param("id");
  if (!isStagedId(id)) return c.json({ error: "Not found" }, 404);
  await deleteStaged(c.env.BACKUP, [id]);
  return c.json({ deleted: true });
});

/** The latest results, newest first (Settings › Claude can show them). */
commands.get("/results", async (c) => c.json({ results: (await readResults(c.env.BACKUP)).slice().reverse() }));
