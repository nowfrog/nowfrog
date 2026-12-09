import { SELF, env, fetchMock } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import { BUFFER_CHANNELS, ORIGIN, api, mockBuffer, seedChannel, seedDraft, setConfig, token } from "./helpers";

const past = (h: number) => new Date(Date.now() - h * 3600_000).toISOString();
const future = (h: number) => new Date(Date.now() + h * 3600_000).toISOString();
const media = (name: string, type = "video") => JSON.stringify([{ url: `${ORIGIN}/media/uploads/${name}`, type }]);

afterEach(() => {
  fetchMock.deactivate();
});

describe("security fixes", () => {
  it("B-1: channel_id in drafts/page is a bound parameter", async () => {
    await seedDraft({ text: "a", channel_id: "tt" });
    const r = await api(`/api/drafts/page?filter=all&channel_id=${encodeURIComponent("x' OR '1'='1")}`);
    expect(r.status).toBe(200);
    const body: any = await r.json();
    expect(body.total).toBe(0);
  });

  it("B-10: limit=-1 no longer dumps the table and page=abc is page 1", async () => {
    for (let i = 0; i < 3; i++) await seedDraft({ text: `d${i}` });
    const body: any = await (await api("/api/drafts/page?filter=all&limit=-1&page=abc")).json();
    expect(body.limit).toBe(1);
    expect(body.page).toBe(1);
    expect(body.drafts.length).toBe(1);
  });

  it("native clients get JSON 401, browsers still get the login page", async () => {
    const json = await SELF.fetch(`${ORIGIN}/api/v2/state`, { headers: { Accept: "application/json" } });
    expect(json.status).toBe(401);
    const html = await SELF.fetch(`${ORIGIN}/api/v2/state`);
    expect(html.headers.get("Content-Type")).toContain("text/html");
  });

  it("device tokens work and can be revoked", async () => {
    const r = await SELF.fetch(`${ORIGIN}/api/v2/auth/device`, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ password: env.APP_PASSWORD, device_name: "iPhone" }),
    });
    const { token: t, device_id } = (await r.json()) as any;
    expect(t.startsWith("bbd1.")).toBe(true);
    expect((await api("/api/v2/version", {}, t)).status).toBe(200);
    await api(`/api/v2/auth/devices/${device_id}`, { method: "DELETE" });
    expect((await api("/api/v2/version", {}, t)).status).toBe(401);
    expect((await api("/api/v2/version", {}, t + "x")).status).toBe(401);
  });

  it("B-3a: logins are throttled after 10 failures", async () => {
    const attempt = (password: string) => SELF.fetch(`${ORIGIN}/api/login`, {
      method: "POST", headers: { "Content-Type": "application/json", "CF-Connecting-IP": "9.9.9.9" },
      body: JSON.stringify({ password }),
    });
    for (let i = 0; i < 10; i++) expect((await attempt("nope")).status).toBe(401);
    expect((await attempt(env.APP_PASSWORD)).status).toBe(429);
  }, 30_000);

  it("B-3b: a malformed body is a 400 JSON error", async () => {
    const r = await SELF.fetch(`${ORIGIN}/api/login`, { method: "POST", body: "{nope" });
    expect(r.status).toBe(400);
    expect(((await r.json()) as any).error).toBeTruthy();
  });

  it("B-3d: media must be this worker's own uploads", async () => {
    await seedChannel("tt", "tiktok");
    const r = await api("/api/v2/drafts", { method: "POST", json: {
      text: "x", channel_id: "tt", media: [{ url: "https://evil.example/media/uploads/a.mp4", type: "video" }],
    } });
    expect(r.status).toBe(400);
  });
});

