import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema, type PropSchema } from "../validate";
import { limitProp, matches, num } from "./backend";
import {
  colorProp, dateProp, localDay, localTime, money, pendingCommands, pinned, queue, requireAmounts, resolve, stillThere, timeProp, todayIn,
  weekdayNumbers, weekdaysProp, zoneOf, type Named,
} from "./life-common";
import { listDocs, readDoc } from "./phone";

/**
 * Reminders, Calendar, Counters and Subscriptions: read from the latest phone backup (`Documents/<Section>/…`),
 * changed through the phone command inbox (see commands.ts). Not behind a Settings › Claude switch (only Finance,
 * Voice Memos, Wardrobe and Notes are); subscription amounts follow the Finance amounts switch.
 */

export const newId = () => crypto.randomUUID().toUpperCase();

/** The fingerprint of a named item: what Andrea saw when he confirmed. */
export const byName = (x: Named) => x.name;

export function changed(a: Record<string, unknown>, keys: string[]): void {
  if (!keys.some((k) => a[k] !== undefined)) throw new ToolError("Nothing to change: give at least one field.");
}

// MARK: Reminders

interface RList extends Named { color?: string }
interface RItem extends Named {
  listId: string;
  raw: any;
}

async function reminderData(ctx: ToolCtx): Promise<{ lists: RList[]; items: RItem[] }> {
  const keys = (await listDocs(ctx, "Reminders")).filter((k) => /^Reminders\/[^/]+\.json$/.test(k) && !k.endsWith("/lists.json"));
  const order = ((await readDoc<{ order?: string[] }>(ctx, "Reminders/lists.json"))?.order ?? []).map((x) => x.toLowerCase());
  const lists: RList[] = [];
  const items: RItem[] = [];
  for (const k of keys.slice(0, 200)) {
    const f = await readDoc<{ list?: any; reminders?: any[] }>(ctx, k);
    if (!f?.list?.id || typeof f.list.name !== "string") continue;
    lists.push({ id: f.list.id, name: f.list.name, color: f.list.colorHex });
    for (const r of Array.isArray(f.reminders) ? f.reminders : []) {
      if (typeof r?.id === "string" && typeof r.title === "string") items.push({ id: r.id, name: r.title, listId: f.list.id, raw: r });
    }
  }
  const rank = (id: string) => {
    const i = order.indexOf(id.toLowerCase());
    return i < 0 ? 1e6 : i;
  };
  lists.sort((a, b) => rank(a.id) - rank(b.id) || a.name.localeCompare(b.name));
  // What Claude created and the phone has not applied yet.
  for (const c of await pendingCommands(ctx, "reminders.")) {
    if (c.type === "reminders.list_create") lists.push({ id: String(c.args.listId), name: String(c.args.name), pending: true });
    if (c.type === "reminders.create") {
      items.push({ id: String(c.args.reminderId), name: String(c.args.title), listId: String(c.args.listId ?? lists[0]?.id ?? ""), pending: true, raw: { ...c.args, pending: true } });
    }
  }
  return { lists, items };
}

/** The stored RepeatRule (`{frequency: {weekly: {weekdays: [2]}}, end}`) in a few words. */
function repeatText(r: any): string | undefined {
  const f = r?.frequency;
  if (!f) return undefined;
  if (typeof f === "string") return f;
  const [k, v] = Object.entries(f)[0] ?? [];
  if (!k) return undefined;
  const val = v as any;
  if (k === "everyN") return `every ${val?.n} ${val?.unit}s`;
  if (k === "weekly" && Array.isArray(val?.weekdays) && val.weekdays.length) return `weekly (weekdays ${val.weekdays.join(",")}; 1 = Sunday)`;
  if (k === "monthly" && val?.day) return `monthly on day ${val.day}`;
  return k;
}

function dueOut(r: any, zone: string): string | undefined {
  if (r.pending) return r.due ? `${r.due.day}${r.due.time ? " " + r.due.time : ""}` : undefined;
  const d = r.due;
  if (!d?.date) return undefined;
  return d.hasTime ? localTime(d.date, zone) : localDay(d.date, zone);
}

const repeatProps: Record<string, PropSchema> = {
  repeat: { type: "string", enum: ["daily", "weekly", "monthly", "yearly", "every"], description: "Repeat; \"every\" needs repeat_every_n and repeat_every_unit" },
  repeat_weekdays: { ...weekdaysProp, description: "Weekly only: the days" },
  repeat_month_day: { type: "integer", minimum: 1, maximum: 31, description: "Monthly only: the day of the month" },
  repeat_every_n: { type: "integer", minimum: 1, maximum: 999 },
  repeat_every_unit: { type: "string", enum: ["day", "week", "month", "year"] },
  repeat_end: dateProp("Last day it may repeat on"),
};

function reminderRepeat(a: Record<string, any>): Record<string, unknown> | undefined {
  if (!a.repeat) {
    if (a.repeat_weekdays || a.repeat_month_day || a.repeat_every_n || a.repeat_every_unit || a.repeat_end) throw new ToolError("Give `repeat` too.");
    return undefined;
  }
  const r: Record<string, unknown> = { frequency: a.repeat };
  if (a.repeat === "weekly" && a.repeat_weekdays) r.weekdays = weekdayNumbers(a.repeat_weekdays);
  if (a.repeat === "monthly" && a.repeat_month_day) r.monthDay = a.repeat_month_day;
  if (a.repeat === "every") {
    if (!a.repeat_every_n || !a.repeat_every_unit) throw new ToolError("repeat \"every\" needs repeat_every_n and repeat_every_unit");
    r.unit = a.repeat_every_unit;
    r.n = a.repeat_every_n;
  }
  if (a.repeat_end) r.end = a.repeat_end;
  return r;
}

