import { ToolError, type Tool, type ToolCtx } from "../server";
import { schema } from "../validate";
import { fingerprint, limitProp, norm, num } from "./backend";
import { findGame, gameRef, gamesState } from "./games";
import { newId } from "./life";
import { instantOf, localTime, pendingCommands, pinned, queue, stillThere, todayIn, zoneOf } from "./life-common";
import { activityFile } from "./phone";
import { readDevice } from "../../commands";

/**
 * Time played on Games. HalfFrog does not hold it (its hours are the expected time to beat): a session is a "played"
 * event in the phone's log `Documents/Games/activity.jsonl`, read here from the backup and changed through the phone
 * command inbox. The figures are those of the app (NowfrogCore `GameStats.play`; shared fixture games-activity.json).
 */

const MAX_MINUTES = 1440;
/** About 40,000 sessions. */
const MAX_LOG = 8_000_000;

interface Session {
  id: string;
  gameId: string;
  title: string;
  minutes: number;
  /** ms */
  at: number;
  pending?: boolean;
}

/** GameStats.durationText */
function durationText(minutes: number): string {
  if (minutes < 60) return `${minutes} min`;
  const m = minutes % 60;
  return `${Math.floor(minutes / 60)} h${m ? ` ${m} min` : ""}`;
}

/** The one length `minutes` and / or `hours` mean: each alone, or whole hours plus 0–59 minutes. */
export function sessionMinutes(a: { minutes?: number; hours?: number }): number {
  if (a.minutes === undefined && a.hours === undefined) throw new ToolError("Say how long: give minutes or hours.");
  let total: number;
  if (a.minutes !== undefined && a.hours !== undefined) {
    if (!Number.isInteger(a.hours) || a.minutes > 59) {
      throw new ToolError("Give the length once: either minutes, or hours; both only as whole hours plus 0–59 minutes (2 h 15 min = hours 2, minutes 15).");
    }
    total = a.hours * 60 + a.minutes;
  } else {
    total = a.minutes ?? Math.round(a.hours! * 60);
  }
  if (total < 1 || total > MAX_MINUTES) throw new ToolError(`A session is 1 minute to 24 hours (got ${durationText(total)}). Log longer play as one session per day.`);
  return total;
}

/** When a session was played: now, a local day (today → now, another day → noon, as Finance dates its rows) or a date-time. */
export function sessionTime(when: string | undefined, zone: string, now: Date): { at: string; text: string } {
  const bad = (why: string) => new ToolError(`"${when}" ${why}. Use Andrea's local day YYYY-MM-DD or YYYY-MM-DDTHH:MM.`);
  let t = now;
  let timed = true;
  if (when) {
    const m = /^(\d{4}-\d{2}-\d{2})(?:[T ]((?:[01]\d|2[0-3]):[0-5]\d)(?::([0-5]\d))?(Z|[+-]\d{2}:\d{2})?)?$/.exec(when);
    if (!m) throw bad("is not a date or date-time");
    const [, day, time, sec, offset] = m;
    const d = new Date(`${day}T00:00:00Z`);
    if (Number.isNaN(d.getTime()) || d.toISOString().slice(0, 10) !== day) throw bad("is not a real date");
    if (day < "1970-01-01") throw bad("is too long ago");
    if (time) {
      t = offset ? new Date(`${day}T${time}:${sec ?? "00"}${offset}`) : new Date(instantOf(day, time, zone).getTime() + Number(sec ?? 0) * 1000);
    } else {
      const today = todayIn(zone, now);
      if (day > today) throw bad("is in the future");
      if (day !== today) {
        t = instantOf(day, "12:00", zone);
        timed = false;
      }
    }
    if (Number.isNaN(t.getTime())) throw bad("is not a real date and time");
    if (t.getTime() > now.getTime() + 60_000) throw bad("is in the future");
  }
  const at = t.toISOString().replace(/\.\d{3}Z$/, "Z");
  return { at, text: whenText(t.getTime(), zone, timed) };
}

/** "Wednesday 2026-12-16 21:30" */
function whenText(at: number, zone: string, timed = true): string {
  const weekday = new Intl.DateTimeFormat("en-GB", { timeZone: zone, weekday: "long" }).format(at);
  return `${weekday} ${localTime(new Date(at).toISOString(), zone)!.slice(0, timed ? 16 : 10)}`;
}

/** Every session the backup holds, in log order, and those Claude queued that the phone has not applied yet. */
async function readSessions(ctx: ToolCtx) {
  const file = await activityFile(ctx, "Games", MAX_LOG);
  const sessions: Session[] = [];
  for (const e of file?.events ?? []) {
    const at = Date.parse(e.at);
    if (e.section !== "games" || e.kind !== "played" || !e.id || !Number.isFinite(at)) continue;
    sessions.push({ id: e.id, gameId: String(e.itemId ?? ""), title: String(e.title ?? ""), minutes: Math.max(0, Math.round(num(e.value) ?? 0)), at });
  }
  const known = new Set(sessions.map((s) => s.id.toLowerCase()));
  const commands = await pendingCommands(ctx, "games.");
  const waiting: Session[] = commands.filter((c) => c.type === "games.logSession" && !known.has(String(c.args.sessionId).toLowerCase())).map((c) => ({
    id: String(c.args.sessionId), gameId: String(c.args.gameId), title: String(c.args.title), minutes: Number(c.args.minutes), at: Date.parse(String(c.args.at)), pending: true,
  }));
  const deleting = new Set(commands.filter((c) => c.type === "games.deleteSession").map((c) => String(c.args.sessionId).toLowerCase()));
  return { file, sessions, waiting, deleting };
}