describe("archive (B-2)", () => {
  it("Clear Archive never deletes unsent drafts and can be limited to one channel", async () => {
    await seedChannel("tt", "tiktok");
    await seedChannel("li", "linkedin");
    const queuedOld = await seedDraft({ channel_id: "tt", status: "queued", scheduled_at: past(5) });
    const pendingOld = await seedDraft({ channel_id: "tt", status: "pending", scheduled_at: past(5) });
    const failedOld = await seedDraft({ channel_id: "tt", status: "failed", scheduled_at: past(5) });
    const otherChannel = await seedDraft({ channel_id: "li", status: "queued", scheduled_at: past(5) });
    const r: any = await (await api("/api/v2/clear-archive?channel_id=tt", { method: "POST" })).json();
    expect(r.deleted).toBe(1);
    const left = (await env.DB.prepare("SELECT id FROM drafts ORDER BY id").all()).results.map((x: any) => x.id);
    expect(left).toEqual([pendingOld, failedOld, otherChannel]);
    expect(left).not.toContain(queuedOld);
  });

  it("the legacy Draft Pool shows overdue unsent drafts; the archive shows only sent ones", async () => {
    await seedDraft({ status: "pending", scheduled_at: past(2) });
    await seedDraft({ status: "queued", scheduled_at: past(2) });
    const pool: any = await (await api("/api/drafts/page?filter=upcoming")).json();
    const archive: any = await (await api("/api/drafts/page?filter=archive")).json();
    expect(pool.drafts.map((d: any) => d.status)).toEqual(["pending"]);
    expect(archive.drafts.map((d: any) => d.status)).toEqual(["queued"]);
  });

  it("the legacy Clear Archive is fixed too", async () => {
    await seedDraft({ status: "pending", scheduled_at: past(5) });
    await seedDraft({ status: "queued", scheduled_at: past(5) });
    const r: any = await (await api("/api/drafts/clear-archive", { method: "POST" })).json();
    expect(r.deleted).toBe(1);
  });
});

describe("drafts v2", () => {
  it("creation is idempotent by client_id and normalises dates (B-9)", async () => {
    await seedChannel("tt", "tiktok");
    const body = { client_id: "6f1c2a1e-1111-4222-8333-944455556666", text: "  hi  ", channel_id: "tt", tags: ["#a", "b", "A"], scheduled_at: "2030-01-02T10:00:00+02:00" };
    const a: any = await (await api("/api/v2/drafts", { method: "POST", json: body })).json();
    const b: any = await (await api("/api/v2/drafts", { method: "POST", json: body })).json();
    expect(a.id).toBe(b.id);
    expect(a.text).toBe("hi");
    expect(a.tags).toEqual(["a", "b"]);
    expect(a.scheduled_at).toBe("2030-01-02T08:00:00.000Z");
    expect(a.channel_name).toBe("tiktok tt");
    const byClient: any = await (await api(`/api/v2/drafts/c-${body.client_id}`)).json();
    expect(byClient.id).toBe(a.id);
  });

  it("queued drafts can't be edited; failed ones go back to pending when edited", async () => {
    await seedChannel("tt", "tiktok");
    const q = await seedDraft({ channel_id: "tt", status: "queued" });
    const f = await seedDraft({ channel_id: "tt", status: "failed", last_error: "x" });
    expect((await api(`/api/v2/drafts/${q}`, { method: "PATCH", json: { text: "n" } })).status).toBe(409);
    const ok: any = await (await api(`/api/v2/drafts/${f}`, { method: "PATCH", json: { text: "n" } })).json();
    expect(ok.status).toBe("pending");
    expect(ok.last_error).toBeNull();
  });

  it("B-21: retry clears a past date unless a new one is given", async () => {
    await seedChannel("tt", "tiktok");
    const a = await seedDraft({ channel_id: "tt", status: "failed", scheduled_at: past(3) });
    const b = await seedDraft({ channel_id: "tt", status: "failed", scheduled_at: past(3) });
    const ra: any = await (await api(`/api/v2/drafts/${a}/retry`, { method: "POST", json: {} })).json();
    const when = future(24);
    const rb: any = await (await api(`/api/v2/drafts/${b}/retry`, { method: "POST", json: { scheduled_at: when } })).json();
    expect(ra.scheduled_at).toBeNull();
    expect(rb.scheduled_at).toBe(when);
  });

  it("B-11: deleting a post waiting in Buffer removes it there first", async () => {
    const calls = mockBuffer();
    await seedChannel("tt", "tiktok");
    const id = await seedDraft({ channel_id: "tt", status: "queued", buffer_post_id: "bp9", scheduled_at: future(5) });
    const r: any = await (await api(`/api/v2/drafts/${id}`, { method: "DELETE" })).json();
    expect(r).toEqual({ deleted: true, remote_deleted: true });
    expect(calls.some((c) => c.query.includes("mutation Delete") && c.variables.input.id === "bp9")).toBe(true);
    const again: any = await (await api(`/api/v2/drafts/${id}`, { method: "DELETE" })).json();
    expect(again.deleted).toBe(false);
  });
});

