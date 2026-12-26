import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { photoType } from "../src/mcp/tools/file-input";
import { STAGED_MAX_FILES, STAGED_PREFIX, STAGED_TTL_MS, stageCommandFile, stagedIdsOf, sweepStaged } from "../src/staged-files";
import { token } from "./helpers";
import { fake, installFake } from "./mcp-fake";
import { admin, call, connect, putBackupFile, tool } from "./mcp-helpers";

/** The shared photo parameters (photo_base64 / photo_url), the private staging area and the wardrobe tools using them. */

installFake();

const ITEM = "1a000000-0000-4000-8000-000000000001";

const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46, 0, 1, 2, 3]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d, 0x49, 0x48, 0x44, 0x52]);
const GIF = new TextEncoder().encode("GIF89a........");

function ftyp(major: string, compatible: string[]): Uint8Array {
  const size = 16 + compatible.length * 4;
  const b = new Uint8Array(size + 8);
  new DataView(b.buffer).setUint32(0, size);
  b.set(new TextEncoder().encode("ftyp" + major + "\0\0\0\0" + compatible.join("")), 4);
  return b;
}

function b64(b: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < b.length; i += 0x8000) bin += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(bin);
}

let access = "";

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

async function staged(): Promise<string[]> {
  return (await env.BACKUP.list({ prefix: STAGED_PREFIX })).objects.map((o) => o.key.slice(STAGED_PREFIX.length));
}