function reminderDue(a: Record<string, any>): Record<string, unknown> | undefined {
  if (a.due_time && !a.due_date) throw new ToolError("due_time needs due_date too");
  if (!a.due_date) return undefined;
  return a.due_time ? { day: a.due_date, time: a.due_time } : { day: a.due_date };
}

const listsHint = (lists: RList[]) => `Lists: ${lists.map((l) => l.name).join(", ") || "(none)"}`;

const reminderFields: Record<string, PropSchema> = {
  title: { type: "string", minLength: 1, maxLength: 300 },
  notes: { type: "string", maxLength: 5000 },
  list: { type: "string", maxLength: 100, description: "List name or id (default: the default list)" },
  due_date: dateProp("Day it is due, YYYY-MM-DD"),
  due_time: { ...timeProp, description: "Time it is due (HH:MM, Andrea's local time); the phone alerts at that time" },
  ...repeatProps,
  priority: { type: "string", enum: ["none", "low", "medium", "high"] },
  flagged: { type: "boolean" },
  subtasks: { type: "array", maxItems: 30, items: { type: "string", maxLength: 300 } },
  link: { type: "string", maxLength: 500, description: "A nowfrog:// or web link" },
};

function reminderOut(r: RItem, lists: RList[], zone: string) {
  const x = r.raw;
  return {
    id: r.id, title: r.name, list: lists.find((l) => l.id.toLowerCase() === r.listId.toLowerCase())?.name, due: dueOut(x, zone),
    repeat: r.pending ? (x.repeat ? x.repeat.frequency : undefined) : repeatText(x.repeat),
    priority: x.priority && x.priority !== "none" ? x.priority : undefined, flagged: x.flagged || undefined,
    completed: x.completedAt ? localTime(x.completedAt, zone) : undefined,
    notes: typeof x.notes === "string" && x.notes ? x.notes.slice(0, 300) : undefined,
    subtasks: Array.isArray(x.subtasks) && x.subtasks.length ? x.subtasks.map((s: any) => (typeof s === "string" ? s : `${s.done ? "[x]" : "[ ]"} ${s.title}`)) : undefined,
    pending: r.pending || undefined,
  };
}

