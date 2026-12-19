import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, readCommands } from "../src/commands";
import { gamesTimeTools, sessionMinutes, sessionTime } from "../src/mcp/tools/games-time";
import fixture from "./fixtures/games-activity.json";
import { data, err, fake, installFake, json, share, unauthenticated, writes } from "./mcp-fake";
import { admin, connect, putBackupFile, rpc, tool } from "./mcp-helpers";

installFake();

const GAMES = [
  { id: "g1", title: "Hades", platform: "Switch", status: "playing", _ts: 1 },
  { id: "g2", title: "Hades II", platform: "PC", status: "backlog", _ts: 1 },
  { id: "g3", title: "Celeste", platform: "PC", status: "completed", hidden: true, _ts: 1 },
  { id: "g4", title: "Tetris", platform: "Game Boy", status: "backlog", _ts: 1 },
  { id: "g5", title: "Tetris", platform: "NES", status: "backlog", _ts: 1 },
];
const LOG = "Games/activity.jsonl";
const UUID = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/;
let access: string;

beforeEach(async () => {
  await env.BACKUP.delete([COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, "commands/device.json", `documents/${LOG}`]);
  fake.routes = (c) => (c.url === "https://hf.test/api/sync/state?since=0"
    ? json({ games: GAMES.map((g) => ({ id: g.id, timestamp: g._ts, data: g })), tags: [], screenshots: [], deletedGames: [], cursor: 1, full: true }) : undefined);
  await share();
  access = (await connect()).access_token;
});

