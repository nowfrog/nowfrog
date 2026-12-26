import { beforeEach, describe, expect, it } from "vitest";
import { connect, rpc, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json, share, writes, type Call } from "./mcp-fake";
import { JPEG, PNG, WEBP } from "./images";

/** Photos Claude adds on the server-backed sections: Social drafts (BufferBuddy), NowMovies and TVfrog screenshots. */

installFake();

const HEIC = (() => {
  const b = new Uint8Array(24);
  new DataView(b.buffer).setUint32(0, 24);
  b.set(new TextEncoder().encode("ftypheic\0\0\0\0mif1heic"), 4);
  return b;
})();

function b64(b: Uint8Array): string {
  return btoa(String.fromCharCode(...b));
}

const bytesOf = (c: Call) => [...(c.body as Uint8Array)];

// MARK: Social

let drafts: Record<number, any> = {};
let uploaded = 0;
const media = (n: number) => ({ url: `https://bb.test/media/uploads/${n}.jpg`, type: "image" });

const CHANNELS = [
  { id: "ig", service: "instagram", label: "Insta" },
  { id: "x", service: "twitter", display_name: "X account" },
  { id: "yt", service: "youtube", name: "Tube" },
  { id: "old", service: "facebook", retired_at: "2026-01-01" },
];

let active: string | null = "ig";

beforeEach(() => {
  uploaded = 0;
  active = "ig";
  drafts = {
    7: { id: 7, text: "Hello world", channel_id: "ig", channel_name: "Insta", channel_service: "instagram", status: "pending", tags: [], media: [] },
    8: {
      id: 8, text: "Two photos", channel_id: "x", channel_name: "X account", channel_service: "twitter", status: "pending", tags: [],
      media: [media(1), { ...media(2), altText: "kept" }],
    },
    9: { id: 9, text: "Story", channel_id: "ig", channel_service: "instagram", status: "pending", media: [media(3)], platform_metadata: { instagram: { type: "story" } } },
    10: { id: 10, text: "Out", channel_id: "ig", channel_service: "instagram", status: "published", media: [] },
  };
  fake.routes = (c) => {
    if (c.url === "https://bb.test/api/v2/state") return json({ active_channel_id: active, channels: CHANNELS });
    if (c.url === "https://bb.test/api/v2/media" && c.method === "PUT") {
      uploaded++;
      return json({ url: `https://bb.test/media/uploads/new-${uploaded}.${c.headers["content-type"].split("/")[1]}`, type: "image", key: "k", bytes: 1 }, 201);
    }
    if (c.url.startsWith("https://bb.test/api/v2/media?") && c.method === "DELETE") return json({ deleted: true });
    if (c.url === "https://bb.test/api/v2/drafts" && c.method === "POST") {
      const ch = CHANNELS.find((x) => x.id === (c.body.channel_id ?? active));
      return json({ id: 20, status: "pending", ...c.body, channel_name: ch?.label, channel_service: ch?.service }, 201);
    }
    const m = c.url.match(/^https:\/\/bb\.test\/api\/v2\/drafts\/(\d+)$/);
    if (m && c.method === "GET") return drafts[Number(m[1])] ? json(drafts[Number(m[1])]) : json({ error: "Draft not found" }, 404);
    if (m && c.method === "PATCH") return json({ ...drafts[Number(m[1])], ...c.body });
    if (m && c.url.endsWith("/send-now")) return json({ ...drafts[Number(m[1])], status: "sending" });
    return undefined;
  };
});

const puts = () => fake.calls.filter((c) => c.url === "https://bb.test/api/v2/media" && c.method === "PUT");
const deletes = () => fake.calls.filter((c) => c.url.startsWith("https://bb.test/api/v2/media?") && c.method === "DELETE");
const posts = () => fake.calls.filter((c) => c.url === "https://bb.test/api/v2/drafts" && c.method === "POST");
const patches = (id: number) => fake.calls.filter((c) => c.url === `https://bb.test/api/v2/drafts/${id}` && c.method === "PATCH");