const remindersList: Tool = {
  name: "reminders_list",
  title: "Reminders: list",
  description: "Andrea's reminders (to-dos) from nowfrog Reminders (latest phone backup): open ones by default, with list, due date/time (local), repeat, priority, flag, notes and subtasks; also the lists. Reminders Claude just created show pending: true. Use the ids with the other reminders_* tools.",
  input: schema({
    list: { type: "string", maxLength: 100 },
    query: { type: "string", maxLength: 100 },
    include_completed: { type: "boolean" },
    due_by: dateProp("Only reminders due on or before this day"),
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const zone = await zoneOf(ctx);
    const { lists, items } = await reminderData(ctx);
    const list = a.list ? resolve(lists, a.list, "list", listsHint(lists)) : null;
    const hits = items.filter((r) => (a.include_completed || !r.raw.completedAt) && (!list || r.listId.toLowerCase() === list.id.toLowerCase())
      && matches(a.query, r.name, r.raw.notes))
      .map((r) => reminderOut(r, lists, zone))
      .filter((r) => !a.due_by || (r.due && r.due.slice(0, 10) <= a.due_by));
    hits.sort((x, y) => (x.due ?? "9999").localeCompare(y.due ?? "9999"));
    return { time_zone: zone, total: hits.length, reminders: hits.slice(0, a.limit ?? 50), lists: lists.map((l) => ({ id: l.id, name: l.name, pending: l.pending })) };
  },
};

const remindersCreate: Tool = {
  name: "reminders_create",
  title: "Reminders: create",
  description: "Creates a reminder in nowfrog Reminders. Use for reminders, to-dos and things to remember to do, optionally at a date/time (the phone alerts at that time), repeating, in a list, with priority, flag, notes and subtasks. Not for notes (use create_note) or appointments (use calendar_create_event). Times are Andrea's local time.",
  input: schema(reminderFields, ["title"]),
  kind: "write",
  async run(ctx, a) {
    const { lists } = await reminderData(ctx);
    const list = a.list ? resolve(lists, a.list, "list", listsHint(lists)) : undefined;
    const due = reminderDue(a);
    const repeat = reminderRepeat(a);
    if (repeat && !due) throw new ToolError("A repeating reminder needs due_date");
    const id = newId();
    const args = {
      reminderId: id, listId: list?.id, title: a.title, notes: a.notes, due, repeat, priority: a.priority, flagged: a.flagged,
      subtasks: a.subtasks, link: a.link,
    };
    const when = due ? ` on ${due.day}${due.time ? " at " + due.time : ""}` : "";
    return queue(ctx, "reminders.create", args, `Create reminder “${a.title}”${when}${list ? ` in ${list.name}` : ""}${repeat ? `, repeating ${a.repeat}` : ""}`, { reminder_id: id });
  },
};

async function findReminder(ctx: ToolCtx, ref: string) {
  const d = await reminderData(ctx);
  return { ...d, r: resolve(d.items, ref, "reminder", "Use reminders_list (include_completed for done ones).") };
}

const remindersUpdate: Tool = {
  name: "reminders_update",
  title: "Reminders: edit",
  description: "Edits a reminder (by id or title): title, notes, list, due date/time, repeat, priority, flag, subtasks (replaces them), link. clear_due / clear_repeat / clear_link remove them. To tick it off use reminders_complete.",
  input: schema({
    reminder: { type: "string", maxLength: 300, description: "Reminder id or title" },
    ...reminderFields,
    clear_due: { type: "boolean" }, clear_repeat: { type: "boolean" }, clear_link: { type: "boolean" },
  }, ["reminder"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, Object.keys(reminderFields).concat(["clear_due", "clear_repeat", "clear_link"]));
    const { lists, r } = await findReminder(ctx, a.reminder);
    const list = a.list ? resolve(lists, a.list, "list", listsHint(lists)) : undefined;
    const args = {
      reminderId: r.id, listId: list?.id, title: a.title, notes: a.notes, due: reminderDue(a), clearDue: a.clear_due || undefined,
      repeat: reminderRepeat(a), clearRepeat: a.clear_repeat || undefined, priority: a.priority, flagged: a.flagged, subtasks: a.subtasks,
      link: a.link, clearLink: a.clear_link || undefined,
    };
    return queue(ctx, "reminders.update", args, `Edit reminder “${r.name}”`);
  },
};

const remindersComplete: Tool = {
  name: "reminders_complete",
  title: "Reminders: complete / reopen",
  description: "Ticks a reminder off (done: true, default) or reopens it (done: false). A repeating reminder moves on to its next occurrence, as in the app.",
  input: schema({ reminder: { type: "string", maxLength: 300, description: "Reminder id or title" }, done: { type: "boolean" } }, ["reminder"]),
  kind: "write",
  async run(ctx, a) {
    const { r } = await findReminder(ctx, a.reminder);
    const done = a.done ?? true;
    return queue(ctx, "reminders.complete", { reminderId: r.id, done }, `${done ? "Complete" : "Reopen"} reminder “${r.name}”`);
  },
};

const remindersDelete: Tool = {
  name: "reminders_delete",
  title: "Reminders: delete",
  description: "Prepares deleting a reminder (by id or title). Returns a pending action; it runs only through confirm_action after Andrea says yes. To mark it done use reminders_complete instead.",
  input: schema({ reminder: { type: "string", maxLength: 300 } }, ["reminder"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { r } = await findReminder(ctx, a.reminder);
    return pinned(`Delete reminder “${r.name}”`, { id: r.id, fp: byName(r) });
  },
  async run(ctx, a) {
    const r = stillThere((await reminderData(ctx)).items, a.target, byName, "reminder");
    return queue(ctx, "reminders.delete", { reminderId: r.id }, `Delete reminder “${r.name}”`);
  },
};

const remindersCreateList: Tool = {
  name: "reminders_create_list",
  title: "Reminders: create a list",
  description: "Creates a new reminders list (e.g. Groceries).",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 100 }, color: colorProp }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const id = newId();
    return queue(ctx, "reminders.list_create", { listId: id, name: a.name, colorHex: a.color }, `Create reminders list “${a.name}”`, { list_id: id });
  },
};

const remindersUpdateList: Tool = {
  name: "reminders_update_list",
  title: "Reminders: rename / recolour a list",
  description: "Renames or recolours a reminders list.",
  input: schema({ list: { type: "string", maxLength: 100 }, name: { type: "string", minLength: 1, maxLength: 100 }, color: colorProp }, ["list"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["name", "color"]);
    const { lists } = await reminderData(ctx);
    const l = resolve(lists, a.list, "list", listsHint(lists));
    return queue(ctx, "reminders.list_update", { listId: l.id, name: a.name, colorHex: a.color }, `Edit reminders list “${l.name}”`);
  },
};

const remindersDeleteList: Tool = {
  name: "reminders_delete_list",
  title: "Reminders: delete a list",
  description: "Prepares deleting a reminders list AND all its reminders. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ list: { type: "string", maxLength: 100 } }, ["list"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { lists, items } = await reminderData(ctx);
    const l = resolve(lists, a.list, "list", listsHint(lists));
    const n = items.filter((r) => r.listId.toLowerCase() === l.id.toLowerCase()).length;
    return pinned(`Delete the reminders list “${l.name}” and its ${n} reminder${n === 1 ? "" : "s"}`, { id: l.id, fp: byName(l) });
  },
  async run(ctx, a) {
    const l = stillThere((await reminderData(ctx)).lists, a.target, byName, "list");
    return queue(ctx, "reminders.list_delete", { listId: l.id }, `Delete reminders list “${l.name}”`);
  },
};

// MARK: Calendar

interface Cal extends Named { hidden?: boolean }
interface Ev extends Named { raw: any; calendarId: string }

