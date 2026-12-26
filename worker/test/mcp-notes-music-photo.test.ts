import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { STAGED_PREFIX } from "../src/staged-files";
import { fake, installFake } from "./mcp-fake";
import { admin, call, connect, putBackupFile, tool } from "./mcp-helpers";

/** Photos Claude sends to a note (notes_add_image) and as a playlist's photo (music_set_playlist_cover). */

installFake();

const NOTE = "0e000000-0000-4000-8000-000000000001";
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46, 0, 1, 2, 3]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d, 0x49, 0x48, 0x44, 0x52]);
const GIF = new TextEncoder().encode("GIF89a........");

const library = {
  format: "spotifrog-backup", version: 1, createdAt: "2026-12-20T10:00:00.000Z",
  tracks: [{ id: "fJ9rUzIMcZQ", title: "Bohemian Rhapsody", artists: ["Queen"], durationSec: 355, updatedAt: 1 }],
  liked: [],
  playlists: [{ id: 3, name: "Road trip", createdAt: 1, updatedAt: 5, tracks: [{ trackId: "fJ9rUzIMcZQ", addedAt: 1 }] }],
  followedArtists: [], savedAlbums: [], plays: [], dislikes: [], settings: {},
};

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
  await env.BACKUP.delete("mcp/settings.json");
  await putBackupFile("Notes/Trip.md", `---\nid: ${NOTE}\nmodified: 2026-12-10T09:00:00Z\n---\n# Trip\nday one\n`);
  await putBackupFile("Notes/Ideas/Plan.md", "# Plan\nhand made, no front matter\n");
  await putBackupFile("Notes/Bank.md", "---\nid: n-bank\nlocked: true\n---\n# SECRET bank\n");
  await putBackupFile("Music/library.json", JSON.stringify(library));
  expect((await admin("PUT", "/connector/settings", { sections: { notes: true, music: true } })).status).toBe(200);
  access = (await connect()).access_token;
});

describe("notes_add_image", () => {
  it("stages the picture and queues notes.add_image for the note", async () => {
    const out = data(await tool(access, "notes_add_image", { note: "Trip", photo_base64: b64(JPEG) }));
    expect(out.will_do).toBe("Add a picture to note “Trip”");
    const c = await last();
    expect(c.type).toBe("notes.add_image");
    expect(c.args).toMatchObject({ noteId: NOTE, path: "Trip.md", photo: { mime: "image/jpeg", bytes: JPEG.byteLength } });
    const obj = await env.BACKUP.get(STAGED_PREFIX + (c.args.photo as any).fileId);
    expect(new Uint8Array(await obj!.arrayBuffer())).toEqual(JPEG);
    expect(obj!.customMetadata).toMatchObject({ section: "notes", ref: NOTE });
  });

  it("takes a note without front matter by its path, and a picture from an address", async () => {
    fake.routes = (c) => (c.url === "https://img.test/map.png" ? new Response(PNG) : undefined);
    data(await tool(access, "notes_add_image", { note: "Plan", photo_url: "https://img.test/map.png" }));
    const c = await last();
    expect(c.args.noteId).toBeUndefined();
    expect(c.args).toMatchObject({ path: "Ideas/Plan.md", photo: { mime: "image/png" } });
  });

  it("never names a locked note, and stages nothing for a note it cannot find", async () => {
    expect(err(await tool(access, "notes_add_image", { note: "SECRET bank", photo_base64: b64(JPEG) }))).toMatch(/No note/);
    expect(err(await tool(access, "notes_add_image", { note: "n-bank", photo_base64: b64(JPEG) }))).toMatch(/No note/);
    expect(err(await tool(access, "notes_add_image", { note: "Nope", photo_base64: b64(JPEG) }))).toMatch(/No note/);
    expect(await readCommands(env.BACKUP)).toEqual([]);
    expect(await staged()).toEqual([]);
  });

  it("needs Notes shared, a picture, and one the phone can read", async () => {
    expect(err(await tool(access, "notes_add_image", { note: "Trip" }))).toMatch(/photo_base64 or photo_url/);
    expect(err(await tool(access, "notes_add_image", { note: "Trip", photo_base64: b64(GIF) }))).toMatch(/not a JPEG, PNG or HEIC/);
    expect(err(await tool(access, "notes_add_image", { note: "Trip", photo_base64: b64(JPEG), photo_url: "https://img.test/a.jpg" }))).toMatch(/either photo_base64 or photo_url/);
    expect((await admin("PUT", "/connector/settings", { sections: { notes: false, music: true } })).status).toBe(200);
    expect(err(await tool(access, "notes_add_image", { note: "Trip", photo_base64: b64(JPEG) }))).toMatch(/not shared/);
    expect(await readCommands(env.BACKUP)).toEqual([]);
    expect(await staged()).toEqual([]);
  });
});