describe("filler per channel (B-4, B-5, B-13, B-26)", () => {
  it("fills each channel from its own drafts up to its own limit", async () => {
    const calls = mockBuffer({ queues: { tt: 9, li: 0 } });
    await setConfig("organization_id", "org");
    await setConfig("active_channel_id", "tt");
    await seedChannel("tt", "tiktok");
    await seedChannel("li", "linkedin");
    await seedDraft({ channel_id: "tt", text: "t1" });
    await seedDraft({ channel_id: "tt", text: "t2" });
    await seedDraft({ channel_id: "li", text: "l1" });
    await seedDraft({ channel_id: null, text: "legacy without channel" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    const tt = run.channels.find((c: any) => c.channel_id === "tt");
    const li = run.channels.find((c: any) => c.channel_id === "li");
    expect(tt.filled).toBe(1);
    expect(li.filled).toBe(1);
    const creates = calls.filter((c) => c.query.includes("mutation Create"));
    expect(creates.map((c) => c.variables.input.channelId).sort()).toEqual(["li", "tt"]);
    // The draft without a channel belongs to the default (tt) channel and waits for a free slot there.
    const left: any = await env.DB.prepare("SELECT text FROM drafts WHERE status = 'pending' ORDER BY id").all();
    expect(left.results.map((r: any) => r.text)).toEqual(["t2", "legacy without channel"]);
  });

  it("a rate limit stops the run and leaves drafts pending", async () => {
    mockBuffer({ create: () => ({ status: 429, body: {} }) });
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt" });
    await seedDraft({ channel_id: "tt" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    expect(run.stopped).toBe("rate_limited");
    const statuses: any = await env.DB.prepare("SELECT status FROM drafts").all();
    expect(statuses.results.every((r: any) => r.status === "pending")).toBe(true);
  });

  it("a rejected post fails with its message; the others go on", async () => {
    mockBuffer({ create: (_i, n) => (n === 1 ? { body: { data: { createPost: { __typename: "InvalidInputError", message: "Video too long" } } } } : undefined as any) });
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    const a = await seedDraft({ channel_id: "tt" });
    const b = await seedDraft({ channel_id: "tt" });
    await api("/api/v2/check-and-fill", { method: "POST" });
    const ra: any = await env.DB.prepare("SELECT status, last_error, attempts FROM drafts WHERE id = ?").bind(a).first();
    const rb: any = await env.DB.prepare("SELECT status FROM drafts WHERE id = ?").bind(b).first();
    expect(ra.status).toBe("failed");
    expect(ra.last_error).toContain("Video too long");
    expect(ra.attempts).toBe(1);
    expect(rb.status).toBe("queued");
  });

  it("paused, retired and auto-fill-off channels are skipped", async () => {
    const calls = mockBuffer();
    await setConfig("organization_id", "org");
    await seedChannel("p", "tiktok", { is_queue_paused: 1 });
    await seedChannel("r", "tiktok", { retired_at: past(1) });
    await seedChannel("off", "tiktok", { filler_enabled: 0 });
    for (const ch of ["p", "r", "off"]) await seedDraft({ channel_id: ch });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    expect(run.channels.map((c: any) => [c.channel_id, c.reason])).toEqual([["p", "paused"], ["off", "filler_off"]]);
    expect(calls.filter((c) => c.query.includes("mutation Create")).length).toBe(0);
  });

  it("Instagram without a Facebook Page is published by notification, with a post type", async () => {
    const calls = mockBuffer();
    await setConfig("organization_id", "org");
    await seedChannel("ig", "instagram", { channel_type: "profile" });
    await seedDraft({ channel_id: "ig", media: media("a.mp4") });
    await api("/api/v2/check-and-fill", { method: "POST" });
    const create = calls.find((c) => c.query.includes("mutation Create"))!;
    expect(create.variables.input.schedulingType).toBe("notification");
    expect(create.variables.input.metadata.instagram).toEqual({ type: "reel", shouldShareToFeed: true });
    expect(create.variables.input.assets).toEqual([{ video: { id: "asset1" } }]);
  });

  it("falls back to media URLs when Buffer uploads are not available", async () => {
    const calls = mockBuffer({ uploads: false });
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt", media: media("a.mp4") });
    await api("/api/v2/check-and-fill", { method: "POST" });
    const create = calls.find((c) => c.query.includes("mutation Create"))!;
    expect(create.variables.input.assets).toEqual({ video: { url: `${ORIGIN}/media/uploads/a.mp4` } });
  });

  it("B-5: a second fill while one runs is refused", async () => {
    mockBuffer();
    await setConfig("organization_id", "org");
    await setConfig("fill_lock", new Date().toISOString());
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt" });
    const run: any = await (await api("/api/v2/check-and-fill", { method: "POST" })).json();
    expect(run.locked).toBe(true);
  });

  it("B-27: queued posts Buffer has sent become published", async () => {
    mockBuffer({ outcomes: { tt: [{ id: "bp1", status: "sent", sentAt: "2026-01-01T10:00:00.000Z" }] } });
    await setConfig("organization_id", "org");
    await seedChannel("tt", "tiktok");
    const id = await seedDraft({ channel_id: "tt", status: "queued", buffer_post_id: "bp1" });
    await api("/api/v2/sync-status", { method: "POST" });
    const row: any = await env.DB.prepare("SELECT status, published_at FROM drafts WHERE id = ?").bind(id).first();
    expect(row).toEqual({ status: "published", published_at: "2026-01-01T10:00:00.000Z" });
  });

  it("the legacy check-and-fill keeps its answer shape", async () => {
    mockBuffer({ queues: { tt: 10 } });
    await setConfig("organization_id", "org");
    await setConfig("active_channel_id", "tt");
    await seedChannel("tt", "tiktok");
    const r: any = await (await api("/api/check-and-fill", { method: "POST" })).json();
    expect(r).toEqual({ filled: 0, queueSize: 10, slotsAvailable: 0, reason: "queue_full" });
  });
});

describe("channels", () => {
  it("refresh stores Buffer's list; a channel Buffer dropped is kept as missing", async () => {
    mockBuffer({ channels: BUFFER_CHANNELS });
    await setConfig("organization_id", "org");
    await seedChannel("old", "tiktok");
    const r: any = await (await api("/api/v2/channels/refresh", { method: "POST" })).json();
    const ids = r.channels.map((c: any) => [c.id, !!c.missing_since]);
    expect(ids).toContainEqual(["old", true]);
    expect(ids).toContainEqual(["ig", false]);
    expect(r.channels.find((c: any) => c.id === "ig").scheduling_type).toBe("notification");
  });

  it("retiring keeps history, moves unsent drafts, and makes the channel read-only", async () => {
    await setConfig("active_channel_id", "gg");
    await seedChannel("gg", "tiktok");
    await seedChannel("li", "linkedin");
    const sent = await seedDraft({ channel_id: "gg", status: "queued", scheduled_at: past(10) });
    const unsent = await seedDraft({ channel_id: "gg", status: "pending" });
    const r: any = await (await api("/api/v2/channels/gg/retire", { method: "POST", json: { unsent: "move", to: "li" } })).json();
    expect(r.moved).toBe(1);
    expect(r.channel.retired_at).toBeTruthy();
    const s: any = await env.DB.prepare("SELECT channel_id, channel_name FROM drafts WHERE id = ?").bind(sent).first();
    const u: any = await env.DB.prepare("SELECT channel_id FROM drafts WHERE id = ?").bind(unsent).first();
    expect(s).toEqual({ channel_id: "gg", channel_name: "tiktok gg" });
    expect(u.channel_id).toBe("li");
    expect((await env.DB.prepare("SELECT value FROM config WHERE key = 'active_channel_id'").first<any>()).value).toBe("li");
    expect((await api("/api/v2/drafts", { method: "POST", json: { text: "x", channel_id: "gg" } })).status).toBe(409);
  });

  it("the free plan caps the queue size at 10", async () => {
    await seedChannel("tt", "tiktok");
    expect((await api("/api/v2/channels/tt", { method: "PATCH", json: { max_queue: 11 } })).status).toBe(400);
    const ok: any = await (await api("/api/v2/channels/tt", { method: "PATCH", json: { max_queue: 8, kind: "personal" } })).json();
    expect(ok.max_queue).toBe(8);
    expect(ok.kind).toBe("personal");
  });
});

describe("media", () => {
  it("streams an upload and serves byte ranges (B-6, B-16)", async () => {
    const bytes = new Uint8Array(1000).map((_, i) => i % 256);
    const up = await api("/api/v2/media", { method: "PUT", body: bytes, headers: { "Content-Type": "video/mp4", "Content-Length": "1000" } });
    expect(up.status).toBe(201);
    const { url, key } = (await up.json()) as any;
    expect(key).toMatch(/^uploads\/\d+-[0-9a-f-]{36}\.mp4$/);
    const part = await SELF.fetch(url, { headers: { Range: "bytes=10-19" } });
    expect(part.status).toBe(206);
    expect(part.headers.get("Content-Range")).toBe("bytes 10-19/1000");
    expect([...new Uint8Array(await part.arrayBuffer())]).toEqual([10, 11, 12, 13, 14, 15, 16, 17, 18, 19]);
  });

  it("a file shared by two drafts survives deleting one of them", async () => {
    await env.R2.put("uploads/shared.mp4", "x");
    await seedChannel("tt", "tiktok");
    const a = await seedDraft({ channel_id: "tt", media: media("shared.mp4") });
    await seedDraft({ channel_id: "tt", media: media("shared.mp4") });
    await api(`/api/v2/drafts/${a}`, { method: "DELETE" });
    expect(await env.R2.head("uploads/shared.mp4")).not.toBeNull();
  });
});

describe("state", () => {
  it("returns channels with counts and the plan", async () => {
    await seedChannel("tt", "tiktok");
    await seedDraft({ channel_id: "tt", status: "pending" });
    await seedDraft({ channel_id: "tt", status: "failed", scheduled_at: past(1) });
    const s: any = await (await api("/api/v2/state")).json();
    expect(s.plan).toEqual({ name: "free", max_channels: 3, max_queue_per_channel: 10 });
    expect(s.channels[0].counts.pending).toBe(1);
    expect(s.channels[0].counts.overdue).toBe(1);
  });

  it("the token from /api/login still works on v2", async () => {
    const t = await token();
    expect((await api("/api/v2/version", {}, t)).status).toBe(200);
  });
});

describe("migration 0001 statements", () => {
  it("normalise timestamps and seed channels from the PWA's cached list", async () => {
    await seedDraft({ scheduled_at: "2026-04-26T09:00:00Z" });
    await seedDraft({ scheduled_at: "garbage" });
    await env.DB.prepare(`UPDATE drafts SET scheduled_at = strftime('%Y-%m-%dT%H:%M:%fZ', scheduled_at)
      WHERE scheduled_at IS NOT NULL AND strftime('%Y-%m-%dT%H:%M:%fZ', scheduled_at) IS NOT NULL`).run();
    const rows: any = await env.DB.prepare("SELECT scheduled_at FROM drafts ORDER BY id").all();
    expect(rows.results.map((r: any) => r.scheduled_at)).toEqual(["2026-04-26T09:00:00.000Z", "garbage"]);

    await setConfig("cached_channels", JSON.stringify([{ id: "gg", name: "g", displayName: "Giraffes", service: "tiktok", avatar: "a", isQueuePaused: true }]));
    await env.DB.prepare(`INSERT OR IGNORE INTO channels (id, service, name, display_name, avatar, is_queue_paused)
      SELECT json_extract(value, '$.id'), COALESCE(json_extract(value, '$.service'), ''), COALESCE(json_extract(value, '$.name'), ''),
             json_extract(value, '$.displayName'), json_extract(value, '$.avatar'),
             CASE WHEN json_extract(value, '$.isQueuePaused') THEN 1 ELSE 0 END
      FROM json_each((SELECT value FROM config WHERE key = 'cached_channels' AND json_valid(value)))
      WHERE json_extract(value, '$.id') IS NOT NULL`).run();
    const ch: any = await env.DB.prepare("SELECT id, service, display_name, is_queue_paused FROM channels").first();
    expect(ch).toEqual({ id: "gg", service: "tiktok", display_name: "Giraffes", is_queue_paused: 1 });
  });
});