async function calendarData(ctx: ToolCtx): Promise<{ calendars: Cal[]; events: Ev[] }> {
  const keys = (await listDocs(ctx, "Calendar")).filter((k) => /^Calendar\/[^/]+\.json$/.test(k) && !k.endsWith("/calendars.json"));
  const calendars: Cal[] = [];
  const events: Ev[] = [];
  for (const k of keys.slice(0, 100)) {
    const f = await readDoc<{ calendar?: any; events?: any[] }>(ctx, k);
    if (!f?.calendar?.id || typeof f.calendar.name !== "string") continue;
    calendars.push({ id: f.calendar.id, name: f.calendar.name, hidden: f.calendar.hidden || undefined });
    for (const e of Array.isArray(f.events) ? f.events : []) {
      if (typeof e?.id === "string" && typeof e.title === "string") events.push({ id: e.id, name: e.title, calendarId: f.calendar.id, raw: e });
    }
  }
  for (const c of await pendingCommands(ctx, "calendar.")) {
    if (c.type === "calendar.calendar_create") calendars.push({ id: String(c.args.calendarId), name: String(c.args.name), pending: true });
    if (c.type === "calendar.create") events.push({ id: String(c.args.eventId), name: String(c.args.title), calendarId: String(c.args.calendarId ?? ""), pending: true, raw: { ...c.args, pending: true } });
  }
  return { calendars, events };
}

function eventSpan(e: any, zone: string): { first: string; last: string; start?: string; end?: string; allDay: boolean } {
  if (e.pending) {
    return {
      first: e.startDay, last: e.endDay ?? e.startDay, allDay: !!e.allDay,
      start: e.allDay ? undefined : `${e.startDay} ${e.startTime ?? ""}`.trim(), end: e.allDay ? undefined : `${e.endDay ?? e.startDay} ${e.endTime ?? ""}`.trim(),
    };
  }
  const allDay = e.allDay === true || (e.allDay === undefined && typeof e.startDay === "string");
  if (allDay) return { first: e.startDay, last: e.endDay ?? e.startDay, allDay };
  const start = localTime(e.start, zone) ?? "";
  const end = localTime(e.end ?? e.start, zone) ?? start;
  return { first: start.slice(0, 10), last: end.slice(0, 10), start, end, allDay };
}

const calendarsHint = (c: Cal[]) => `Calendars: ${c.map((x) => x.name).join(", ") || "(none)"}`;