async function last() {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

beforeEach(async () => {
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  const old = await staged();
  if (old.length) await env.BACKUP.delete(old.map((id) => STAGED_PREFIX + id));
  await putBackupFile(`Wardrobe/Items/${ITEM}.json`, JSON.stringify({ id: ITEM, name: "Blue jeans", category: "bottoms" }));
  expect((await admin("PUT", "/connector/settings", { sections: { wardrobe: true } })).status).toBe(200);
  access = (await connect()).access_token;
});

describe("photoType", () => {
  it("reads the magic bytes, not the name", () => {
    expect(photoType(JPEG)?.kind).toBe("jpeg");
    expect(photoType(PNG)?.kind).toBe("png");
    expect(photoType(ftyp("heic", ["mif1", "heic"]))?.kind).toBe("heic");
    expect(photoType(ftyp("mif1", ["mif1", "heic"]))?.kind).toBe("heic");
    expect(photoType(ftyp("avif", ["mif1", "avif"]))).toBeNull();
    expect(photoType(ftyp("mif1", ["mif1", "avif"]))).toBeNull();
    expect(photoType(ftyp("isom", ["mp41"]))).toBeNull();
    expect(photoType(GIF)?.kind).toBe("gif");
    expect(photoType(new TextEncoder().encode("GIF90a.."))).toBeNull();
    expect(photoType(new Uint8Array([0xff, 0xd8]))).toBeNull();
  });
});

describe("staged files", () => {
  it("finds every fileId in a command's args", () => {
    const id = crypto.randomUUID();
    const other = crypto.randomUUID();
    expect(stagedIdsOf({ itemId: "x", photo: { fileId: id, mime: "image/jpeg" }, images: [{ fileId: other }], fileId: "not-a-uuid" })).toEqual([id, other]);
  });

  it("are served and deleted only behind the app token", async () => {
    const id = await stageCommandFile(env.BACKUP, JPEG, { mime: "image/jpeg", section: "wardrobe" });
    expect((await call(`/commands/files/${id}`)).status).toBe(401);
    expect((await call(`/commands/files/${id}`, { headers: { Authorization: `Bearer ${access}` } })).status).toBe(401);
    const got = await admin("GET", `/commands/files/${id}`);
    expect(got.status).toBe(200);
    expect(got.headers.get("Content-Type")).toBe("image/jpeg");
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(JPEG);
    expect((await admin("GET", "/commands/files/..%2Fconn.json")).status).toBe(404);
    expect((await call(`/commands/files/${id}`, { method: "DELETE" })).status).toBe(401);
    expect((await admin("DELETE", `/commands/files/${id}`)).status).toBe(200);
    expect((await admin("GET", `/commands/files/${id}`)).status).toBe(404);
  });

  it("are swept after the TTL and capped", async () => {
    const now = new Date("2026-12-26T10:00:00Z");
    await stageCommandFile(env.BACKUP, JPEG, { mime: "image/jpeg", section: "wardrobe" }, new Date(now.getTime() - STAGED_TTL_MS - 1000));
    expect(await sweepStaged(env.BACKUP, new Date(now.getTime() - 1000))).toBe(0);
    expect(await sweepStaged(env.BACKUP, now)).toBe(1);
    const fresh = await stageCommandFile(env.BACKUP, JPEG, { mime: "image/jpeg", section: "wardrobe" }, now);
    expect(await staged()).toEqual([fresh]);
    for (let i = 1; i < STAGED_MAX_FILES; i++) await stageCommandFile(env.BACKUP, JPEG, { mime: "image/jpeg", section: "wardrobe" }, now);
    await expect(stageCommandFile(env.BACKUP, JPEG, { mime: "image/jpeg", section: "wardrobe" }, now)).rejects.toThrow(/already waiting/);
  });

  it("left by a failed command go when the phone acknowledges it", async () => {
    const out = data(await tool(access, "wardrobe_add_item", { category: "tops", type: "T-shirt", photo_base64: b64(JPEG) }));
    const c = await last();
    expect(await staged()).toEqual([(c.args.photo as any).fileId]);
    const r = await call("/commands/ack", {
      method: "POST", headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" },
      body: JSON.stringify({ results: [{ id: out.command_id, status: "failed", message: "x" }] }),
    });
    expect(r.status).toBe(200);
    expect(await staged()).toEqual([]);
  });
});

describe("wardrobe photos", () => {
  it("add_item stages the photo and names it in the create command", async () => {
    const out = data(await tool(access, "wardrobe_add_item", { category: "tops", type: "T-shirt", photo_base64: b64(JPEG) }));
    expect(out.photo).toBe(true);
    const c = await last();
    expect(c.type).toBe("wardrobe.item_create");
    expect(c.summary).toBe("Add “T-shirt” (Tops) to the wardrobe with its photo");
    expect(c.args).toMatchObject({ itemId: out.item_id, category: "tops", subcategory: "T-shirt", removeBackground: true, photo: { mime: "image/jpeg", bytes: JPEG.byteLength } });
    const obj = await env.BACKUP.get(STAGED_PREFIX + (c.args.photo as any).fileId);
    expect(new Uint8Array(await obj!.arrayBuffer())).toEqual(JPEG);
    expect(obj!.customMetadata).toMatchObject({ section: "wardrobe", ref: out.item_id });
  });

  it("add_item without a photo is unchanged", async () => {
    data(await tool(access, "wardrobe_add_item", { category: "tops", type: "T-shirt" }));
    const c = await last();
    expect(c.args.photo).toBeUndefined();
    expect(c.args.removeBackground).toBeUndefined();
    expect(await staged()).toEqual([]);
  });

  it("update_item queues the photo after the details, from an address, keeping the background when asked", async () => {
    fake.routes = (c) => (c.url === "https://img.test/jeans.heic" ? new Response(ftyp("heic", ["mif1", "heic"])) : undefined);
    const out = data(await tool(access, "wardrobe_update_item", { item: "jeans", size: "32", photo_url: "https://img.test/jeans.heic", remove_background: false }));
    expect(out.queued).toHaveLength(2);
    const list = await readCommands(env.BACKUP);
    expect(list.map((c) => c.type)).toEqual(["wardrobe.item_update", "wardrobe.item_photo"]);
    expect(list[1].args).toMatchObject({ itemId: ITEM, removeBackground: false, photo: { mime: "image/heic" } });
    expect(list[1].summary).toBe("Set the photo of wardrobe item “Blue jeans” (background kept)");
    expect(fake.calls.find((c) => c.url === "https://img.test/jeans.heic")!.headers.authorization).toBeUndefined();
  });

  it("update_item with only a photo queues just the photo", async () => {
    const out = data(await tool(access, "wardrobe_update_item", { item: ITEM, photo_base64: b64(PNG) }));
    expect(out.will_do).toBe("Set the photo of wardrobe item “Blue jeans”");
    expect((await last()).args).toMatchObject({ itemId: ITEM, removeBackground: true, photo: { mime: "image/png" } });
  });

  it("refuses other images, two sources, a stray remove_background, big files and bad addresses", async () => {
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", photo_base64: b64(GIF) }))).toMatch(/not a JPEG, PNG or HEIC image \(it is GIF\)/);
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", photo_base64: b64(ftyp("avif", ["avif"])) }))).toMatch(/not a JPEG, PNG or HEIC/);
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", photo_base64: b64(JPEG), photo_url: "https://img.test/a.jpg" }))).toMatch(/either photo_base64 or photo_url/);
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", remove_background: false }))).toMatch(/goes with a photo/);
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", photo_base64: "%%%" }))).toMatch(/not valid base64/);
    const big = new Uint8Array(10 * 1024 * 1024 + 10);
    big.set(JPEG);
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", photo_base64: b64(big) }))).toMatch(/at most 10 MB/);
    fake.routes = (c) => (c.url === "https://img.test/missing.jpg" ? new Response("no", { status: 404 }) : undefined);
    expect(err(await tool(access, "wardrobe_update_item", { item: ITEM, photo_url: "https://img.test/missing.jpg" }))).toContain("answered 404");
    expect(err(await tool(access, "wardrobe_update_item", { item: ITEM, photo_url: "ftp://img.test/a.jpg" }))).toMatch(/http/);
    expect(await readCommands(env.BACKUP)).toEqual([]);
    expect(await staged()).toEqual([]);
  });

  it("does not stage anything when the item is unknown", async () => {
    expect(err(await tool(access, "wardrobe_update_item", { item: "kilt", photo_base64: b64(JPEG) }))).toContain("No item");
    expect(await staged()).toEqual([]);
  });

  it("are large-input tools with the photo parameters", async () => {
    const r = await call("/mcp", {
      method: "POST",
      headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    });
    const tools = ((await r.json()) as any).result.tools as any[];
    for (const name of ["wardrobe_add_item", "wardrobe_update_item"]) {
      const t = tools.find((x) => x.name === name);
      expect(Object.keys(t.inputSchema.properties)).toEqual(expect.arrayContaining(["photo_base64", "photo_url", "remove_background"]));
      expect(t.description).toMatch(/JPEG, PNG or HEIC/);
    }
  });
});
