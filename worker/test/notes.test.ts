import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { NOTES_INBOX_KEY } from "../src/notes";
import { resetBursts } from "../src/mcp/store";
import { hideAttachments, parseNote, titleAndPreview } from "../src/mcp/tools/notes";
import { admin, call, connect, putBackupFile, rpc, tool } from "./mcp-helpers";

beforeEach(() => resetBursts());

async function setSettings(s: unknown): Promise<void> {
  expect((await admin("PUT", "/connector/settings", s)).status).toBe(200);
}

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

async function inbox(): Promise<any[]> {
  const o = await env.BACKUP.get(NOTES_INBOX_KEY);
  return o ? ((await o.json()) as any[]) : [];
}

const fm = (id: string, modified: string, extra = "") => `---\nid: ${id}\ncreated: 2026-12-01T09:00:00Z\nmodified: ${modified}\n${extra}---\n`;

async function seed() {
  await putBackupFile("Notes/Shopping.md", fm("n-shop", "2026-12-10T09:05:00Z", "pinned: true\n") + "# Shopping\n- [ ] milk\n- [x] eggs\nSome **bold** text\n");
  await putBackupFile("Notes/Ideas/Castle plan.md", fm("n-castle", "2026-12-09T10:00:00Z") + "# Castle plan\nSell the **castle** on [eBay](https://ebay.test)\n![photo](_Attachments/n-castle/pic.jpg)\n[floor.pdf](_Attachments/n-castle/floor.pdf)\n");
  await putBackupFile("Notes/Ideas/Old.md", fm("n-old", "2026-11-01T10:00:00Z") + "# Old idea\nnothing much\n");
  await putBackupFile("Notes/Hand made.md", "\n# Groceries by hand\nbananas and apples\n");
  // Locked, in every way the phone (or a hand edit) could write it.
  await putBackupFile("Notes/Bank.md", fm("n-bank", "2026-12-10T11:00:00Z", "locked: true\n") + "# SECRET-BANK pins\nPIN SECRET-1234 castle\n");
  await putBackupFile("Notes/Ideas/Yes.md", fm("n-yes", "2026-12-10T11:00:00Z", "locked: yes\n") + "# SECRET-YES title\nSECRET-YES castle body\n");
  await putBackupFile("Notes/Unclosed.md", "---\nid: n-unclosed\nmodified: 2026-12-10T11:00:00Z\n# SECRET-UNCLOSED title\nSECRET-UNCLOSED castle\n");
  await putBackupFile("Notes/Private/Empty.md", fm("n-empty", "2026-12-10T11:00:00Z", "locked:\n") + "# SECRET-EMPTY title\ncastle\n");
  // Never notes.
  await putBackupFile("Notes/_Attachments/n-castle/pic.md", "# SECRET-ATTACHMENT castle");
  await putBackupFile("Notes/.deleted/Gone.md", "# SECRET-DELETED castle");
  await putBackupFile("Notes/settings.json", JSON.stringify({ sort: "modified" }));
  await putBackupFile("Notes/activity.jsonl", JSON.stringify({ at: new Date().toISOString(), id: "e1", itemId: "n-bank", kind: "edited", section: "notes", title: "SECRET-BANK pins" }) + "\n");
}

const SECRET = /SECRET|n-bank|n-yes|n-unclosed|n-empty|Private|1234/;