const calendarEvents: Tool = {
  name: "calendar_events",
  title: "Calendar: events",
  description: "Events in nowfrog's own Calendar (latest phone backup) between two days (default: today and the next 14 days), with local start/end, calendar, location, notes, alerts and repeat rule. Repeating events are listed once (their first occurrence) with the rule. Also lists the calendars.",
  input: schema({
    from: dateProp("First day (default today)"), to: dateProp("Last day (default from + 14 days)"),
    calendar: { type: "string", maxLength: 100 }, query: { type: "string", maxLength: 100 }, limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const zone = await zoneOf(ctx);
    const from = a.from ?? todayIn(zone, ctx.now);
    const to = a.to ?? new Date(Date.parse(from + "T12:00:00Z") + 14 * 86_400_000).toISOString().slice(0, 10);
    const { calendars, events } = await calendarData(ctx);
    const cal = a.calendar ? resolve(calendars, a.calendar, "calendar", calendarsHint(calendars)) : null;
    const out = events.filter((e) => (!cal || e.calendarId.toLowerCase() === cal.id.toLowerCase()) && matches(a.query, e.name, e.raw.location, e.raw.notes))
      .map((e) => ({ e, s: eventSpan(e.raw, zone) }))
      .filter(({ e, s }) => {
        if (!s.first || s.first > to) return false;
        const rep = e.raw.repeat;
        if (rep) return !rep.until || rep.until >= from;
        return s.last >= from;
      })
      .sort((x, y) => (x.s.start ?? x.s.first).localeCompare(y.s.start ?? y.s.first))
      .map(({ e, s }) => ({
        id: e.id, title: e.name, calendar: calendars.find((c) => c.id.toLowerCase() === e.calendarId.toLowerCase())?.name,
        all_day: s.allDay || undefined, start: s.allDay ? s.first : s.start, end: s.allDay ? s.last : s.end,
        location: e.raw.location || undefined, notes: typeof e.raw.notes === "string" && e.raw.notes ? e.raw.notes.slice(0, 300) : undefined,
        alerts_minutes_before: Array.isArray(e.raw.alerts) && e.raw.alerts.length ? e.raw.alerts.map((x: any) => (typeof x === "number" ? x : x?.minutesBefore)) : undefined,
        repeat: e.raw.repeat || undefined, pending: e.pending || undefined,
      }));
    return { time_zone: zone, from, to, total: out.length, events: out.slice(0, a.limit ?? 50), calendars: calendars.map((c) => ({ id: c.id, name: c.name, hidden: c.hidden, pending: c.pending })) };
  },
};

const eventFields: Record<string, PropSchema> = {
  title: { type: "string", minLength: 1, maxLength: 300 },
  date: dateProp("Start day, YYYY-MM-DD"),
  start_time: { ...timeProp, description: "Start time HH:MM local; omit for an all-day event" },
  end_date: dateProp("Last day (all-day) or end day (timed); default the start day"),
  end_time: { ...timeProp, description: "End time HH:MM local (default start + 1 h)" },
  all_day: { type: "boolean" },
  location: { type: "string", maxLength: 300 },
  notes: { type: "string", maxLength: 5000 },
  calendar: { type: "string", maxLength: 100, description: "Calendar name or id (default: the default calendar)" },
  alerts_minutes_before: { type: "array", maxItems: 5, items: { type: "integer", minimum: -10080, maximum: 40320 }, description: "Alerts, minutes before the start (all-day: before midnight, -540 = 09:00 that day)" },
  repeat: { type: "string", enum: ["day", "week", "month", "year"], description: "Repeats every day/week/month/year" },
  repeat_interval: { type: "integer", minimum: 1, maximum: 999, description: "Every N units (default 1)" },
  repeat_weekdays: { ...weekdaysProp, description: "Weekly: on these days" },
  repeat_until: dateProp("Last day it may repeat on"),
  repeat_count: { type: "integer", minimum: 1, maximum: 1000, description: "Number of occurrences" },
};

function eventRepeat(a: Record<string, any>): Record<string, unknown> | undefined {
  if (!a.repeat) {
    if (a.repeat_interval || a.repeat_weekdays || a.repeat_until || a.repeat_count) throw new ToolError("Give `repeat` too.");
    return undefined;
  }
  return Object.fromEntries(Object.entries({
    unit: a.repeat, interval: a.repeat_interval, weekdays: a.repeat === "week" ? weekdayNumbers(a.repeat_weekdays) : undefined,
    until: a.repeat_until, count: a.repeat_count,
  }).filter(([, v]) => v !== undefined));
}

function eventTimeArgs(a: Record<string, any>, creating: boolean): Record<string, unknown> {
  if (a.end_time && !a.start_time && creating) throw new ToolError("end_time needs start_time");
  if (a.end_date && a.date && a.end_date < a.date) throw new ToolError("The end day is before the start day");
  if ((!a.end_date || a.end_date === a.date) && a.start_time && a.end_time && a.end_time <= a.start_time) throw new ToolError("The end is before the start");
  const allDay = a.all_day ?? (creating ? !a.start_time : undefined);
  if (allDay === true && (a.start_time || a.end_time)) throw new ToolError("An all-day event has no start/end time");
  return { allDay, startDay: a.date, startTime: a.start_time, endDay: a.end_date, endTime: a.end_time };
}

const calendarCreate: Tool = {
  name: "calendar_create_event",
  title: "Calendar: create an event",
  description: "Creates an event (appointment, meeting, trip, birthday) in nowfrog's Calendar: timed (start_time) or all-day, with location, notes, alerts and repeat. Times are Andrea's local time; the phone schedules the alerts. For to-dos use reminders_create instead.",
  input: schema(eventFields, ["title", "date"]),
  kind: "write",
  async run(ctx, a) {
    const { calendars } = await calendarData(ctx);
    const cal = a.calendar ? resolve(calendars, a.calendar, "calendar", calendarsHint(calendars)) : undefined;
    const id = newId();
    const args = {
      eventId: id, calendarId: cal?.id, title: a.title, ...eventTimeArgs(a, true), location: a.location, notes: a.notes,
      alerts: a.alerts_minutes_before, repeat: eventRepeat(a),
    };
    return queue(ctx, "calendar.create", args, `Create event “${a.title}” on ${a.date}${a.start_time ? " at " + a.start_time : ""}`, { event_id: id });
  },
};

async function findEvent(ctx: ToolCtx, ref: string) {
  const d = await calendarData(ctx);
  return { ...d, e: resolve(d.events, ref, "event", "Use calendar_events (wider from/to) to find it.") };
}

const calendarUpdate: Tool = {
  name: "calendar_update_event",
  title: "Calendar: edit an event",
  description: "Edits an event (by id or title; a repeating event is changed for the whole series): title, day, times, all-day, location, notes, calendar, alerts, repeat (clear_repeat stops it repeating). Only the fields given change.",
  input: schema({ event: { type: "string", maxLength: 300, description: "Event id or title" }, ...eventFields, clear_repeat: { type: "boolean" } }, ["event"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, Object.keys(eventFields).concat(["clear_repeat"]));
    const { calendars, e } = await findEvent(ctx, a.event);
    const cal = a.calendar ? resolve(calendars, a.calendar, "calendar", calendarsHint(calendars)) : undefined;
    const args = {
      eventId: e.id, calendarId: cal?.id, title: a.title, ...eventTimeArgs(a, false), location: a.location, notes: a.notes,
      alerts: a.alerts_minutes_before, repeat: eventRepeat(a), clearRepeat: a.clear_repeat || undefined,
    };
    return queue(ctx, "calendar.update", args, `Edit event “${e.name}”`);
  },
};

const eventFp = (e: Ev) => JSON.stringify([e.name, e.raw.start ?? e.raw.startDay ?? null, e.raw.repeat ?? null]);

const calendarDelete: Tool = {
  name: "calendar_delete_event",
  title: "Calendar: delete an event",
  description: "Prepares deleting an event (a repeating one: the whole series). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ event: { type: "string", maxLength: 300 } }, ["event"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const zone = await zoneOf(ctx);
    const { e } = await findEvent(ctx, a.event);
    const s = eventSpan(e.raw, zone);
    return pinned(`Delete event “${e.name}” (${s.start ?? s.first}${e.raw.repeat ? ", every occurrence" : ""})`, { id: e.id, fp: eventFp(e) });
  },
  async run(ctx, a) {
    const e = stillThere((await calendarData(ctx)).events, a.target, eventFp, "event");
    return queue(ctx, "calendar.delete", { eventId: e.id }, `Delete event “${e.name}”`);
  },
};

const calendarCreateCal: Tool = {
  name: "calendar_create_calendar",
  title: "Calendar: create a calendar",
  description: "Creates a new calendar (e.g. Work) in nowfrog's Calendar.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 100 }, color: colorProp }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const id = newId();
    return queue(ctx, "calendar.calendar_create", { calendarId: id, name: a.name, colorHex: a.color }, `Create calendar “${a.name}”`, { calendar_id: id });
  },
};

