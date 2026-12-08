import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const BASE = "https://hf";

async function login(): Promise<{ token: string; assetToken: string }> {
  const r = await SELF.fetch(`${BASE}/api/auth/login`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ password: env.APP_PASSWORD }),
  });
  expect(r.status).toBe(200);
  return r.json();
}

async function api(method: string, path: string, body?: unknown, token?: string) {
  const t = token ?? (await login()).token;
  const headers: Record<string, string> = { Authorization: `Bearer ${t}` };
  let payload: BodyInit | undefined;
  if (body instanceof FormData) payload = body;
  else if (body !== undefined) { headers["Content-Type"] = "application/json"; payload = JSON.stringify(body); }
  return SELF.fetch(`${BASE}${path}`, { method, headers, body: payload });
}

async function putGame(game: Record<string, unknown>, token?: string) {
  return (await (await api("POST", "/api/games", { game }, token)).json()) as any;
}

describe("auth", () => {
  it("rejects a malformed login body with 400, not a text 500", async () => {
    const r = await SELF.fetch(`${BASE}/api/auth/login`, { method: "POST", body: "{nope" });
    expect(r.status).toBe(400);
  });

  it("does not accept the asset token as an API token (bug 2)", async () => {
    const { token, assetToken } = await login();
    expect((await api("GET", "/api/tags", undefined, token)).status).toBe(200);
    expect((await api("GET", "/api/tags", undefined, assetToken)).status).toBe(401);
    // ...but the asset token still opens assets
    await env.BUCKET.put("covers/c.jpg", "img");
    const img = await SELF.fetch(`${BASE}/assets/covers/c.jpg?token=${assetToken}`);
    expect(img.status).toBe(200);
    expect(await img.text()).toBe("img");
  });

  it("protects the bare paths (bug 13)", async () => {
    for (const p of ["/api/games", "/api/screenshots", "/api/tags", "/api/activity"]) {
      expect((await SELF.fetch(`${BASE}${p}`)).status, p).toBe(401);
    }
  });

  it("refreshes a valid token", async () => {
    const r = await api("POST", "/api/auth/refresh", {});
    expect(r.status).toBe(200);
    const body = (await r.json()) as any;
    expect(typeof body.token).toBe("string");
    expect(typeof body.assetToken).toBe("string");
  });

  it("throttles after too many failures (bug 11)", async () => {
    const now = Date.now();
    await env.DB.batch(Array.from({ length: 10 }, () =>
      env.DB.prepare("INSERT INTO login_failures (ip, at) VALUES (?, ?)").bind("9.9.9.9", now)));
    const r = await SELF.fetch(`${BASE}/api/auth/login`, {
      method: "POST", headers: { "Content-Type": "application/json", "CF-Connecting-IP": "9.9.9.9" },
      body: JSON.stringify({ password: env.APP_PASSWORD }),
    });
    expect(r.status).toBe(429);
  });

  it("assets accept the token in the Authorization header", async () => {
    const { assetToken } = await login();
    await env.BUCKET.put("covers/h.jpg", "img");
    const r = await SELF.fetch(`${BASE}/assets/covers/h.jpg`, { headers: { Authorization: `Bearer ${assetToken}` } });
    expect(r.status).toBe(200);
    await r.arrayBuffer();
  });
});