const addDays = (day: string, n: number) => new Date(Date.parse(`${day}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);

/** GameStats.play over local days: weeks start on Monday, week / month / year run up to now, streaks count days played. */
function playFigures(sessions: Session[], zone: string, now: Date) {
  const fmt = new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" });
  const today = fmt.format(now);
  const monday = addDays(today, -((new Date(`${today}T00:00:00Z`).getUTCDay() + 6) % 7));
  const f = { total: 0, today: 0, week: 0, month: 0, year: 0 };
  const byDay = new Map<string, number>();
  const perGame = new Map<string, { id: string; title: string; minutes: number; sessions: number; last: number }>();
  for (const s of sessions) {
    const day = fmt.format(s.at);
    f.total += s.minutes;
    byDay.set(day, (byDay.get(day) ?? 0) + s.minutes);
    if (s.at <= now.getTime()) {
      if (day === today) f.today += s.minutes;
      if (day >= monday) f.week += s.minutes;
      if (day.slice(0, 7) === today.slice(0, 7)) f.month += s.minutes;
      if (day.slice(0, 4) === today.slice(0, 4)) f.year += s.minutes;
    }
    const g = perGame.get(s.gameId) ?? { id: s.gameId, title: s.title, minutes: 0, sessions: 0, last: s.at };
    perGame.set(s.gameId, { ...g, title: s.title, minutes: g.minutes + s.minutes, sessions: g.sessions + 1, last: Math.max(g.last, s.at) });
  }
  let longest = 0;
  let run = 0;
  let previous = "";
  for (const d of [...byDay.keys()].filter((k) => byDay.get(k)! > 0).sort()) {
    run = previous && addDays(previous, 1) === d ? run + 1 : 1;
    longest = Math.max(longest, run);
    previous = d;
  }
  let current = 0;
  for (let d = byDay.has(today) ? today : addDays(today, -1); (byDay.get(d) ?? 0) > 0; d = addDays(d, -1)) current++;
  return {
    ...f, current, longest,
    perGame: [...perGame.values()].sort((a, b) => b.minutes - a.minutes || (a.title < b.title ? -1 : a.title > b.title ? 1 : 0)),
  };
}

const newestFirst = (l: Session[]) => l.map((s, i) => ({ s, i })).sort((a, b) => b.s.at - a.s.at || b.i - a.i).map((x) => x.s);

const logSession: Tool = {
  name: "games_log_session",
  title: "Games: log time played",
  description: "Logs ONE play session: time Andrea actually played a game of the library, today or on any past day (\"log time on X\", \"ho giocato 2 ore a X\", \"three days ago I played 90 minutes of X\"). Give minutes or hours (1.5 = 1 h 30 min; 2 h 15 min = hours 2 + minutes 15), 1 minute to 24 hours, and `when` unless it was just now. Queued for the phone, where it shows in the game's Play Time, the stats and the streaks. If it was played over several days, log one session per day; never split or date an undated total by guessing. NOT the expected hours / time to beat (games_update). See what is logged with games_play_time, remove a wrong one with games_delete_session. A game not in the library must be added first (games_add).",
  input: schema({
    game: gameRef,
    minutes: { type: "integer", minimum: 0, maximum: MAX_MINUTES, description: "Minutes played" },
    hours: { type: "number", minimum: 0, maximum: 24, description: "Hours played, decimals allowed; with minutes too, whole hours only" },
    when: { type: "string", maxLength: 30, description: "When it was played, Andrea's local time: YYYY-MM-DD (noon of that day) or YYYY-MM-DDTHH:MM. Default now; never in the future" },
  }, ["game"]),
  kind: "write",
  async run(ctx, a) {
    const minutes = sessionMinutes(a);
    const when = sessionTime(a.when, await zoneOf(ctx), ctx.now);
    const g = findGame((await gamesState(ctx)).games, a.game);
    const title = String(g.title ?? "");
    const id = newId();
    return queue(ctx, "games.logSession", { sessionId: id, gameId: String(g.id), title, minutes, at: when.at },
      `Log ${durationText(minutes)} of “${title}” played on ${when.text}`,
      { session_id: id, game: title, game_id: g.id, platform: g.platform || undefined, minutes, played: when.text });
  },
};

/** A game by id, or by name in the library; one deleted from it since only by its exact title in the log. */
async function playedGame(ctx: ToolCtx, ref: string, sessions: Session[]): Promise<{ id: string; title: string }> {
  const logged = [...new Map(sessions.map((s) => [s.gameId, { id: s.gameId, title: s.title }])).values()];
  const byId = logged.find((g) => g.id === ref);
  if (byId) return byId;
  try {
    const g = findGame((await gamesState(ctx)).games, ref);
    return { id: String(g.id), title: String(g.title ?? "") };
  } catch (e) {
    const named = logged.filter((g) => norm(g.title) === norm(ref));
    if (named.length === 1) return named[0];
    throw e;
  }
}

const playTime: Tool = {
  name: "games_play_time",
  title: "Games: time played",
  description: "How much Andrea has played, from the sessions logged on the phone (latest backup): total, today, this week (from Monday), this month, this year, day streaks, time per game, and the sessions themselves newest first, each with the id games_delete_session takes. With `game` everything is about that game. All sessions can be read: pass next_offset as offset until it is absent. Not the expected hours (story_hours… in games_list).",
  input: schema({
    game: { ...gameRef, description: "Only this game: id or title" },
    limit: limitProp,
    offset: { type: "integer", minimum: 0, maximum: 1_000_000, description: "Skip this many sessions (next_offset of the previous page)" },
  }),
  kind: "read",
  async run(ctx, a) {
    const zone = await zoneOf(ctx);
    const { file, sessions, waiting, deleting } = await readSessions(ctx);
    const game = a.game ? await playedGame(ctx, a.game, sessions) : undefined;
    const mine = game ? sessions.filter((s) => s.gameId === game.id) : sessions;
    const p = playFigures(mine, zone, ctx.now);
    const list = newestFirst(mine);
    const offset = a.offset ?? 0;
    const page = list.slice(offset, offset + (a.limit ?? 25));
    const when = (at: number) => localTime(new Date(at).toISOString(), zone);
    const out = (s: Session) => ({ id: s.id, game: s.title, game_id: s.gameId, when: when(s.at), minutes: s.minutes, deletion_waiting: deleting.has(s.id.toLowerCase()) || undefined });
    const queuedHere = waiting.filter((s) => !game || s.gameId === game.id);
    return {
      game, total: durationText(p.total), total_minutes: p.total, session_count: mine.length, last_played: list.length ? when(list[0].at) : undefined,
      today_minutes: p.today, week_minutes: p.week, month_minutes: p.month, year_minutes: p.year,
      current_streak_days: p.current, longest_streak_days: p.longest,
      games_played: game ? undefined : p.perGame.length,
      per_game: game ? undefined : p.perGame.slice(0, 50).map((g) => ({ id: g.id, title: g.title, minutes: g.minutes, time: durationText(g.minutes), sessions: g.sessions, last_played: when(g.last) })),
      sessions: page.map(out),
      next_offset: offset + page.length < list.length ? offset + page.length : undefined,
      waiting: queuedHere.length ? queuedHere.map(out) : undefined,
      backup: {
        play_log_saved_at: file ? when(file.savedAt.getTime()) : undefined,
        phone_last_seen: localTime((await readDevice(ctx.env.BACKUP))?.seenAt, zone),
        older_sessions_left_out: file?.truncated || undefined,
        note: file
          ? "Figures as of play_log_saved_at: the phone uploads its play log with the next backup after a change. `waiting` sessions are not counted yet."
          : "The phone's backup has no play log yet: nothing was logged, or it has not been backed up.",
      },
    };
  },
};

const fp = (s: Session) => fingerprint(s.gameId, s.at, s.minutes);

async function allSessions(ctx: ToolCtx) {
  const r = await readSessions(ctx);
  return { list: [...r.sessions, ...r.waiting], deleting: r.deleting };
}

const deleteSession: Tool = {
  name: "games_delete_session",
  title: "Games: delete a logged session",
  description: "Prepares deleting ONE logged play session (time played), by the session id games_play_time or games_log_session gave. Returns a pending action showing game, date and length; it runs only through confirm_action after Andrea says yes, and the phone applies it the next time the app opens. To correct a session, delete it and log it again with games_log_session. The game itself is not touched (games_delete).",
  input: schema({ session: { type: "string", maxLength: 60, description: "Session id from games_play_time" } }, ["session"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { list, deleting } = await allSessions(ctx);
    const s = list.find((x) => x.id.toLowerCase() === a.session.toLowerCase());
    if (!s) throw new ToolError(`No logged session with id "${a.session}". Use games_play_time to find its id.`);
    if (deleting.has(s.id.toLowerCase())) throw new ToolError("That session is already waiting to be deleted: the phone does it the next time nowfrog opens.");
    return pinned(`Delete the logged session of “${s.title}”: ${durationText(s.minutes)} played on ${whenText(s.at, await zoneOf(ctx))}${s.pending ? " (still waiting for the phone)" : ""}`, { id: s.id, fp: fp(s) });
  },
  async run(ctx, a) {
    const s = stillThere((await allSessions(ctx)).list, a.target, fp, "session");
    return queue(ctx, "games.deleteSession", { sessionId: s.id }, `Delete ${durationText(s.minutes)} of “${s.title}” played on ${whenText(s.at, await zoneOf(ctx))}`);
  },
};

export const gamesTimeTools: Tool[] = [logSession, playTime, deleteSession];