const calendarUpdateCal: Tool = {
  name: "calendar_update_calendar",
  title: "Calendar: rename / recolour / hide a calendar",
  description: "Renames, recolours, hides or shows a calendar.",
  input: schema({ calendar: { type: "string", maxLength: 100 }, name: { type: "string", minLength: 1, maxLength: 100 }, color: colorProp, hidden: { type: "boolean" } }, ["calendar"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["name", "color", "hidden"]);
    const { calendars } = await calendarData(ctx);
    const c = resolve(calendars, a.calendar, "calendar", calendarsHint(calendars));
    return queue(ctx, "calendar.calendar_update", { calendarId: c.id, name: a.name, colorHex: a.color, hidden: a.hidden }, `Edit calendar “${c.name}”`);
  },
};

const calendarDeleteCal: Tool = {
  name: "calendar_delete_calendar",
  title: "Calendar: delete a calendar",
  description: "Prepares deleting a calendar AND all its events. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ calendar: { type: "string", maxLength: 100 } }, ["calendar"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { calendars, events } = await calendarData(ctx);
    const c = resolve(calendars, a.calendar, "calendar", calendarsHint(calendars));
    const n = events.filter((e) => e.calendarId.toLowerCase() === c.id.toLowerCase()).length;
    return pinned(`Delete the calendar “${c.name}” and its ${n} event${n === 1 ? "" : "s"}`, { id: c.id, fp: byName(c) });
  },
  async run(ctx, a) {
    const c = stillThere((await calendarData(ctx)).calendars, a.target, byName, "calendar");
    return queue(ctx, "calendar.calendar_delete", { calendarId: c.id }, `Delete calendar “${c.name}”`);
  },
};

// MARK: Counters

interface Cnt extends Named { raw: any }

async function counterData(ctx: ToolCtx): Promise<Cnt[]> {
  const keys = (await listDocs(ctx, "Counters")).filter((k) => /^Counters\/[^/]+\.json$/.test(k));
  const out: Cnt[] = [];
  for (const k of keys.slice(0, 200)) {
    const c = await readDoc<any>(ctx, k);
    if (typeof c?.id === "string" && typeof c.name === "string") out.push({ id: c.id, name: c.name, raw: c });
  }
  for (const c of await pendingCommands(ctx, "counters.create")) {
    out.push({ id: String(c.args.counterId), name: String(c.args.name), pending: true, raw: { ...c.args, events: [] } });
  }
  return out;
}

async function findCounter(ctx: ToolCtx, ref: string): Promise<Cnt> {
  return resolve(await counterData(ctx), ref, "counter", "Use counters_list.");
}

const countersList: Tool = {
  name: "counters_list",
  title: "Counters: list",
  description: "Andrea's counters (tallies such as glasses of water, push-ups) from the latest phone backup: today's total, all-time total, daily goal, archived.",
  input: schema({ query: { type: "string", maxLength: 100 }, include_archived: { type: "boolean" } }),
  kind: "read",
  async run(ctx, a) {
    const zone = await zoneOf(ctx);
    const today = todayIn(zone, ctx.now);
    const list = (await counterData(ctx)).filter((c) => (a.include_archived || !c.raw.archived) && matches(a.query, c.name));
    return {
      counters: list.map((c) => {
        const ev = (Array.isArray(c.raw.events) ? c.raw.events : []) as { at: string; delta: number }[];
        return {
          id: c.id, name: c.name, today: ev.filter((e) => localDay(e.at, zone) === today).reduce((s, e) => s + (num(e.delta) ?? 0), 0),
          total: ev.reduce((s, e) => s + (num(e.delta) ?? 0), 0), daily_goal: c.raw.dailyGoal ?? undefined, archived: c.raw.archived || undefined,
          last_at: ev.length ? localTime(ev.map((e) => e.at).sort().pop(), zone) : undefined, pending: c.pending || undefined,
        };
      }),
    };
  },
};

const countersAdd: Tool = {
  name: "counters_add",
  title: "Counters: increment / decrement",
  description: "Adds to a counter (default +1); a negative amount decrements it. E.g. \"I drank 2 glasses of water\" → amount 2.",
  input: schema({ counter: { type: "string", maxLength: 100, description: "Counter name or id" }, amount: { type: "integer", minimum: -1000, maximum: 1000 } }, ["counter"]),
  kind: "write",
  async run(ctx, a) {
    const delta = a.amount ?? 1;
    if (delta === 0) throw new ToolError("amount must not be 0");
    const c = await findCounter(ctx, a.counter);
    return queue(ctx, "counters.add", { counterId: c.id, delta }, `${delta > 0 ? "Add" : "Subtract"} ${Math.abs(delta)} ${delta > 0 ? "to" : "from"} “${c.name}”`);
  },
};

const countersSet: Tool = {
  name: "counters_set",
  title: "Counters: set today's total",
  description: "Sets a counter's total for today (the phone adds the difference).",
  input: schema({ counter: { type: "string", maxLength: 100 }, today_total: { type: "integer", minimum: 0, maximum: 1_000_000 } }, ["counter", "today_total"]),
  kind: "write",
  async run(ctx, a) {
    const c = await findCounter(ctx, a.counter);
    return queue(ctx, "counters.set", { counterId: c.id, todayTotal: a.today_total }, `Set “${c.name}” to ${a.today_total} today`);
  },
};