describe("music_set_playlist_cover", () => {
  it("stages the photo and queues music.playlist_cover by the playlist's id", async () => {
    const out = data(await tool(access, "music_set_playlist_cover", { playlist: "road trip", photo_base64: b64(JPEG) }));
    expect(out.will_do).toBe("Set the photo of playlist “Road trip”");
    const c = await last();
    expect(c.type).toBe("music.playlist_cover");
    expect(c.args).toMatchObject({ playlistId: 3, photo: { mime: "image/jpeg", bytes: JPEG.byteLength } });
    expect(c.args.playlistRef).toBeUndefined();
    const obj = await env.BACKUP.head(STAGED_PREFIX + (c.args.photo as any).fileId);
    expect(obj!.customMetadata).toMatchObject({ section: "music", ref: "3" });
  });

  it("works on a playlist Claude just created (by its ref)", async () => {
    const made = data(await tool(access, "music_create_playlist", { name: "Gym" }));
    data(await tool(access, "music_set_playlist_cover", { playlist: "Gym", photo_base64: b64(PNG) }));
    const list = await readCommands(env.BACKUP);
    expect(list.map((c) => c.type)).toEqual(["music.playlist_create", "music.playlist_cover"]);
    expect(list[1].args).toMatchObject({ playlistRef: made.playlist_id, photo: { mime: "image/png" } });
  });

  it("refuses an unknown playlist, a missing or unreadable photo, and Music switched off", async () => {
    expect(err(await tool(access, "music_set_playlist_cover", { playlist: "Nope", photo_base64: b64(JPEG) }))).toContain("No playlist");
    expect(err(await tool(access, "music_set_playlist_cover", { playlist: "Road trip" }))).toMatch(/photo_base64 or photo_url/);
    expect(err(await tool(access, "music_set_playlist_cover", { playlist: "Road trip", photo_base64: b64(GIF) }))).toMatch(/not a JPEG, PNG or HEIC/);
    expect((await admin("PUT", "/connector/settings", { sections: { notes: true, music: false } })).status).toBe(200);
    expect(err(await tool(access, "music_set_playlist_cover", { playlist: "Road trip", photo_base64: b64(JPEG) }))).toContain("Music is not shared");
    expect(await readCommands(env.BACKUP)).toEqual([]);
    expect(await staged()).toEqual([]);
  });
});

describe("photo tools", () => {
  it("are large-input tools with the photo parameters", async () => {
    const r = await call("/mcp", {
      method: "POST",
      headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    });
    const tools = ((await r.json()) as any).result.tools as any[];
    for (const name of ["notes_add_image", "music_set_playlist_cover"]) {
      const t = tools.find((x) => x.name === name);
      expect(Object.keys(t.inputSchema.properties)).toEqual(expect.arrayContaining(["photo_base64", "photo_url"]));
      expect(t.description).toMatch(/JPEG, PNG or HEIC, at most 10 MB/);
    }
  });
});