describe("games", () => {
  it("returns the winning record when an older write loses (bug 1)", async () => {
    const { token } = await login();
    await putGame({ id: "g1", title: "Newer", _ts: Date.now() }, token);
    const r = await putGame({ id: "g1", title: "Older", _ts: Date.now() - 10_000 }, token);
    expect(r.accepted).toBe(false);
    expect(r.game.title).toBe("Newer");
    expect(r.game._ts).toBe(r.timestamp);
  });

  it("batch respects tombstones and skips bad elements (bug 5)", async () => {
    const { token } = await login();
    const t0 = Date.now() - 60_000;
    await putGame({ id: "dead", title: "x", _ts: t0 }, token);
    await api("DELETE", `/api/games/dead`, undefined, token);
    const r = (await (await api("POST", "/api/games/batch", { games: [{ id: "dead", title: "zombie", _ts: t0 + 1 }, { title: "no id" }, { id: "ok", title: "fine", _ts: t0 }] }, token)).json()) as any;
    expect(r.success).toBe(true);
    expect(r.skipped).toBe(1);
    expect(r.results.find((x: any) => x.id === "dead").rejected).toBe("deleted");
    expect(r.results.find((x: any) => x.id === "ok").accepted).toBe(true);
    const dead = await env.DB.prepare("SELECT id FROM games WHERE id = 'dead'").first();
    expect(dead).toBeNull();
  });

  it("a late deletion does not beat a newer edit; the tombstone carries the delete time (bug 16)", async () => {
    const { token } = await login();
    const now = Date.now();
    await putGame({ id: "g2", title: "Edited later", _ts: now }, token);
    const late = (await (await api("DELETE", `/api/games/g2?ts=${now - 5000}`, undefined, token)).json()) as any;
    expect(late.success).toBe(false);
    expect(late.rejected).toBe("newer");
    expect(late.game.title).toBe("Edited later");
    const ok = (await (await api("DELETE", `/api/games/g2?ts=${now + 1}`, undefined, token)).json()) as any;
    expect(ok.success).toBe(true);
    const tomb = await env.DB.prepare("SELECT timestamp FROM deleted_games WHERE id = 'g2'").first<{ timestamp: number }>();
    expect(tomb?.timestamp).toBe(now + 1);
  });

  it("deleting a game keeps a save another game still uses (bug 8)", async () => {
    const { token } = await login();
    await putGame({ id: "a", title: "Myst", saveFile: "Myst (PC).zip", _ts: Date.now() }, token);
    await putGame({ id: "b", title: "Myst", saveFile: "Myst (PC).zip", _ts: Date.now() }, token);
    await env.BUCKET.put("saves/Myst (PC).zip", "zip");
    await api("DELETE", "/api/games/a", undefined, token);
    expect(await env.BUCKET.head("saves/Myst (PC).zip")).not.toBeNull();
  });
});