const counterFields: Record<string, PropSchema> = {
  name: { type: "string", minLength: 1, maxLength: 100 },
  symbol: { type: "string", maxLength: 60, pattern: "^[a-z0-9.]+$", description: "SF Symbol name, e.g. drop.fill" },
  color: colorProp,
  daily_goal: { type: "integer", minimum: 1, maximum: 1_000_000 },
};

const countersCreate: Tool = {
  name: "counters_create",
  title: "Counters: create",
  description: "Creates a new counter (tally), optionally with a daily goal.",
  input: schema(counterFields, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const id = newId();
    return queue(ctx, "counters.create", { counterId: id, name: a.name, symbol: a.symbol, colorHex: a.color, dailyGoal: a.daily_goal }, `Create counter “${a.name}”`, { counter_id: id });
  },
};

const countersUpdate: Tool = {
  name: "counters_update",
  title: "Counters: edit / archive",
  description: "Renames a counter, changes its symbol, colour or daily goal (clear_daily_goal removes it), or archives / unarchives it.",
  input: schema({ counter: { type: "string", maxLength: 100 }, ...counterFields, clear_daily_goal: { type: "boolean" }, archived: { type: "boolean" } }, ["counter"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, Object.keys(counterFields).concat(["clear_daily_goal", "archived"]));
    const c = await findCounter(ctx, a.counter);
    const out: unknown[] = [];
    if (["name", "symbol", "color", "daily_goal", "clear_daily_goal"].some((k) => a[k] !== undefined)) {
      out.push(await queue(ctx, "counters.update", {
        counterId: c.id, name: a.name, symbol: a.symbol, colorHex: a.color, dailyGoal: a.daily_goal, clearDailyGoal: a.clear_daily_goal || undefined,
      }, `Edit counter “${c.name}”`));
    }
    if (a.archived !== undefined) {
      out.push(await queue(ctx, "counters.archive", { counterId: c.id, archived: a.archived }, `${a.archived ? "Archive" : "Unarchive"} counter “${c.name}”`));
    }
    return out.length === 1 ? out[0] : { queued: out };
  },
};