describe("Social: photos on drafts", () => {
  it("lists the photo parameters on both draft tools", async () => {
    const t = await connect();
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    for (const n of ["social_create_draft", "social_update_draft"]) {
      expect(Object.keys(byName.get(n).inputSchema.properties)).toEqual(expect.arrayContaining(["photo_base64", "photo_url", "photo_urls"]));
      expect(byName.get(n).description).toMatch(/JPEG, PNG or WebP/);
    }
    expect(byName.get("social_update_draft").inputSchema.properties.remove_media.items).toMatchObject({ type: "integer" });
  });

  it("creates a draft with photos uploaded raw like the app, on the default channel", async () => {
    await share();
    const t = await connect();
    fake.routes = ((base) => (c: Call) => (c.url === "https://img.test/b.png" ? new Response(PNG) : base(c)))(fake.routes);
    const d = data(await tool(t.access_token, "social_create_draft", { text: "Estate", photo_base64: b64(JPEG), photo_urls: ["https://img.test/b.png"] }));
    expect(puts()).toHaveLength(2);
    expect(puts()[0].headers).toMatchObject({ "content-type": "image/jpeg", authorization: "Bearer bb-tok" });
    expect(bytesOf(puts()[0])).toEqual([...JPEG]);
    expect(puts()[1].headers["content-type"]).toBe("image/png");
    expect(posts()).toHaveLength(1);
    expect(posts()[0].body).toMatchObject({
      text: "Estate", channel_id: "ig", scheduled_at: null,
      media: [{ url: "https://bb.test/media/uploads/new-1.jpeg", type: "image" }, { url: "https://bb.test/media/uploads/new-2.png", type: "image" }],
    });
    expect(d.created).toMatchObject({ id: 20, media: 2, media_items: [{ position: 1, type: "image" }, { position: 2, type: "image" }] });
    expect(d.photos_added).toBe(2);
    expect(deletes()).toHaveLength(0);
  });

  it("keeps the plain text path unchanged (no state call, no upload)", async () => {
    await share();
    const t = await connect();
    data(await tool(t.access_token, "social_create_draft", { text: "Only text" }));
    expect(fake.calls.map((c) => `${c.method} ${c.url}`)).toEqual(["POST https://bb.test/api/v2/drafts"]);
    expect(posts()[0].body.media).toEqual([]);
  });

  it("refuses what the channel or the format does not take, before uploading", async () => {
    await share();
    const t = await connect();
    const five = Array.from({ length: 4 }, (_, i) => `https://img.test/${i}.jpg`);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", channel_id: "x", photo_base64: b64(JPEG), photo_urls: five }))).toMatch(/X takes at most 4 media items; this post would have 5/);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", channel_id: "yt", photo_base64: b64(JPEG) }))).toMatch(/YouTube takes video only/);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", channel_id: "old", photo_base64: b64(JPEG) }))).toMatch(/No channel old/);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", photo_base64: b64(HEIC) }))).toMatch(/not a JPEG, PNG or WebP image \(it is HEIC\)/);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", photo_base64: b64(JPEG), photo_url: "https://img.test/a.jpg" }))).toMatch(/either/);
    active = null;
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", photo_base64: b64(JPEG) }))).toMatch(/no default channel/);
    expect(puts()).toHaveLength(0);
    expect(posts()).toHaveLength(0);
  });

  it("removes the photos already uploaded when a later one or the draft fails", async () => {
    await share();
    const t = await connect();
    fake.routes = ((base) => (c: Call) => (c.url === "https://img.test/h.heic" ? new Response(HEIC) : base(c)))(fake.routes);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", photo_base64: b64(JPEG), photo_urls: ["https://img.test/h.heic"] }))).toMatch(/Photo 2: .*HEIC/);
    expect(puts()).toHaveLength(1);
    expect(deletes().map((c) => new URL(c.url).searchParams.get("url"))).toEqual(["https://bb.test/media/uploads/new-1.jpeg"]);
    expect(posts()).toHaveLength(0);

    fake.calls = [];
    fake.routes = ((base) => (c: Call) => (c.url === "https://bb.test/api/v2/drafts" && c.method === "POST" ? json({ error: "Choose a channel" }, 400) : base(c)))(fake.routes);
    expect(err(await tool(t.access_token, "social_create_draft", { text: "x", photo_base64: b64(WEBP) }))).toMatch(/Choose a channel/);
    expect(deletes()).toHaveLength(1);
  });

  it("adds and removes photos of a draft, keeping the others as they are", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "social_update_draft", { draft_id: 8, remove_media: [1], photo_base64: b64(JPEG) }));
    expect(patches(8)).toHaveLength(1);
    expect(patches(8)[0].body).toEqual({ media: [{ ...media(2), altText: "kept" }, { url: "https://bb.test/media/uploads/new-1.jpeg", type: "image" }] });
    expect(d).toMatchObject({ photos_added: 1, media_removed: 1, draft: { media: 2 } });

    fake.calls = [];
    fake.routes = ((base) => (c: Call) => (c.url === "https://img.test/a.jpg" ? new Response(JPEG) : base(c)))(fake.routes);
    const e = data(await tool(t.access_token, "social_update_draft", { draft_id: 7, photo_url: "https://img.test/a.jpg", text: "New text" }));
    expect(patches(7)[0].body).toEqual({ text: "New text", media: [{ url: "https://bb.test/media/uploads/new-2.jpeg", type: "image" }] });
    expect(e.warnings).toBeUndefined();
    // Text only: no channel lookup, no media in the body (as before).
    fake.calls = [];
    data(await tool(t.access_token, "social_update_draft", { draft_id: 8, text: "Just text" }));
    expect(fake.calls.map((c) => `${c.method} ${c.url}`)).toEqual(["GET https://bb.test/api/v2/drafts/8", "PATCH https://bb.test/api/v2/drafts/8"]);
    expect(patches(8)[0].body).toEqual({ text: "Just text" });
  });

  it("checks the channel's rules on edit, also when the channel changes", async () => {
    await share();
    const t = await connect();
    const three = ["https://img.test/1.jpg", "https://img.test/2.jpg", "https://img.test/3.jpg"];
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 8, photo_urls: three }))).toMatch(/X takes at most 4/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 8, channel_id: "yt" }))).toMatch(/YouTube takes video only/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 9, photo_base64: b64(JPEG) }))).toMatch(/Story takes exactly one/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 8, remove_media: [3] }))).toMatch(/has 2 media items: there is no position 3/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 10, photo_base64: b64(JPEG) }))).toMatch(/published/);
    expect(puts()).toHaveLength(0);
    expect(writes()).toHaveLength(0);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 9, remove_media: [1] }))).toMatch(/Story takes exactly one/);
    expect(writes()).toHaveLength(0);
    // Removing the only photo of an Instagram feed post is allowed but reported, like the app's warning.
    drafts[9].platform_metadata = {};
    const w = data(await tool(t.access_token, "social_update_draft", { draft_id: 9, remove_media: [1], channel_id: "ig" }));
    expect(patches(9)[0].body).toEqual({ channel_id: "ig", media: [] });
    expect(w.warnings).toEqual(["Instagram needs a photo or a video before the post can go out."]);
  });

  it("refuses any edit of a scheduled or queued draft: what was confirmed must not change", async () => {
    drafts[11] = { id: 11, text: "Later", channel_id: "ig", channel_service: "instagram", status: "pending", scheduled_at: "2099-01-01T09:00:00Z", media: [media(4)] };
    drafts[12] = { id: 12, text: "Queued", channel_id: "ig", channel_service: "instagram", status: "queued", media: [media(5)] };
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 11, photo_base64: b64(JPEG) }))).toMatch(/scheduled for 2099-01-01T09:00:00Z.*social_unqueue/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 11, remove_media: [1] }))).toMatch(/social_unqueue/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 12, photo_base64: b64(JPEG) }))).toMatch(/is queued.*social_unqueue/);
    expect(puts()).toHaveLength(0);
    expect(patches(11)).toHaveLength(0);
    expect(patches(12)).toHaveLength(0);
    // Text, tags and channel are what was confirmed too.
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 11, text: "Later, edited" }))).toMatch(/scheduled for 2099-01-01T09:00:00Z.*social_unqueue/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 11, tags: ["x"] }))).toMatch(/social_unqueue/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 11, channel_id: "x" }))).toMatch(/social_unqueue/);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 12, text: "Queued, edited" }))).toMatch(/is queued.*social_unqueue/);
    expect(patches(11)).toHaveLength(0);
    expect(patches(12)).toHaveLength(0);
    // Once unscheduled it can change again.
    delete drafts[11].scheduled_at;
    data(await tool(t.access_token, "social_update_draft", { draft_id: 11, text: "Later, edited" }));
    expect(patches(11)).toHaveLength(1);
  });

  it("deletes the new uploads when the edit is refused by BufferBuddy", async () => {
    await share();
    const t = await connect();
    fake.routes = ((base) => (c: Call) => (c.method === "PATCH" ? json({ error: "This post is in Buffer: take it out of the queue to edit it." }, 409) : base(c)))(fake.routes);
    expect(err(await tool(t.access_token, "social_update_draft", { draft_id: 7, photo_base64: b64(PNG) }))).toMatch(/in Buffer/);
    expect(puts()).toHaveLength(1);
    expect(deletes()).toHaveLength(1);
  });

  it("schedule and publish summaries name the photos and pin them", async () => {
    await share();
    const t = await connect();
    const p = data(await tool(t.access_token, "social_publish_now", { draft_id: 8 }));
    expect(p.will_do).toContain("with 2 photos");
    const s = data(await tool(t.access_token, "social_schedule_post", { draft_id: 7, scheduled_at: "2099-01-01T09:00:00Z" }));
    expect(s.will_do).toMatch(/Instagram needs a photo or a video/);
    drafts[8].media = [media(1)];
    expect(err(await tool(t.access_token, "confirm_action", { action_id: p.action_id }))).toContain("changed or no longer exists");
    expect(fake.calls.some((c) => c.url.endsWith("send-now"))).toBe(false);
  });
});