describe("Notes parsing", () => {
  it("fails closed on odd front matter", () => {
    expect(parseNote("---\nid: a\nlocked: false\n---\n# T").locked).toBe(false);
    expect(parseNote("---\nid: a\n---\n# T").locked).toBe(false);
    expect(parseNote("# T\nlocked: true").locked).toBe(false);
    for (const raw of ["---\nlocked: true\n---\n# T", "---\nlocked: yes\n---\n", "---\nLocked: TRUE\n---\n", "---\nlocked:\n---\n",
      "---\nlocked: \"false\"\n---\n", "---\nid: a\n# never closed", "﻿---\r\nlocked: true\r\n---\r\n# T", "\n\n---\nlocked: 1\n---\n"]) {
      const p = parseNote(raw);
      expect(p.locked, JSON.stringify(raw)).toBe(true);
      expect(p.body).toBe("");
    }
  });

  it("reads title, preview and attachments", () => {
    expect(titleAndPreview("\n## Plan\n\n- [ ] **buy** [milk](https://x)\n")).toEqual({ title: "Plan", preview: "buy milk" });
    expect(titleAndPreview("# T\n" + "x".repeat(300)).preview).toHaveLength(140);
    expect(hideAttachments("![a](_Attachments/1/p.jpg) and [](_Attachments/1/My%20file.pdf) and [doc](_Attachments/1/d.pdf) [web](https://x)"))
      .toBe("[image] and [attachment: My file.pdf] and [attachment: doc] [web](https://x)");
  });
});