const queued = async () => readCommands(env.BACKUP);
const rome = (d: Date) => new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Rome", dateStyle: "short", timeStyle: "short" }).format(d);
const daysAgo = (n: number) => rome(new Date(Date.now() - n * 86_400_000)).slice(0, 10);
const putLog = (lines: unknown[]) => putBackupFile(LOG, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
const played = (id: string, at: string, value: number, itemId = "g1", title = "Hades") => ({ at, id, itemId, kind: "played", section: "games", title, value });
const uid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

describe("games_log_session", () => {
  it("queues two hours played three days ago", async () => {
    const day = daysAgo(3);
    const d = data(await tool(access, "games_log_session", { game: "hades", hours: 2, when: day }));
    const [c] = await queued();
    expect(c.type).toBe("games.logSession");
    expect(Object.keys(c.args).sort()).toEqual(["at", "gameId", "minutes", "sessionId", "title"]);
    expect(c.args).toMatchObject({ gameId: "g1", title: "Hades", minutes: 120 });
    expect(c.args.sessionId).toMatch(UUID);
    expect(c.args.at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
    expect(rome(new Date(c.args.at as string))).toBe(`${day} 12:00`);
    expect(c.summary).toContain("2 h of “Hades”");
    expect(c.summary).toContain(day);
    expect(d).toMatchObject({ queued: true, command_id: c.id, session_id: c.args.sessionId, game: "Hades", game_id: "g1", minutes: 120 });
    expect(writes()).toEqual([]); // nothing changes on HalfFrog: its hours are the expected ones
  });

  it("logs now by default, for a game given by id, hidden games included", async () => {
    const before = Date.now();
    data(await tool(access, "games_log_session", { game: "g3", minutes: 45 }));
    const [c] = await queued();
    expect(c.args).toMatchObject({ gameId: "g3", minutes: 45 });
    expect(Math.abs(Date.parse(c.args.at as string) - before)).toBeLessThan(5000);
  });

  it("never guesses the game", async () => {
    expect(err(await tool(access, "games_log_session", { game: "Tetris", hours: 1 }))).toMatch(/g4.*g5/);
    expect(err(await tool(access, "games_log_session", { game: "Outer Wilds", hours: 1 }))).toMatch(/No game/);
    expect(err(await tool(access, "games_log_session", { game: "g1" }))).toMatch(/minutes or hours/);
    expect(err(await tool(access, "games_log_session", { hours: 1 }))).toContain("game");
    expect(await queued()).toEqual([]);
  });

  it("refuses the future and unreal dates", async () => {
    for (const when of [daysAgo(-1), `${daysAgo(-1)}T10:00`, "2025-02-30", "2025-02-30T10:00", "1969-12-31", "yesterday", "2025-01-01T25:00"]) {
      err(await tool(access, "games_log_session", { game: "g1", hours: 1, when }));
    }
    expect(await queued()).toEqual([]);
  });

  it("keeps two sessions asked for on the same day apart", async () => {
    const when = daysAgo(2);
    for (let i = 0; i < 2; i++) data(await tool(access, "games_log_session", { game: "g1", hours: 1, when }));
    const [a, b] = await queued();
    expect(a.args.at).toBe(b.args.at);
    expect(a.args.sessionId).not.toBe(b.args.sessionId);
  });
});

describe("duration and time", () => {
  it("has one meaning for hours and minutes", () => {
    expect(sessionMinutes({ minutes: 90 })).toBe(90);
    expect(sessionMinutes({ hours: 1.5 })).toBe(90);
    expect(sessionMinutes({ hours: 0.33 })).toBe(20);
    expect(sessionMinutes({ hours: 2, minutes: 15 })).toBe(135);
    expect(sessionMinutes({ hours: 24 })).toBe(1440);
    for (const bad of [{}, { minutes: 0 }, { hours: 0 }, { hours: 24, minutes: 1 }, { hours: 2, minutes: 120 }, { hours: 1.5, minutes: 30 }]) {
      expect(() => sessionMinutes(bad), JSON.stringify(bad)).toThrow();
    }
  });

  it("reads local times in the phone's zone, daylight saving included", () => {
    const now = new Date("2026-12-19T17:00:00Z");
    const at = (when?: string, zone = "Europe/Rome") => sessionTime(when, zone, now).at;
    expect(at()).toBe("2026-12-19T17:00:00Z");
    expect(at("2026-12-19")).toBe("2026-12-19T17:00:00Z"); // today, no time: now
    expect(at("2026-12-16")).toBe("2026-12-16T11:00:00Z"); // another day: noon
    expect(at("2026-07-01")).toBe("2026-07-01T10:00:00Z");
    expect(at("2026-12-16T21:30")).toBe("2026-12-16T20:30:00Z");
    expect(at("2026-12-16 21:30")).toBe("2026-12-16T20:30:00Z");
    expect(at("2026-12-16T21:30Z")).toBe("2026-12-16T21:30:00Z");
    expect(at("2026-12-16T21:30:10+09:00")).toBe("2026-12-16T12:30:10Z");
    expect(at("2026-03-29T02:30")).toBe("2026-03-29T01:30:00Z"); // skipped by the clock change: moves on
    expect(at("2026-03-29T03:30")).toBe("2026-03-29T01:30:00Z");
    expect(at("2026-12-16T21:30", "Asia/Tokyo")).toBe("2026-12-16T12:30:00Z");
    expect(at("1995-08-01")).toBe("1995-08-01T10:00:00Z");
    expect(() => at("2026-12-19T18:30")).toThrow(/future/); // 17:30Z
    expect(() => at("2026-12-20")).toThrow(/future/);
    expect(at("2026-12-20", "Asia/Tokyo")).toBe("2026-12-19T17:00:00Z"); // already the 20th there
  });
});

describe("games_play_time", () => {
  const run = (args: Record<string, unknown> = {}) =>
    gamesTimeTools.find((t) => t.name === "games_play_time")!.run({ env, now: new Date(fixture.now) } as any, args) as Promise<any>;

  it("gives the app's figures (GameStats.play, shared fixture)", async () => {
    await putLog(fixture.lines);
    const x = fixture.expected;
    const d = await run();
    expect(d).toMatchObject({
      total_minutes: x.totalMinutes, total: "6 h 30 min", session_count: x.sessions, today_minutes: x.todayMinutes, week_minutes: x.weekMinutes,
      month_minutes: x.monthMinutes, year_minutes: x.yearMinutes, current_streak_days: x.currentStreak, longest_streak_days: x.longestStreak,
    });
    expect(d.per_game.map((g: any) => ({ id: g.id, minutes: g.minutes }))).toEqual(x.perGame);
    expect(d.sessions.map((s: any) => s.id)).toEqual(x.newestFirst);
    expect(d.sessions[1]).toMatchObject({ game: "Hades", game_id: "g1", when: "2026-04-01 00:30", minutes: 30 });
    expect(d.backup.play_log_saved_at).toMatch(/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/);
  });

  it("filters by game and pages through every session", async () => {
    await putLog([...Array.from({ length: 230 }, (_, i) => played(uid(i), new Date(Date.UTC(2020, 0, 1 + i, 12)).toISOString(), 10)), played(uid(999), "2021-01-01T12:00:00Z", 60, "g3", "Celeste")]);
    const seen: string[] = [];
    let offset: number | undefined = 0;
    while (offset !== undefined) {
      const d: any = data(await tool(access, "games_play_time", { game: "Hades", limit: 100, offset }));
      expect(d).toMatchObject({ game: { id: "g1", title: "Hades" }, session_count: 230, total_minutes: 2300 });
      expect(d.per_game).toBeUndefined();
      seen.push(...d.sessions.map((s: any) => s.id));
      offset = d.next_offset;
    }
    expect(new Set(seen).size).toBe(230);
    expect(seen[0]).toBe(uid(229));
    const none = data(await tool(access, "games_play_time", { game: "Hades II" }));
    expect(none).toMatchObject({ game: { id: "g2" }, session_count: 0, total_minutes: 0, sessions: [] });
    expect(err(await tool(access, "games_play_time", { game: "nope" }))).toMatch(/No game/);
  });

  it("finds a game deleted from HalfFrog by its title and shows what is waiting", async () => {
    await putLog([played(uid(1), "2021-01-01T12:00:00Z", 60, "old", "Doom")]);
    expect(data(await tool(access, "games_play_time", { game: "doom" }))).toMatchObject({ game: { id: "old" }, total_minutes: 60 });
    data(await tool(access, "games_log_session", { game: "g1", minutes: 30 }));
    const d = data(await tool(access, "games_play_time"));
    expect(d.total_minutes).toBe(60); // what the phone holds
    expect(d.waiting).toEqual([expect.objectContaining({ game: "Hades", minutes: 30 })]);
  });

  it("says so when the backup has no play log", async () => {
    const d = data(await tool(access, "games_play_time"));
    expect(d).toMatchObject({ session_count: 0, total_minutes: 0, sessions: [] });
    expect(d.backup.play_log_saved_at).toBeUndefined();
    expect(d.backup.note).toMatch(/no play log/i);
  });
});

describe("games_delete_session", () => {
  it("shows the session, then queues the deletion of exactly that one", async () => {
    await putLog([played(uid(1), "2026-12-16T20:30:00Z", 120), played(uid(2), "2026-12-16T20:30:00Z", 120)]);
    const p = data(await tool(access, "games_delete_session", { session: uid(1) }));
    expect(p.pending).toBe(true);
    for (const part of ["Hades", "2 h", "2026-12-16 21:30", uid(1)]) expect(p.will_do).toContain(part);
    expect(await queued()).toEqual([]);
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect((await queued()).map((c) => [c.type, c.args])).toEqual([["games.deleteSession", { sessionId: uid(1) }]]);
    const d = data(await tool(access, "games_play_time"));
    expect(d.session_count).toBe(2);
    expect(d.sessions.filter((s: any) => s.deletion_waiting).map((s: any) => s.id)).toEqual([uid(1)]);
    expect(err(await tool(access, "games_delete_session", { session: uid(1) }))).toMatch(/already/);
  });

  it("only takes an id of a session that is there", async () => {
    await putLog([played(uid(1), "2026-12-16T20:30:00Z", 120), { at: "2026-12-17T10:00:00Z", id: uid(9), itemId: "g1", kind: "removed", removes: uid(1), section: "games", title: "Hades" }]);
    expect(err(await tool(access, "games_delete_session", { session: uid(1) }))).toMatch(/No logged session/);
    expect(err(await tool(access, "games_delete_session", { session: "Hades" }))).toMatch(/games_play_time/);
  });

  it("does nothing if the session changed after it was shown", async () => {
    await putLog([played(uid(1), "2026-12-16T20:30:00Z", 120)]);
    const p = data(await tool(access, "games_delete_session", { session: uid(1) }));
    await putLog([played(uid(1), "2026-12-16T20:30:00Z", 60)]);
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
    expect(await queued()).toEqual([]);
  });

  it("can take back a session still waiting for the phone", async () => {
    const s = data(await tool(access, "games_log_session", { game: "g1", minutes: 30 }));
    const p = data(await tool(access, "games_delete_session", { session: s.session_id }));
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect((await queued()).map((c) => c.type)).toEqual(["games.logSession", "games.deleteSession"]); // applied in order
  });
});

describe("play time elsewhere", () => {
  it("activity_summary leaves removed sessions out", async () => {
    const at = new Date().toISOString();
    await putLog([played(uid(1), at, 60), played(uid(2), at, 60), { at, id: uid(3), itemId: "g1", kind: "removed", removes: uid(2), section: "games", title: "Hades" }]);
    expect(data(await tool(access, "activity_summary")).sections.games).toEqual({ played: { count: 1, value: 60 } });
  });

  it("the tools point at each other, so hours played never become expected hours", async () => {
    for (const n of ["games_log_session", "games_play_time", "games_delete_session"]) expect(await unauthenticated(n), n).toBe(401);
    const list = ((await (await rpc(access, "tools/list")).json()) as any).result.tools as any[];
    const t = (n: string) => list.find((x) => x.name === n);
    expect(t("games_log_session").description).toMatch(/ho giocato 2 ore/);
    expect(t("games_log_session").description).toContain("games_update");
    expect(t("games_update").description).toContain("games_log_session");
    expect(t("games_update").inputSchema.properties.story_hours.description).toMatch(/not time played/i);
    expect(t("games_play_time").annotations.readOnlyHint).toBe(true);
    expect(t("games_delete_session").annotations.destructiveHint).toBe(true);
    expect(list.map((x) => x.name).length).toBe(new Set(list.map((x) => x.name)).size);
  });

  it("serves the commands to the app and records its answer", async () => {
    data(await tool(access, "games_log_session", { game: "g1", minutes: 30 }));
    const inbox = (await (await admin("GET", "/commands/inbox")).json()) as any;
    expect(inbox.commands[0].type).toBe("games.logSession");
    await admin("POST", "/commands/ack", { results: [{ id: inbox.commands[0].id, status: "rejected", message: "unknown command type" }], timeZone: "Europe/Rome" });
    const s = data(await tool(access, "command_status", { section: "games" }));
    expect(s.waiting).toEqual([]);
    expect(s.results[0]).toMatchObject({ status: "rejected", message: expect.stringContaining("unknown command type") });
  });
});