// MARK: Movies

describe("Movies: screenshots", () => {
  beforeEach(() => {
    fake.routes = (c) => {
      if (c.url === "https://mv.test/nm/admin/api.php?action=upload_screenshots" && c.method === "POST") {
        const id = Number((c.body as FormData).get("tmdb_id"));
        if (id === 404) return json({ error: "Movie not in any list" }, 404);
        return json({ ok: true, uploaded: [`screenshots/${id}/abc_${((c.body as FormData).get("screenshots[]") as File).name}`], screenshots: ["a", "b", "c"] });
      }
      return undefined;
    };
  });

  const ups = () => fake.calls.filter((c) => c.url.includes("action=upload_screenshots"));

  it("uploads like the app's bridge call: tmdb_id and screenshots[] named IMG_<time>_1", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 603, photo_base64: b64(PNG) }));
    expect(ups()).toHaveLength(1);
    const form = ups()[0].body as FormData;
    expect(form.get("tmdb_id")).toBe("603");
    const f = form.get("screenshots[]") as File;
    expect(f.name).toMatch(/^IMG_\d+_1\.png$/);
    expect(f.type).toBe("image/png");
    expect([...new Uint8Array(await f.arrayBuffer())]).toEqual([...PNG]);
    expect(ups()[0].headers["x-nowmovies-token"]).toBe("nm-tok");
    expect(d).toMatchObject({ tmdb_id: 603, screenshots: 3, bytes: PNG.length });
    expect(d.screenshot).toMatch(/^screenshots\/603\/abc_IMG_\d+_1\.png$/);
  });

  it("takes JPEG by address, refuses other formats and films in no list", async () => {
    await share();
    const t = await connect();
    fake.routes = ((base) => (c: Call) => (c.url === "https://img.test/a" ? new Response(JPEG) : base(c)))(fake.routes);
    const d = data(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 603, photo_url: "https://img.test/a" }));
    expect(d.screenshot).toMatch(/\.jpg$/);
    fake.calls = [];
    expect(err(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 603, photo_base64: b64(WEBP) }))).toMatch(/not a JPEG or PNG image \(it is WebP\)/);
    expect(err(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 603, photo_base64: b64(HEIC) }))).toMatch(/Convert it to JPEG/);
    expect(err(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 603 }))).toMatch(/either/);
    expect(ups()).toHaveLength(0);
    expect(err(await tool(t.access_token, "movies_add_screenshot", { tmdb_id: 404, photo_base64: b64(JPEG) }))).toMatch(/not in any list/);
  });
});