describe("Notes tools", () => {
  it("stay closed until Notes is shared", async () => {
    await seed();
    const t = await connect();
    for (const [name, args] of [["list_notes", {}], ["read_note", { note: "Shopping" }], ["create_note", { title: "x" }], ["append_note", { note: "Shopping", text: "x" }]] as const) {
      const r = await tool(t.access_token, name, args);
      expect(r.isError, name).toBe(true);
      expect(r.content[0].text).toContain("Notes is not shared");
    }
    expect(await inbox()).toEqual([]);
    const s = (await (await admin("GET", "/connector/settings")).json()) as any;
    expect(s.sections.notes).toBe(false);
  });

  it("lists unlocked notes only, pinned first then newest", async () => {
    await seed();
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const r = await tool(t.access_token, "list_notes");
    expect(r.content[0].text).not.toMatch(SECRET);
    const l = data(r);
    expect(l.notes.map((n: any) => n.title)).toEqual(["Shopping", "Castle plan", "Old idea", "Groceries by hand"]);
    expect(l.notes[0]).toMatchObject({ id: "n-shop", pinned: true, preview: "milk", modified: "2026-12-10T09:05:00Z", created: "2026-12-01T09:00:00Z" });
    expect(l.notes[1]).toMatchObject({ id: "n-castle", folder: "Ideas", preview: "Sell the castle on eBay" });
    expect(l.notes[3]).toMatchObject({ id: "Hand made.md", title: "Groceries by hand", preview: "bananas and apples" });
    expect(l.locked_hidden).toBe(4);
    expect(l.folders).toEqual(["Ideas"]);
    expect(data(await tool(t.access_token, "list_notes", { pinned: true })).notes.map((n: any) => n.id)).toEqual(["n-shop"]);
    expect(data(await tool(t.access_token, "list_notes", { folder: "ideas" })).notes.map((n: any) => n.id)).toEqual(["n-castle", "n-old"]);
  });

  it("searches the bodies of unlocked notes only, accent-insensitive", async () => {
    await seed();
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const r = await tool(t.access_token, "list_notes", { query: "CASTLE" });
    expect(r.content[0].text).not.toMatch(SECRET);
    expect(data(r).notes.map((n: any) => n.id)).toEqual(["n-castle"]);
    expect(data(await tool(t.access_token, "list_notes", { query: "bânanas" })).notes.map((n: any) => n.id)).toEqual(["Hand made.md"]);
    expect(data(await tool(t.access_token, "list_notes", { query: "pins" })).notes).toEqual([]);
  });

  it("reads a note with attachments hidden and refuses locked ones like missing ones", async () => {
    await seed();
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const n = data(await tool(t.access_token, "read_note", { note: "castle" }));
    expect(n).toMatchObject({ id: "n-castle", title: "Castle plan", folder: "Ideas" });
    expect(n.text).toBe("# Castle plan\nSell the **castle** on [eBay](https://ebay.test)\n[image]\n[attachment: floor.pdf]");
    expect(n.text).not.toContain("---");
    expect(data(await tool(t.access_token, "read_note", { note: "n-shop" })).text).toContain("- [x] eggs");
    expect(data(await tool(t.access_token, "read_note", { note: "groceries BY hand" })).id).toBe("Hand made.md");
    const missing = await tool(t.access_token, "read_note", { note: "zzz nothing" });
    expect(missing.isError).toBe(true);
    for (const q of ["n-bank", "SECRET-BANK pins", "SECRET-YES title", "n-unclosed", "SECRET-UNCLOSED", "SECRET-EMPTY title", "pins"]) {
      const r = await tool(t.access_token, "read_note", { note: q });
      expect(r.isError, q).toBe(true);
      expect(r.content[0].text, q).toBe(missing.content[0].text.replace("zzz nothing", q));
    }
  });

  it("caps long notes", async () => {
    await putBackupFile("Notes/Long.md", fm("n-long", "2026-12-10T09:00:00Z") + "# Long\n" + "word ".repeat(20_000));
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const n = data(await tool(t.access_token, "read_note", { note: "Long" }));
    expect(n.text.length).toBe(40_000);
    expect(n.truncated).toBe(true);
  });

  it("creates notes through the inbox and lists them as pending", async () => {
    await seed();
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const c = data(await tool(t.access_token, "create_note", { title: "Trip to Rome", text: "- [ ] tickets\n- [ ] hotel", folder: "Travel" }));
    expect(c).toMatchObject({ created: true, pending: true, title: "Trip to Rome", folder: "Travel" });
    const ops = await inbox();
    expect(ops).toEqual([{ id: expect.stringMatching(/^[0-9a-f-]{36}$/), op: "create", title: "Trip to Rome", text: "- [ ] tickets\n- [ ] hotel", folder: "Travel", addedAt: expect.any(String) }]);
    await tool(t.access_token, "create_note", { title: "No folder" });
    expect((await inbox())[1]).toEqual({ id: expect.any(String), op: "create", title: "No folder", text: "", addedAt: expect.any(String) });
    const l = data(await tool(t.access_token, "list_notes"));
    expect(l.notes.slice(0, 3)).toEqual([expect.objectContaining({ id: "n-shop" }),
      { pending: true, title: "No folder", added_at: expect.any(String) }, { pending: true, title: "Trip to Rome", folder: "Travel", added_at: expect.any(String) }]);
    expect(data(await tool(t.access_token, "list_notes", { query: "hotel" })).notes).toEqual([{ pending: true, title: "Trip to Rome", folder: "Travel", added_at: expect.any(String) }]);
    for (const folder of ["a/b", ".hidden", "_attachments"]) {
      expect((await tool(t.access_token, "create_note", { title: "x", folder })).isError, folder).toBe(true);
    }
    expect((await tool(t.access_token, "create_note", { title: "x".repeat(201) })).isError).toBe(true);
    expect((await tool(t.access_token, "create_note", { title: "x", text: "y".repeat(20_001) })).isError).toBe(true);
    expect(await inbox()).toHaveLength(2);
  });

  it("refuses new ops when the inbox is full", async () => {
    await env.BACKUP.put(NOTES_INBOX_KEY, JSON.stringify(Array.from({ length: 200 }, (_, i) => ({ id: `o${i}`, op: "create", title: `T${i}`, text: "", addedAt: "2026-12-10T00:00:00Z" }))));
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    const r = await tool(t.access_token, "create_note", { title: "one more" });
    expect(r.isError).toBe(true);
    expect(r.content[0].text).toContain("inbox is full");
    // Appending to a pending create adds no op, so it still works.
    expect(data(await tool(t.access_token, "append_note", { note: "T5", text: "more" })).appended).toBe(true);
    expect((await inbox()).find((o) => o.id === "o5").text).toBe("more");
  });

  it("appends to unlocked notes, merges into pending creates, refuses locked ones", async () => {
    await seed();
    await setSettings({ sections: { notes: true } });
    const t = await connect();
    data(await tool(t.access_token, "append_note", { note: "shopping", text: "- [ ] bread" }));
    data(await tool(t.access_token, "append_note", { note: "Groceries by hand", text: "pears" }));
    const ops = await inbox();
    expect(ops[0]).toEqual({ id: expect.stringMatching(/^[0-9a-f-]{36}$/), op: "append", noteId: "n-shop", path: "Shopping.md", title: "Shopping", text: "- [ ] bread", addedAt: expect.any(String) });
    expect(ops[1]).toEqual({ id: expect.any(String), op: "append", path: "Hand made.md", title: "Groceries by hand", text: "pears", addedAt: expect.any(String) });

    data(await tool(t.access_token, "create_note", { title: "Packing", text: "- [ ] socks" }));
    data(await tool(t.access_token, "append_note", { note: "packing", text: "- [ ] charger" }));
    const after = await inbox();
    expect(after).toHaveLength(3);
    expect(after[2]).toMatchObject({ op: "create", title: "Packing", text: "- [ ] socks\n- [ ] charger" });

    const before = JSON.stringify(await inbox());
    for (const q of ["n-bank", "SECRET-BANK pins", "SECRET-YES title", "SECRET-UNCLOSED", "pins", "nothing like it"]) {
      const r = await tool(t.access_token, "append_note", { note: q, text: "x" });
      expect(r.isError, q).toBe(true);
      expect(r.content[0].text, q).toContain(`No note matching "${q}"`);
    }
    expect(JSON.stringify(await inbox())).toBe(before);
  });

  it("summarises Notes activity only when shared, without titles", async () => {
    await seed();
    const t = await connect();
    const off = data(await tool(t.access_token, "activity_summary"));
    expect(off.sections.notes).toBeUndefined();
    await setSettings({ sections: { notes: true } });
    const r = await tool(t.access_token, "activity_summary");
    expect(r.content[0].text).not.toMatch(/SECRET/);
    const on = data(r);
    expect(on.sections.notes.edited.count).toBe(1);
    expect(on.recent[0]).toMatchObject({ section: "notes", kind: "edited" });
    expect(on.recent[0].title).toBeUndefined();
  });

  it("are in the tool list and the instructions mention locked notes", async () => {
    const t = await connect();
    const init = (await (await rpc(t.access_token, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "x", version: "1" } })).json()) as any;
    expect(init.result.instructions).toMatch(/Notes/);
    expect(init.result.instructions).toMatch(/Locked notes are never available/);
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = Object.fromEntries(list.result.tools.map((x: any) => [x.name, x]));
    expect(byName.list_notes.annotations.readOnlyHint).toBe(true);
    expect(byName.read_note.annotations.readOnlyHint).toBe(true);
    expect(byName.create_note.annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false });
    expect(byName.append_note.annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false });
  });
});