describe("files", () => {
  function form(fields: Record<string, string>, file?: { name: string; type: string; body: string }) {
    const f = new FormData();
    for (const [k, v] of Object.entries(fields)) f.append(k, v);
    if (file) f.append("file", new File([file.body], file.name, { type: file.type }));
    return f;
  }

  it("re-uploading a deleted screenshot clears its tombstone (bug 4)", async () => {
    const { token } = await login();
    const up = () => api("POST", "/api/screenshots", form({ gameId: "g", filename: "g_aabbccdd.jpg" }, { name: "g_aabbccdd.jpg", type: "image/jpeg", body: "x" }), token);
    expect((await up()).status).toBe(201);
    await api("DELETE", "/api/screenshots/g_aabbccdd_jpg", undefined, token);
    expect((await up()).status).toBe(201);
    const tomb = await env.DB.prepare("SELECT id FROM deleted_screenshots WHERE id = 'g_aabbccdd_jpg'").first();
    expect(tomb).toBeNull();
  });

  it("refuses names with paths (bug 15)", async () => {
    const { token } = await login();
    const r = await api("POST", "/api/screenshots", form({ gameId: "g", filename: "../x/y.jpg" }, { name: "y.jpg", type: "image/jpeg", body: "x" }), token);
    expect(r.status).toBe(400);
    const c = await api("POST", "/api/covers", form({ filename: "a/b.jpg" }, { name: "b.jpg", type: "image/jpeg", body: "x" }), token);
    expect(c.status).toBe(400);
  });

  it("thumbs keep the .webp name but store the real type", async () => {
    const { token } = await login();
    const r = await api("POST", "/api/thumbs", form({ filename: "g_1.webp" }, { name: "g_1.webp", type: "image/jpeg", body: "x" }), token);
    expect(r.status).toBe(200);
    const o = await env.BUCKET.head("thumbs/g_1.webp");
    expect(o?.httpMetadata?.contentType).toBe("image/jpeg");
  });

  it("the original served for a missing thumbnail is not cached for a year (bug 12)", async () => {
    const { token, assetToken } = await login();
    await api("POST", "/api/screenshots", form({ gameId: "g", filename: "g_11223344.png" }, { name: "g_11223344.png", type: "image/png", body: "x" }), token);
    const r = await SELF.fetch(`${BASE}/assets/thumbs/g_11223344.webp?token=${assetToken}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("Cache-Control")).toBe("public, max-age=300");
    await r.arrayBuffer();
  });

  it("save upload with link=0 stores the file without rewriting the game (bug 8)", async () => {
    const { token } = await login();
    const t = Date.now() - 1000;
    await putGame({ id: "s1", title: "Celeste", _ts: t }, token);
    const r = (await (await api("POST", "/api/saves", form({ gameId: "s1", filename: "Celeste (PC).zip", link: "0" }, { name: "x.zip", type: "application/zip", body: "z" }), token)).json()) as any;
    expect(r.filename).toBe("Celeste (PC).zip");
    const row = await env.DB.prepare("SELECT data, timestamp FROM games WHERE id = 's1'").first<{ data: string; timestamp: number }>();
    expect(row?.timestamp).toBe(t);
    expect(JSON.parse(row!.data).saveFile).toBeUndefined();
    expect(await env.BUCKET.head("saves/Celeste (PC).zip")).not.toBeNull();
    // legacy (PWA) upload still links the game
    await api("POST", "/api/saves", form({ gameId: "s1", filename: "Celeste (PC).zip" }, { name: "x.zip", type: "application/zip", body: "z" }), token);
    const linked = await env.DB.prepare("SELECT data FROM games WHERE id = 's1'").first<{ data: string }>();
    expect(JSON.parse(linked!.data).saveFile).toBe("Celeste (PC).zip");
    // delete with link=0 removes only the object
    await api("DELETE", `/api/saves/s1?link=0&filename=${encodeURIComponent("Celeste (PC).zip")}`, undefined, token);
    expect(await env.BUCKET.head("saves/Celeste (PC).zip")).toBeNull();
  });
});

describe("activity and sync", () => {
  it("stores events, honours last-writer-wins and returns them in the delta", async () => {
    const { token } = await login();
    const now = Date.now();
    const ev = { id: "e1", section: "games", kind: "played", itemId: "g1", title: "Hades", at: now, value: 45, timestamp: now };
    const r = (await (await api("POST", "/api/activity/batch", { events: [ev, { id: "", kind: "x" }] }, token)).json()) as any;
    expect(r.results.map((x: any) => x.accepted)).toEqual([true, false]);
    await api("POST", "/api/activity/batch", { events: [{ ...ev, value: 10, timestamp: now - 1000 }] }, token);
    const s = (await (await api("GET", "/api/sync/state?since=0", undefined, token)).json()) as any;
    expect(s.activity).toHaveLength(1);
    expect(s.activity[0].value).toBe(45);
    expect(s.activity[0].itemId).toBe("g1");
    const list = (await (await api("GET", "/api/activity?game_id=g1", undefined, token)).json()) as any;
    expect(list.events).toHaveLength(1);
  });

  it("settings refuse odd keys and older writes (bug 14)", async () => {
    const { token } = await login();
    expect((await api("PUT", "/api/settings/a%20b", { value: "x" }, token)).status).toBe(400);
    await api("PUT", "/api/settings/sort", { value: "new", timestamp: 2000 }, token);
    await api("PUT", "/api/settings/sort", { value: "old", timestamp: 1000 }, token);
    const v = (await (await api("GET", "/api/settings/sort", undefined, token)).json()) as any;
    expect(v.value).toBe("new");
  });
});
