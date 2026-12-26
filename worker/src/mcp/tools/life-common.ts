import { enqueueCommands, InboxFull, readCommands, readDevice, readResults, type Command, type CommandType } from "../../commands";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { limitProp, matches, norm } from "./backend";

/** Shared by the phone-section write tools: queueing commands, local times, resolving names to ids. */

/** Until the phone has reported its zone (it does with every ack), local times are shown for Andrea's usual zone. */
export const FALLBACK_ZONE = "Europe/Rome";

export async function zoneOf(ctx: ToolCtx): Promise<string> {
  return (await readDevice(ctx.env.BACKUP))?.timeZone ?? FALLBACK_ZONE;
}

/** "YYYY-MM-DD HH:MM" in `zone` for an ISO instant; the input unchanged if it does not parse. */
export function localTime(iso: unknown, zone: string): string | undefined {
  if (typeof iso !== "string" || !iso) return undefined;
  const t = Date.parse(iso);
  if (!Number.isFinite(t)) return iso;
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", {
    timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }).formatToParts(new Date(t)).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`;
}

export function localDay(iso: unknown, zone: string): string | undefined {
  return localTime(iso, zone)?.slice(0, 10);
}

export function todayIn(zone: string, now: Date): string {
  return localDay(now.toISOString(), zone)!;
}

/** The instant of a wall-clock day and "HH:MM" in `zone`; a time skipped by a daylight-saving change moves on. */
export function instantOf(day: string, time: string, zone: string): Date {
  const wall = Date.parse(`${day}T${time}:00Z`);
  const offset = (t: number) => Date.parse(localTime(new Date(t).toISOString(), zone)!.replace(" ", "T") + ":00Z") - t;
  return new Date(wall - offset(wall - offset(wall)));
}

export const NEXT_OPEN = "nowfrog applies it the next time Andrea opens the app (or brings it to the front); command_status shows whether it was applied.";

/** Queues one command for the phone and returns what the tools answer. */
export async function queue(ctx: ToolCtx, type: CommandType, args: Record<string, unknown>, summary: string, extra: Record<string, unknown> = {}) {
  const clean = Object.fromEntries(Object.entries(args).filter(([, v]) => v !== undefined));
  let made: Command[];
  try {
    made = await enqueueCommands(ctx.env.BACKUP, [{ type, args: clean, summary }], ctx.now);
  } catch (e) {
    if (e instanceof InboxFull) throw new ToolError(`${e.message}. Ask Andrea to open nowfrog so the phone applies them, then try again.`);
    throw e;
  }
  return { queued: true, command_id: made[0].id, will_do: summary, ...extra, note: NEXT_OPEN };
}

export async function pendingCommands(ctx: ToolCtx, prefix: string): Promise<Command[]> {
  return (await readCommands(ctx.env.BACKUP)).filter((c) => c.type.startsWith(prefix));
}

export interface Named {
  id: string;
  name: string;
  pending?: boolean;
}

/** An item by id, exact name, or a single fuzzy match; clear errors otherwise. */
export function resolve<T extends Named>(items: T[], ref: string, what: string, hint: string): T {
  const byId = items.find((i) => i.id.toLowerCase() === ref.toLowerCase());
  if (byId) return byId;
  const exact = items.filter((i) => norm(i.name) === norm(ref));
  if (exact.length === 1) return exact[0];
  const hits = exact.length > 1 ? exact : items.filter((i) => matches(ref, i.name));
  if (hits.length === 0) throw new ToolError(`No ${what} matching "${ref}". ${hint}`);
  if (hits.length > 1) {
    throw new ToolError(`Several ${what}s match "${ref}": ${hits.slice(0, 8).map((i) => `${i.name} (id ${i.id})`).join(", ")}. Pass the id.`);
  }
  return hits[0];
}

export const WEEKDAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];

/** "mon" → 2 (Calendar weekday numbers, 1 = Sunday). */
export function weekdayNumbers(list: string[] | undefined): number[] | undefined {
  if (!list?.length) return undefined;
  return [...new Set(list.map((d) => WEEKDAYS.indexOf(d.slice(0, 3).toLowerCase()) + 1))].filter((n) => n > 0).sort();
}

export const weekdaysProp = {
  type: "array" as const, maxItems: 7,
  items: { type: "string" as const, maxLength: 9, enum: ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] },
};
export const timeProp = { type: "string" as const, maxLength: 5, pattern: "^([01]\\d|2[0-3]):[0-5]\\d$", description: "HH:MM, 24 h, Andrea's local time" };
export const dateProp = (description: string) => ({ type: "string" as const, format: "date" as const, description });
export const colorProp = { type: "string" as const, maxLength: 7, pattern: "^#[0-9A-Fa-f]{6}$", description: "#RRGGBB" };

/** A decimal string with at most two decimals, from a JSON number. */
export function money(v: number): string {
  return (Math.round(v * 100) / 100).toFixed(2).replace(/\.00$/, "");
}

/** Amount writes need Finance amounts allowed (same switch as reading them). */
export function requireAmounts(ctx: ToolCtx, what: string): void {
  if (!ctx.settings.financeAmounts) {
    throw new ToolError(`${what} needs "Allow Siri & Claude to read amounts" in nowfrog → Settings → Claude.`);
  }
}

// MARK: command_status

const commandStatus: Tool = {
  name: "command_status",
  title: "Phone changes: status",
  description: "Shows the changes Claude queued for Andrea's phone (reminders, calendar, counters, subscriptions, finance, notes, voice memos, wardrobe, inventory, RSS read state, saved, photos, play sessions of games, music): which are still waiting for the app to open, and which were applied or failed (with the reason). Use it to confirm a change went through.",
  input: schema({
    section: { type: "string", maxLength: 40, description: "e.g. reminders, calendar, notes, music; omit for all" },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const sec = (t: string) => !a.section || t.split(".")[0].toLowerCase() === String(a.section).toLowerCase().replace(/\s+/g, "");
    const pending = (await readCommands(ctx.env.BACKUP)).filter((c) => sec(c.type));
    const results = (await readResults(ctx.env.BACKUP)).filter((r) => sec(r.type)).reverse();
    const device = await readDevice(ctx.env.BACKUP);
    return {
      phone_last_seen: device?.seenAt,
      waiting: pending.map((c) => ({ id: c.id, type: c.type, summary: c.summary, queued_at: c.addedAt })),
      results: results.slice(0, a.limit ?? 25).map((r) => ({ id: r.id, type: r.type, summary: r.summary, status: r.status, message: r.message, at: r.at })),
    };
  },
};

export const commonTools: Tool[] = [commandStatus];

// MARK: confirmed targets

/** The concrete item a confirm tool's pending action acts on: its id and a fingerprint of what Andrea was shown. */
export interface Pinned {
  id: string;
  fp: string;
}

/** What summarize() returns: the summary (with the id) and the pinned target stored in the pending action. */
export function pinned(summary: string, target: Pinned, extra: Record<string, unknown> = {}) {
  return { summary: `${summary} [id ${target.id}]`, args: { target, ...extra } };
}

/** The pinned item, only if it still exists with the same fingerprint. */
export function stillThere<T extends { id: string }>(items: T[], target: unknown, fp: (x: T) => string, what: string): T {
  const t = target as Partial<Pinned> | undefined;
  const x = typeof t?.id === "string" ? items.find((i) => i.id.toLowerCase() === t.id!.toLowerCase()) : undefined;
  if (!x || fp(x) !== t?.fp) throw new ToolError(`That ${what} changed or no longer exists since Andrea confirmed. Ask again.`);
  return x;
}