describe("Notes inbox routes (ops Claude queued, for the app to apply)", () => {
  it("require the app token", async () => {
    expect((await call("/notes/inbox")).status).toBe(401);
    expect((await call("/notes/inbox/ack", { method: "POST", body: JSON.stringify({ ids: [] }) })).status).toBe(401);
    expect((await call("/notes/inbox", { headers: { Authorization: "Bearer nope" } })).status).toBe(401);
  });

  it("list the inbox and acknowledge applied ops", async () => {
    expect(await (await admin("GET", "/notes/inbox")).json()).toEqual({ ops: [] });
    const ops = [
      { id: "a1", op: "create", title: "A", text: "x", addedAt: "2026-12-10T10:00:00Z" },
      { id: "b2", op: "append", noteId: "n1", path: "B.md", title: "B", text: "y", addedAt: "2026-12-10T10:05:00Z" },
    ];
    await env.BACKUP.put(NOTES_INBOX_KEY, JSON.stringify(ops));
    expect(await (await admin("GET", "/notes/inbox")).json()).toEqual({ ops });
    const ack = await admin("POST", "/notes/inbox/ack", { ids: ["a1", 7, "unknown"] });
    expect(ack.status).toBe(200);
    expect(await ack.json()).toEqual({ ops: [ops[1]] });
    expect(await inbox()).toEqual([ops[1]]);
    expect((await admin("POST", "/notes/inbox/ack", { ids: "a1" })).status).toBe(400);
    expect((await admin("POST", "/notes/inbox/ack", "nope")).status).toBe(400);
    expect((await admin("POST", "/notes/inbox/ack")).status).toBe(400);
  });
});
