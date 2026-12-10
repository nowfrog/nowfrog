import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { admin, call, connect, putBackupFile, tool } from "./mcp-helpers";

const LIST = "11111111-1111-4111-8111-111111111111";
const WORK = "22222222-2222-4222-8222-222222222222";
const R_MILK = "aaaaaaaa-0000-4000-8000-000000000001";
const R_DONE = "aaaaaaaa-0000-4000-8000-000000000002";
const CAL = "33333333-3333-4333-8333-333333333333";
const EV = "bbbbbbbb-0000-4000-8000-000000000001";
const CNT = "cccccccc-0000-4000-8000-000000000001";
const SUB = "dddddddd-0000-4000-8000-000000000001";

let access = "";

async function seed() {
  await putBackupFile(`Reminders/${LIST}.json`, JSON.stringify({
    list: { id: LIST, name: "Personal", colorHex: "#3D7BFF", symbol: "list.bullet", order: 0 },
    reminders: [
      { id: R_MILK, listId: LIST, title: "Buy milk", notes: "semi-skimmed", due: { date: "2026-12-11T08:00:00Z", hasTime: true }, priority: "high", flagged: true, subtasks: [], createdAt: "2026-12-01T09:00:00Z", order: 0 },
      { id: R_DONE, listId: LIST, title: "Old task", completedAt: "2026-12-02T09:00:00Z", createdAt: "2026-12-01T09:00:00Z" },
    ],
  }));
  await putBackupFile(`Reminders/${WORK}.json`, JSON.stringify({ list: { id: WORK, name: "Work" }, reminders: [] }));
  await putBackupFile("Reminders/lists.json", JSON.stringify({ order: [LIST, WORK] }));
  await putBackupFile(`Calendar/${CAL}.json`, JSON.stringify({
    calendar: { id: CAL, name: "Personal", colorHex: "#FF453A" },
    events: [{ id: EV, calendarId: CAL, title: "Dentist", location: "Via Roma 1", notes: "", allDay: false, start: "2026-12-12T09:00:00Z", end: "2026-12-12T10:00:00Z", timeZone: "Europe/Rome", alerts: [{ minutesBefore: 30 }], createdAt: "2026-12-01T09:00:00Z" }],
  }));
  await putBackupFile(`Counters/${CNT}.json`, JSON.stringify({
    id: CNT, name: "Water", symbol: "drop", colorHex: "#5E5CE6", archived: false, dailyGoal: 8, createdAt: "2026-12-01T09:00:00Z",
    events: [{ at: "2026-12-10T07:00:00Z", delta: 1 }, { at: "2026-12-10T08:00:00Z", delta: 2 }, { at: "2026-12-09T08:00:00Z", delta: 5 }],
  }));
  await putBackupFile("Subscriptions/subscriptions.json", JSON.stringify({
    subscriptions: [{ id: SUB, name: "Netflix", amount: 12.99, currency: "EUR", cycle: "monthly", startDate: "2025-01-05T00:00:00Z", nextRenewal: "2026-12-05T00:00:00Z", remindDaysBefore: 2, category: "Streaming", notes: "", active: true }],
  }));
}

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

async function lastCommand() {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

async function confirm(pending: any) {
  expect(pending.pending).toBe(true);
  const before = (await readCommands(env.BACKUP)).length;
  expect((await lastCommand())?.type ?? "").not.toMatch(/delete/);
  const out = data(await tool(access, "confirm_action", { action_id: pending.action_id }));
  expect(await readCommands(env.BACKUP)).toHaveLength(before + 1);
  return out;
}

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete([COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, "commands/device.json"]);
  await seed();
  access = (await connect()).access_token;
  await admin("PUT", "/connector/settings", { sections: { finance: false }, financeAmounts: false });
});

describe("phone tools need a Claude grant", () => {
  it("refuses without a token", async () => {
    const r = await call("/mcp", { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "reminders_create", arguments: { title: "x" } } }) });
    expect(r.status).toBe(401);
  });
});

