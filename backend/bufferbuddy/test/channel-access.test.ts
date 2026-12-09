import { env, fetchMock } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import { api, bufferChannel, mockBuffer, seedChannel, seedDraft, setConfig } from "./helpers";

const past = (h: number) => new Date(Date.now() - h * 3600_000).toISOString();

afterEach(() => {
  fetchMock.deactivate();
});

const channelRow = (id: string) =>
  env.DB.prepare("SELECT missing_since, is_locked, last_fill_json FROM channels WHERE id = ?").bind(id).first<any>();

describe("channels Buffer refuses (2026-12-09: Actor can not access the specified channels)", () => {
  it("a refused channel gets its own reason; the other channels still fill", async () => {
    const calls = mockBuffer({ channels: [bufferChannel("gg", "tiktok"), bufferChannel("li", "linkedin")], denied: ["li"] });
    await setConfig("organization_id", "org");
    await seedChannel("gg", "tiktok");
    await seedChannel("li", "linkedin");
    await seedDraft({ channel_id: "gg", text: "g1" });
    await seedDraft({ channel_id: "li", text: "l1" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    const gg = run.channels.find((c: any) => c.channel_id === "gg");
    const li = run.channels.find((c: any) => c.channel_id === "li");
    expect(gg.filled).toBe(1);
    expect(li.reason).toBe("no_access");
    expect(li.error).toContain("Actor can not access");
    expect(run.stopped).toBeUndefined();
    // The refused channel's draft waits, untouched; nothing was created for it.
    const creates = calls.filter((c) => c.query.includes("mutation Create")).map((c) => c.variables.input.channelId);
    expect(creates).toEqual(["gg"]);
    const left: any = await env.DB.prepare("SELECT status FROM drafts WHERE text = 'l1'").first();
    expect(left.status).toBe("pending");
    const snap = JSON.parse((await channelRow("li")).last_fill_json);
    expect(snap.reason).toBe("no_access");
    const log: any = await env.DB.prepare("SELECT action FROM activity WHERE channel_id = 'li' ORDER BY id DESC").first();
    expect(log.action).toBe("Channel unavailable");
  });

  it("the fill asks Buffer for its channels first: removed channels are not queried, locked ones are skipped", async () => {
    const calls = mockBuffer({ channels: [bufferChannel("tt", "tiktok"), bufferChannel("li", "linkedin", { isLocked: true })] });
    await setConfig("organization_id", "org");
    await seedChannel("gg", "tiktok"); // replaced in Buffer by the LinkedIn profile
    await seedChannel("tt", "tiktok");
    await seedChannel("li", "linkedin");
    for (const ch of ["gg", "tt", "li"]) await seedDraft({ channel_id: ch });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    const reasons = run.channels.map((c: any) => [c.channel_id, c.reason ?? null]).sort();
    expect(reasons).toEqual([["li", "locked"], ["tt", null]]);
    const queried = calls.filter((c) => c.query.includes("query Pending")).map((c) => c.variables.input.filter.channelIds[0]);
    expect(queried).toEqual(["tt"]);
    expect((await channelRow("gg")).missing_since).not.toBeNull();
    expect((await channelRow("li")).is_locked).toBe(1);
    const state: any = await (await api("/api/v2/state")).json();
    expect(state.channels.find((c: any) => c.id === "li").is_locked).toBe(true);
  });

  it("an empty channel list from Buffer does not hide every channel", async () => {
    mockBuffer({ channels: [] });
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    expect(run.channels.map((c: any) => c.channel_id)).toEqual(["tt"]);
    expect((await channelRow("tt")).missing_since).toBeNull();
  });

  it("when Buffer's channel list can't be read, the stored list is used", async () => {
    mockBuffer(); // the channels query fails
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    expect(run.channels[0].filled).toBe(1);
  });

  it("a draft whose date has passed takes the queue's next slot instead of failing", async () => {
    const calls = mockBuffer();
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    const id = await seedDraft({ channel_id: "tt", scheduled_at: past(24) });
    await api("/api/v2/check-and-fill", { method: "POST" });
    const create = calls.find((c) => c.query.includes("mutation Create"))!;
    expect(create.variables.input.mode).toBe("addToQueue");
    expect(create.variables.input.dueAt).toBeUndefined();
    const row: any = await env.DB.prepare("SELECT status FROM drafts WHERE id = ?").bind(id).first();
    expect(row.status).toBe("queued");
  });
});
