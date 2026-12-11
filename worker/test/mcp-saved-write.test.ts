import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { call, connect, putBackupFile, tool } from "./mcp-helpers";

const A = "S1";
const B = "S2";
const C = "S3";
let access = "";

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

const item = (id: string, title: string, extra: Record<string, unknown> = {}) =>
  putBackupFile(`Saved/${id}/item.json`, JSON.stringify({ id, title, kind: "article", savedAt: "2026-12-0" + id.slice(1) + "T10:00:00Z", tags: [], isRead: false, isFavorite: false, state: "complete", ...extra }));

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  await item(A, "Swift concurrency", { site: "Example", url: "https://e.test/a", tags: ["swift"] });
  await item(B, "Pasta recipe", { url: "https://e.test/b", isFavorite: true });
  await item(C, "Pasta recipe", { url: "https://e.test/c" });
  await putBackupFile(`Saved/${A}/page.html`, "<html></html>");
  access = (await connect()).access_token;
});

describe("Saved tools", () => {
  it("need a token", async () => {
    const r = await call("/mcp", { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "saved_list", arguments: {} } }) });
    expect(r.status).toBe(401);
  });

  it("lists newest first, filtered by tag and favourites", async () => {
    const all = data(await tool(access, "saved_list", {}));
    expect(all.items.map((x: any) => x.id)).toEqual([C, B, A]);
    expect(data(await tool(access, "saved_list", { tag: "Swift" })).items.map((x: any) => x.id)).toEqual([A]);
    expect(data(await tool(access, "saved_list", { favorites: true })).items.map((x: any) => x.id)).toEqual([B]);
  });

  it("queues tag/read/favourite changes and rejects an empty change", async () => {
    const r = data(await tool(access, "saved_update", { item: "Swift", tags: ["#swift", "ios", "ios"], read: true }));
    expect(r.queued).toBe(true);
    const list = await readCommands(env.BACKUP);
    expect(list[0]).toMatchObject({ type: "saved.update", args: { itemId: A, tags: ["swift", "ios"], read: true } });
    expect(err(await tool(access, "saved_update", { item: A }))).toMatch(/nothing|change/i);
  });

  it("ambiguous titles return the candidates", async () => {
    const msg = err(await tool(access, "saved_delete", { item: "Pasta recipe" }));
    expect(msg).toContain(B);
    expect(msg).toContain(C);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("deletes only the confirmed item; a renamed or gone item fails", async () => {
    let p = data(await tool(access, "saved_delete", { item: A }));
    expect(p.pending).toBe(true);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect((await readCommands(env.BACKUP))[0]).toMatchObject({ type: "saved.delete", args: { itemId: A } });

    p = data(await tool(access, "saved_delete", { item: B }));
    await item(B, "Carbonara");
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);

    p = data(await tool(access, "saved_delete", { item: C }));
    await env.BACKUP.delete(`documents/Saved/${C}/item.json`);
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(1);
  });
});