// MARK: TV

describe("TV: screenshots", () => {
  const DOC = {
    showData: { "82": { name: "Game of Thrones" }, "al-1": { name: "Alone" } },
    userLists: { Seen: [82], Watchlist: ["al-1"] },
    watchedEpisodes: {},
  };

  beforeEach(() => {
    fake.routes = (c) => {
      if (c.url.startsWith("https://tv.test/tvfrog/admin/api/data_handler.php")) return json(DOC);
      if (c.url === "https://tv.test/tvfrog/admin/api/screenshots.php" && c.method === "POST") {
        return json({ success: true, file: `screenshots/${(c.body as FormData).get("show")}/x_1.jpg` });
      }
      return undefined;
    };
  });

  const ups = () => fake.calls.filter((c) => c.url.endsWith("screenshots.php") && c.method === "POST");

  it("uploads a JPEG as the app's shot.jpg to a show in Seen", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "tv_add_screenshot", { show: "Game of Thrones", photo_base64: b64(JPEG) }));
    expect(ups()).toHaveLength(1);
    const form = ups()[0].body as FormData;
    expect(form.get("show")).toBe("82");
    const f = form.get("file") as File;
    expect(f.name).toBe("shot.jpg");
    expect(f.type).toBe("image/jpeg");
    expect([...new Uint8Array(await f.arrayBuffer())]).toEqual([...JPEG]);
    expect(ups()[0].headers["x-auth-token"]).toBe("tv-tok");
    expect(d).toMatchObject({ show: "Game of Thrones", id: "82", screenshot: "screenshots/82/x_1.jpg" });
  });

  it("refuses shows not in Seen, unknown shows and anything but JPEG", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "tv_add_screenshot", { show: "Alone", photo_base64: b64(JPEG) }))).toMatch(/not in Seen/);
    expect(err(await tool(t.access_token, "tv_add_screenshot", { show: "Lost", photo_base64: b64(JPEG) }))).toMatch(/No show matching/);
    expect(err(await tool(t.access_token, "tv_add_screenshot", { show: "82", photo_base64: b64(PNG) }))).toMatch(/not a JPEG image \(it is PNG\)/);
    expect(ups()).toHaveLength(0);
    fake.routes = ((base) => (c: Call) => (c.url.endsWith("screenshots.php") ? json({ success: false, message: "Upload failed" }) : base(c)))(fake.routes);
    expect(err(await tool(t.access_token, "tv_add_screenshot", { show: "82", photo_base64: b64(JPEG) }))).toMatch(/did not save the screenshot: Upload failed/);
  });
});
