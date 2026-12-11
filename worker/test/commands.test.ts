import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, COMMAND_TYPES, enqueueCommands, MAX_COMMANDS, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { admin, call, connect, tool } from "./mcp-helpers";

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete([COMMANDS_INBOX_KEY, COMMANDS_RESULTS_KEY, "commands/device.json"]);
});

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

describe("command inbox routes", () => {
  it("need the app token", async () => {
    expect((await call("/commands/inbox")).status).toBe(401);
    expect((await call("/commands/ack", { method: "POST", body: "{}" })).status).toBe(401);
    expect((await call("/commands/results")).status).toBe(401);
  });

  it("serves waiting commands oldest first and takes results", async () => {
    const [a, b] = await enqueueCommands(env.BACKUP, [
      { type: "reminders.create", args: { reminderId: "r1", title: "Call mum" }, summary: "Create reminder Call mum" },
      { type: "counters.add", args: { counterId: "c1", delta: 1 }, summary: "Add 1 to Water" },
    ]);
    const got = (await (await admin("GET", "/commands/inbox")).json()) as any;
    expect(got.commands.map((c: any) => c.id)).toEqual([a.id, b.id]);
    expect(got.commands[0]).toMatchObject({ type: "reminders.create", args: { reminderId: "r1", title: "Call mum" }, summary: "Create reminder Call mum" });
    expect(got.commands[0].id).toMatch(/^[0-9a-f-]{36}$/);

    const r = await admin("POST", "/commands/ack", {
      results: [{ id: a.id, status: "applied" }, { id: b.id, status: "failed", message: "Counter not found" }], timeZone: "Europe/Rome",
    });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ recorded: 2, left: 0 });
    expect(await readCommands(env.BACKUP)).toEqual([]);
    const res = (await (await admin("GET", "/commands/results")).json()) as any;
    expect(res.results.map((x: any) => [x.summary, x.status, x.message])).toEqual([["Add 1 to Water", "failed", "Counter not found"], ["Create reminder Call mum", "applied", undefined]]);
    const device = (await (await env.BACKUP.get("commands/device.json"))!.json()) as any;
    expect(device.timeZone).toBe("Europe/Rome");
  });

  it("ignores replayed and unknown acks, bad statuses and bad zones", async () => {
    const [a] = await enqueueCommands(env.BACKUP, [{ type: "counters.add", args: {}, summary: "x" }]);
    await admin("POST", "/commands/ack", { results: [{ id: a.id, status: "applied" }] });
    const again = await admin("POST", "/commands/ack", { results: [{ id: a.id, status: "failed" }, { id: "nope", status: "applied" }, { id: "y", status: "weird" }], timeZone: "../../etc" });
    expect(await again.json()).toEqual({ recorded: 0, left: 0 });
    const res = (await (await admin("GET", "/commands/results")).json()) as any;
    expect(res.results).toHaveLength(1);
    expect(res.results[0].status).toBe("applied");
    expect(await env.BACKUP.get("commands/device.json")).toBeNull();
    expect((await admin("POST", "/commands/ack", { nope: 1 })).status).toBe(400);
  });

  it("keeps the inbox bounded", async () => {
    await enqueueCommands(env.BACKUP, Array.from({ length: MAX_COMMANDS }, () => ({ type: "counters.add" as const, args: {}, summary: "x" })));
    await expect(enqueueCommands(env.BACKUP, [{ type: "counters.add", args: {}, summary: "x" }])).rejects.toThrow(/full/);
  });

  it("has no Journal or Diary command type and refuses to queue one", async () => {
    expect(COMMAND_TYPES.filter((t) => /^(journal|diary)\./i.test(t))).toEqual([]);
    for (const type of ["journal.create", "Diary.delete", "reminders.nope"]) {
      await expect(enqueueCommands(env.BACKUP, [{ type: type as any, args: {}, summary: "x" }])).rejects.toThrow(/Unknown command type/);
    }
    expect(await readCommands(env.BACKUP)).toEqual([]);
  });
});

describe("command_status tool", () => {
  it("shows waiting commands and results", async () => {
    const { access_token } = await connect();
    const [a, b] = await enqueueCommands(env.BACKUP, [
      { type: "reminders.create", args: {}, summary: "Create reminder A" },
      { type: "notes.pin", args: {}, summary: "Pin note B" },
    ]);
    await admin("POST", "/commands/ack", { results: [{ id: a.id, status: "failed", message: "List not found" }], timeZone: "Europe/Rome" });
    const all = data(await tool(access_token, "command_status"));
    expect(all.waiting.map((c: any) => c.id)).toEqual([b.id]);
    expect(all.results[0]).toMatchObject({ summary: "Create reminder A", status: "failed", message: "List not found" });
    expect(all.phone_last_seen).toBeTruthy();
    const only = data(await tool(access_token, "command_status", { section: "reminders" }));
    expect(only.waiting).toEqual([]);
    expect(only.results).toHaveLength(1);
  });
});