const countersDelete: Tool = {
  name: "counters_delete",
  title: "Counters: delete",
  description: "Prepares deleting a counter and its history. Returns a pending action; it runs only through confirm_action after Andrea says yes. (counters_update archived: true hides it instead.)",
  input: schema({ counter: { type: "string", maxLength: 100 } }, ["counter"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const c = await findCounter(ctx, a.counter);
    return pinned(`Delete counter “${c.name}” and its history`, { id: c.id, fp: byName(c) });
  },
  async run(ctx, a) {
    const c = stillThere(await counterData(ctx), a.target, byName, "counter");
    return queue(ctx, "counters.delete", { counterId: c.id }, `Delete counter “${c.name}”`);
  },
};

// MARK: Subscriptions

interface Sub extends Named { raw: any }

async function subscriptionData(ctx: ToolCtx): Promise<Sub[]> {
  const f = await readDoc<{ subscriptions?: any[] }>(ctx, "Subscriptions/subscriptions.json");
  const out: Sub[] = (Array.isArray(f?.subscriptions) ? f!.subscriptions! : [])
    .filter((s) => typeof s?.id === "string" && typeof s.name === "string").map((s) => ({ id: s.id, name: s.name, raw: s }));
  for (const c of await pendingCommands(ctx, "subscriptions.create")) {
    out.push({ id: String(c.args.subscriptionId), name: String(c.args.name), pending: true, raw: c.args });
  }
  return out;
}

async function findSubscription(ctx: ToolCtx, ref: string): Promise<Sub> {
  return resolve(await subscriptionData(ctx), ref, "subscription", "Use subscriptions_list.");
}

const subscriptionsList: Tool = {
  name: "subscriptions_list",
  title: "Subscriptions: list",
  description: "Andrea's subscriptions (streaming, software, gym…) from the latest phone backup: cycle, next renewal, reminder days, category, active. Amounts appear only if he allowed \"Siri & Claude to read amounts\".",
  input: schema({ query: { type: "string", maxLength: 100 }, include_inactive: { type: "boolean" } }),
  kind: "read",
  async run(ctx, a) {
    const zone = await zoneOf(ctx);
    const amounts = ctx.settings.financeAmounts;
    const list = (await subscriptionData(ctx)).filter((s) => (a.include_inactive || s.raw.active !== false) && matches(a.query, s.name, s.raw.category));
    return {
      amounts_shown: amounts,
      subscriptions: list.map((s) => ({
        id: s.id, name: s.name, amount: amounts ? num(s.raw.amount) : undefined, currency: amounts ? s.raw.currency : undefined,
        cycle: s.raw.cycle, next_renewal: s.pending ? s.raw.nextRenewalDay : localDay(s.raw.nextRenewal, zone),
        remind_days_before: s.raw.remindDaysBefore, category: s.raw.category || undefined, active: s.raw.active !== false,
        payment_account: s.raw.paymentAccount || undefined, notes: s.raw.notes || undefined, pending: s.pending || undefined,
      })).sort((x, y) => String(x.next_renewal ?? "").localeCompare(String(y.next_renewal ?? ""))),
    };
  },
};

const subFields: Record<string, PropSchema> = {
  name: { type: "string", minLength: 1, maxLength: 100 },
  amount: { type: "number", minimum: 0, maximum: 1_000_000, description: "Price per cycle (needs the amounts permission)" },
  currency: { type: "string", maxLength: 3, pattern: "^[A-Z]{3}$", description: "ISO code, default EUR" },
  cycle: { type: "string", maxLength: 20, pattern: "^(weekly|monthly|quarterly|yearly|every-[1-9]\\d{0,2}-months)$", description: "weekly, monthly, quarterly, yearly or every-N-months" },
  start_date: dateProp("First payment day"),
  next_renewal: dateProp("Next renewal day"),
  remind_days_before: { type: "integer", minimum: 0, maximum: 60 },
  category: { type: "string", maxLength: 60 },
  notes: { type: "string", maxLength: 2000 },
  active: { type: "boolean" },
  payment_account: { type: "string", maxLength: 100 },
};

function subArgs(ctx: ToolCtx, a: Record<string, any>): Record<string, unknown> {
  if (a.amount !== undefined) requireAmounts(ctx, "Setting a subscription's amount");
  return {
    name: a.name, amount: a.amount !== undefined ? money(a.amount) : undefined, currency: a.currency, cycle: a.cycle, startDay: a.start_date,
    nextRenewalDay: a.next_renewal, remindDaysBefore: a.remind_days_before, category: a.category, notes: a.notes, active: a.active,
    paymentAccount: a.payment_account,
  };
}

const subscriptionsCreate: Tool = {
  name: "subscriptions_create",
  title: "Subscriptions: add",
  description: "Adds a subscription (a recurring payment such as Netflix) to nowfrog Subscriptions; the phone reminds Andrea before renewals. The amount needs the amounts permission.",
  input: schema(subFields, ["name", "cycle"]),
  kind: "write",
  async run(ctx, a) {
    const args = subArgs(ctx, a);
    const id = newId();
    return queue(ctx, "subscriptions.create", { subscriptionId: id, ...args }, `Add subscription “${a.name}” (${a.cycle})`, { subscription_id: id });
  },
};

const subscriptionsUpdate: Tool = {
  name: "subscriptions_update",
  title: "Subscriptions: edit",
  description: "Edits a subscription (by id or name): price (needs the amounts permission), cycle, renewal day, reminder, category, notes, payment account, or pauses it (active: false).",
  input: schema({ subscription: { type: "string", maxLength: 100 }, ...subFields }, ["subscription"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, Object.keys(subFields));
    const args = subArgs(ctx, a);
    const s = await findSubscription(ctx, a.subscription);
    return queue(ctx, "subscriptions.update", { subscriptionId: s.id, ...args }, `Edit subscription “${s.name}”`);
  },
};

const subscriptionsDelete: Tool = {
  name: "subscriptions_delete",
  title: "Subscriptions: delete",
  description: "Prepares deleting a subscription. Returns a pending action; it runs only through confirm_action after Andrea says yes. (subscriptions_update active: false pauses it instead.)",
  input: schema({ subscription: { type: "string", maxLength: 100 } }, ["subscription"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const s = await findSubscription(ctx, a.subscription);
    return pinned(`Delete subscription “${s.name}”`, { id: s.id, fp: byName(s) });
  },
  async run(ctx, a) {
    const s = stillThere(await subscriptionData(ctx), a.target, byName, "subscription");
    return queue(ctx, "subscriptions.delete", { subscriptionId: s.id }, `Delete subscription “${s.name}”`);
  },
};

const countersUndo: Tool = {
  name: "counters_undo",
  title: "Counters: undo the last change",
  description: "Undoes a counter's last change (the app's \"Undo Last\"), e.g. after a mistaken +1.",
  input: schema({ counter: { type: "string", maxLength: 100 } }, ["counter"]),
  kind: "write",
  async run(ctx, a) {
    const c = await findCounter(ctx, a.counter);
    return queue(ctx, "counters.undo", { counterId: c.id }, `Undo the last change of “${c.name}”`);
  },
};

const calendarDeleteOccurrence: Tool = {
  name: "calendar_delete_occurrence",
  title: "Calendar: delete one occurrence",
  description: "Prepares deleting ONE occurrence (the given day) of a repeating event, keeping the rest of the series (the app's \"Delete This Event Only\"). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ event: { type: "string", maxLength: 300 }, date: dateProp("The occurrence's day") }, ["event", "date"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { e } = await findEvent(ctx, a.event);
    if (!e.raw.repeat) throw new ToolError(`“${e.name}” does not repeat: use calendar_delete_event.`);
    return pinned(`Delete the ${a.date} occurrence of “${e.name}” (the rest of the series stays)`, { id: e.id, fp: eventFp(e) }, { day: a.date });
  },
  async run(ctx, a) {
    const e = stillThere((await calendarData(ctx)).events, a.target, eventFp, "event");
    return queue(ctx, "calendar.occurrence_delete", { eventId: e.id, day: a.day }, `Delete the ${a.day} occurrence of “${e.name}”`);
  },
};

export const lifeTools: Tool[] = [
  remindersList, remindersCreate, remindersUpdate, remindersComplete, remindersDelete, remindersCreateList, remindersUpdateList, remindersDeleteList,
  calendarEvents, calendarCreate, calendarUpdate, calendarDelete, calendarCreateCal, calendarUpdateCal, calendarDeleteCal,
  countersList, countersAdd, countersSet, countersUndo, calendarDeleteOccurrence, countersCreate, countersUpdate, countersDelete,
  subscriptionsList, subscriptionsCreate, subscriptionsUpdate, subscriptionsDelete,
];