describe("reminders", () => {
  it("lists open reminders with local times and the lists", async () => {
    const r = data(await tool(access, "reminders_list"));
    expect(r.lists.map((l: any) => l.name)).toEqual(["Personal", "Work"]);
    expect(r.reminders).toHaveLength(1);
    expect(r.reminders[0]).toMatchObject({ id: R_MILK, title: "Buy milk", list: "Personal", due: "2026-12-11 09:00", priority: "high", flagged: true });
    const all = data(await tool(access, "reminders_list", { include_completed: true }));
    expect(all.reminders).toHaveLength(2);
  });

  it("creates a reminder with date, time, repeat, list, priority and notes", async () => {
    const r = data(await tool(access, "reminders_create", {
      title: "Call mum", due_date: "2026-12-14", due_time: "18:30", list: "work", priority: "medium", notes: "about Xmas",
      repeat: "weekly", repeat_weekdays: ["mon", "fri"], repeat_end: "2027-03-01", flagged: true, subtasks: ["ask about dinner"],
    }));
    expect(r.queued).toBe(true);
    const c = await lastCommand();
    expect(c.type).toBe("reminders.create");
    expect(c.args).toEqual({
      reminderId: r.reminder_id, listId: WORK, title: "Call mum", notes: "about Xmas", due: { day: "2026-12-14", time: "18:30" },
      repeat: { frequency: "weekly", weekdays: [2, 6], end: "2027-03-01" }, priority: "medium", flagged: true, subtasks: ["ask about dinner"],
    });
    expect(c.id).toBe(r.command_id);
    expect(c.summary).toMatch(/Call mum/);
    // The new reminder is visible (pending) and can be changed before the phone applies it.
    const list = data(await tool(access, "reminders_list", { query: "mum" }));
    expect(list.reminders[0]).toMatchObject({ id: r.reminder_id, pending: true });
    data(await tool(access, "reminders_complete", { reminder: "Call mum" }));
    expect((await lastCommand()).args).toEqual({ reminderId: r.reminder_id, done: true });
  });

  it("validates the input", async () => {
    expect(err(await tool(access, "reminders_create", { title: "x", due_time: "25:00" }))).toMatch(/due_time/);
    expect(err(await tool(access, "reminders_create", { title: "x", due_time: "10:00" }))).toMatch(/due_date/);
    expect(err(await tool(access, "reminders_create", { title: "x", list: "Nope" }))).toMatch(/No list/);
    expect(err(await tool(access, "reminders_create", { title: "x", repeat: "every" }))).toMatch(/repeat_every/);
    expect(err(await tool(access, "reminders_create", { due_date: "2026-12-14" }))).toMatch(/title/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("edits, completes and clears fields", async () => {
    data(await tool(access, "reminders_update", { reminder: "milk", title: "Buy oat milk", clear_due: true, list: "Work", priority: "none" }));
    expect((await lastCommand()).args).toEqual({ reminderId: R_MILK, title: "Buy oat milk", clearDue: true, listId: WORK, priority: "none" });
    data(await tool(access, "reminders_complete", { reminder: R_DONE, done: false }));
    expect((await lastCommand())).toMatchObject({ type: "reminders.complete", args: { reminderId: R_DONE, done: false } });
  });

  it("deletes only after confirmation", async () => {
    const p = data(await tool(access, "reminders_delete", { reminder: "Buy milk" }));
    expect(p.will_do).toMatch(/Buy milk/);
    await confirm(p);
    expect(await lastCommand()).toMatchObject({ type: "reminders.delete", args: { reminderId: R_MILK } });
  });

  it("manages lists", async () => {
    const r = data(await tool(access, "reminders_create_list", { name: "Groceries", color: "#00FF00" }));
    expect((await lastCommand()).args).toEqual({ listId: r.list_id, name: "Groceries", colorHex: "#00FF00" });
    data(await tool(access, "reminders_update_list", { list: "Work", name: "Office" }));
    expect((await lastCommand()).args).toEqual({ listId: WORK, name: "Office" });
    const p = data(await tool(access, "reminders_delete_list", { list: "Work" }));
    await confirm(p);
    expect(await lastCommand()).toMatchObject({ type: "reminders.list_delete", args: { listId: WORK } });
  });
});

describe("calendar", () => {
  it("lists events in a window with local times", async () => {
    const r = data(await tool(access, "calendar_events", { from: "2026-12-10", to: "2026-12-20" }));
    expect(r.events).toHaveLength(1);
    expect(r.events[0]).toMatchObject({ id: EV, title: "Dentist", calendar: "Personal", start: "2026-12-12 10:00", end: "2026-12-12 11:00", location: "Via Roma 1", alerts_minutes_before: [30] });
    expect(data(await tool(access, "calendar_events", { from: "2027-01-01", to: "2027-01-10" })).events).toHaveLength(0);
  });

  it("creates timed and all-day events", async () => {
    const r = data(await tool(access, "calendar_create_event", {
      title: "Team dinner", date: "2026-12-18", start_time: "20:00", end_time: "23:00", location: "Trattoria", alerts_minutes_before: [60, 15],
      repeat: "week", repeat_interval: 2, repeat_count: 3,
    }));
    expect((await lastCommand()).args).toEqual({
      eventId: r.event_id, title: "Team dinner", allDay: false, startDay: "2026-12-18", startTime: "20:00", endTime: "23:00", location: "Trattoria",
      alerts: [60, 15], repeat: { unit: "week", interval: 2, count: 3 },
    });
    const d = data(await tool(access, "calendar_create_event", { title: "Holiday", date: "2026-12-24", end_date: "2026-12-26", calendar: "Personal" }));
    expect((await lastCommand()).args).toEqual({ eventId: d.event_id, title: "Holiday", allDay: true, startDay: "2026-12-24", endDay: "2026-12-26", calendarId: CAL });
    expect(err(await tool(access, "calendar_create_event", { title: "x", date: "2026-12-24", end_date: "2026-12-20" }))).toMatch(/end/);
  });

  it("edits and deletes (with confirmation)", async () => {
    data(await tool(access, "calendar_update_event", { event: "Dentist", start_time: "11:00", end_time: "12:00", notes: "bring x-rays" }));
    expect((await lastCommand()).args).toEqual({ eventId: EV, startTime: "11:00", endTime: "12:00", notes: "bring x-rays" });
    const p = data(await tool(access, "calendar_delete_event", { event: EV }));
    expect(p.will_do).toMatch(/Dentist/);
    await confirm(p);
    expect(await lastCommand()).toMatchObject({ type: "calendar.delete", args: { eventId: EV } });
  });

  it("manages calendars", async () => {
    const r = data(await tool(access, "calendar_create_calendar", { name: "Work" }));
    expect((await lastCommand()).args).toEqual({ calendarId: r.calendar_id, name: "Work" });
    data(await tool(access, "calendar_update_calendar", { calendar: "Personal", hidden: true }));
    expect((await lastCommand()).args).toEqual({ calendarId: CAL, hidden: true });
    await confirm(data(await tool(access, "calendar_delete_calendar", { calendar: "Personal" })));
    expect((await lastCommand()).type).toBe("calendar.calendar_delete");
  });
});

describe("counters", () => {
  it("lists with today's total", async () => {
    const r = data(await tool(access, "counters_list"));
    expect(r.counters[0]).toMatchObject({ id: CNT, name: "Water", daily_goal: 8, total: 8 });
    expect(typeof r.counters[0].today).toBe("number");
  });

  it("increments, decrements, sets, creates, edits and deletes", async () => {
    data(await tool(access, "counters_add", { counter: "water" }));
    expect((await lastCommand())).toMatchObject({ type: "counters.add", args: { counterId: CNT, delta: 1 } });
    data(await tool(access, "counters_add", { counter: "water", amount: -2 }));
    expect((await lastCommand()).args).toEqual({ counterId: CNT, delta: -2 });
    expect(err(await tool(access, "counters_add", { counter: "water", amount: 0 }))).toMatch(/0/);
    data(await tool(access, "counters_set", { counter: "Water", today_total: 6 }));
    expect((await lastCommand())).toMatchObject({ type: "counters.set", args: { counterId: CNT, todayTotal: 6 } });
    const c = data(await tool(access, "counters_create", { name: "Push-ups", daily_goal: 50 }));
    expect((await lastCommand()).args).toEqual({ counterId: c.counter_id, name: "Push-ups", dailyGoal: 50 });
    data(await tool(access, "counters_update", { counter: "Water", clear_daily_goal: true, archived: true }));
    const cmds = (await readCommands(env.BACKUP)).slice(-2);
    expect(cmds.map((x) => x.type)).toEqual(["counters.update", "counters.archive"]);
    await confirm(data(await tool(access, "counters_delete", { counter: "Water" })));
    expect(await lastCommand()).toMatchObject({ type: "counters.delete", args: { counterId: CNT } });
  });
});

describe("subscriptions", () => {
  it("hides amounts unless allowed", async () => {
    const r = data(await tool(access, "subscriptions_list"));
    expect(r.subscriptions[0]).toMatchObject({ id: SUB, name: "Netflix", cycle: "monthly", next_renewal: "2026-12-05" });
    expect(r.subscriptions[0].amount).toBeUndefined();
    expect(JSON.stringify(r)).not.toMatch(/12\.99/);
    await admin("PUT", "/connector/settings", { financeAmounts: true });
    const a = data(await tool(access, "subscriptions_list"));
    expect(a.subscriptions[0].amount).toBe(12.99);
  });

  it("creates and edits; amounts need the permission", async () => {
    expect(err(await tool(access, "subscriptions_create", { name: "Spotify", cycle: "monthly", amount: 10.99 }))).toMatch(/amounts/);
    const r = data(await tool(access, "subscriptions_create", { name: "Spotify", cycle: "monthly", next_renewal: "2026-12-20" }));
    expect((await lastCommand()).args).toEqual({ subscriptionId: r.subscription_id, name: "Spotify", cycle: "monthly", nextRenewalDay: "2026-12-20" });
    await admin("PUT", "/connector/settings", { financeAmounts: true });
    data(await tool(access, "subscriptions_update", { subscription: "Netflix", amount: 13.99, cycle: "every-2-months", active: false }));
    expect((await lastCommand()).args).toEqual({ subscriptionId: SUB, amount: "13.99", cycle: "every-2-months", active: false });
    await confirm(data(await tool(access, "subscriptions_delete", { subscription: "Netflix" })));
    expect(await lastCommand()).toMatchObject({ type: "subscriptions.delete", args: { subscriptionId: SUB } });
  });
});

describe("confirmed deletes act on the item Andrea confirmed", () => {
  const R_OTHER = "aaaaaaaa-0000-4000-8000-000000000003";

  async function rewriteReminders(reminders: any[]) {
    await putBackupFile(`Reminders/${LIST}.json`, JSON.stringify({ list: { id: LIST, name: "Personal" }, reminders }));
  }

  it("a same-named item added after the confirmation is not touched", async () => {
    const p = data(await tool(access, "reminders_delete", { reminder: "Buy milk" }));
    expect(p.will_do).toContain(R_MILK);
    await rewriteReminders([{ id: R_MILK, title: "Buy milk" }, { id: R_OTHER, title: "Buy milk" }]);
    await confirm(p);
    expect((await lastCommand()).args).toEqual({ reminderId: R_MILK });
  });

  it("fails if the confirmed item was renamed meanwhile", async () => {
    const p = data(await tool(access, "reminders_delete", { reminder: "Buy milk" }));
    await rewriteReminders([{ id: R_MILK, title: "Buy bread" }, { id: R_OTHER, title: "Buy milk" }]);
    const r = await tool(access, "confirm_action", { action_id: p.action_id });
    expect(err(r)).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("fails cleanly if the confirmed item is gone", async () => {
    const p = data(await tool(access, "counters_delete", { counter: "Water" }));
    await env.BACKUP.delete(`documents/Counters/${CNT}.json`);
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("returns the candidates for an ambiguous name instead of picking one", async () => {
    await rewriteReminders([{ id: R_MILK, title: "Call Anna" }, { id: R_OTHER, title: "Call Anna" }]);
    const msg = err(await tool(access, "reminders_delete", { reminder: "Call Anna" }));
    expect(msg).toContain(R_MILK);
    expect(msg).toContain(R_OTHER);
    expect(err(await tool(access, "calendar_delete_event", { event: "nothing like this" }))).toMatch(/No event/);
  });
});

describe("more Life actions", () => {
  it("undoes the last counter change and deletes one occurrence", async () => {
    data(await tool(access, "counters_undo", { counter: "Water" }));
    expect(await lastCommand()).toMatchObject({ type: "counters.undo", args: { counterId: CNT } });
    expect(err(await tool(access, "calendar_delete_occurrence", { event: "Dentist", date: "2026-12-12" }))).toMatch(/does not repeat/);
    await putBackupFile(`Calendar/${CAL}.json`, JSON.stringify({
      calendar: { id: CAL, name: "Personal" },
      events: [{ id: EV, calendarId: CAL, title: "Dentist", start: "2026-12-12T09:00:00Z", end: "2026-12-12T10:00:00Z", repeat: { unit: "week", interval: 1 } }],
    }));
    const p = data(await tool(access, "calendar_delete_occurrence", { event: "Dentist", date: "2026-12-12" }));
    expect(p.will_do).toMatch(/2026-12-12/);
    await confirm(p);
    expect(await lastCommand()).toMatchObject({ type: "calendar.occurrence_delete", args: { eventId: EV, day: "2026-12-12" } });
  });
});
