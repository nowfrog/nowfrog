import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { resetBursts } from "../src/mcp/store";
import { admin, call, connect, rpc, tool } from "./mcp-helpers";

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

beforeEach(() => resetBursts());

describe("Saved inbox (links Claude saved, for the app to download)", () => {
  it("lists the inbox and acknowledges what the app saved", async () => {
    expect(((await (await admin("GET", "/saved/inbox")).json()) as any).links).toEqual([]);
    await env.BACKUP.put("saved/inbox.json", JSON.stringify([
      { url: "https://a.test/1", title: "A", addedAt: "2026-12-10T10:00:00Z" },
      { url: "https://b.test/2", addedAt: "2026-12-10T10:05:00Z" },
    ]));
    const r = (await (await admin("GET", "/saved/inbox")).json()) as any;
    expect(r.links.map((l: any) => l.url)).toEqual(["https://a.test/1", "https://b.test/2"]);
    const ack = await admin("POST", "/saved/inbox/ack", { urls: ["https://a.test/1"] });
    expect(ack.status).toBe(200);
    expect(((await ack.json()) as any).links.map((l: any) => l.url)).toEqual(["https://b.test/2"]);
    expect((await admin("POST", "/saved/inbox/ack", { urls: "x" })).status).toBe(400);
    expect(((await (await admin("GET", "/saved/inbox")).json()) as any).files).toEqual([]);
  });

  it("needs the app's token", async () => {
    expect((await call("/saved/inbox")).status).toBe(401);
  });
});

describe("Saved files (sent with saved_add_file, for the app to import)", () => {
  it("lists them apart from the links, serves their bytes, and deletes the transit copy once acknowledged", async () => {
    const t = await connect();
    const content = btoa("# Plan\n\nship it\n");
    const d = data(await tool(t.access_token, "saved_add_file", { filename: "../Plan 2027.md", content_base64: content, title: "Plan", tags: ["work", "work"] }));
    expect(d).toMatchObject({ filename: "Plan 2027.md", bytes: 16 });
    const inbox = (await (await admin("GET", "/saved/inbox")).json()) as any;
    expect(inbox.links).toEqual([]);
    expect(inbox.files).toHaveLength(1);
    expect(inbox.files[0]).toMatchObject({ id: d.id, filename: "Plan 2027.md", bytes: 16, contentType: "text/markdown", title: "Plan", tags: ["work"] });

    const file = await admin("GET", `/saved/files/${d.id}`);
    expect(file.status).toBe(200);
    expect(await file.text()).toBe("# Plan\n\nship it\n");
    expect((await admin("GET", "/saved/files/..%2Fx")).status).toBe(404);
    expect((await admin("GET", "/saved/files/nope")).status).toBe(404);

    const ack = await admin("POST", "/saved/inbox/ack", { urls: [], files: [d.id] });
    expect(ack.status).toBe(200);
    expect(((await ack.json()) as any).files).toEqual([]);
    expect(await env.BACKUP.get(`saved/files/${d.id}`)).toBeNull();
    expect((await admin("GET", `/saved/files/${d.id}`)).status).toBe(404);
  });

  it("an older app's acknowledgement (links only) leaves the files waiting", async () => {
    const t = await connect();
    const d = data(await tool(t.access_token, "saved_add_file", { filename: "a.txt", content_base64: btoa("a") }));
    await env.BACKUP.put("saved/inbox.json", JSON.stringify([{ url: "https://a.test/1", addedAt: "2026-12-10T10:00:00Z" }]));
    await admin("POST", "/saved/inbox/ack", { urls: ["https://a.test/1"] });
    const inbox = (await (await admin("GET", "/saved/inbox")).json()) as any;
    expect(inbox.links).toEqual([]);
    expect(inbox.files.map((f: any) => f.id)).toEqual([d.id]);
  });

  it("refuses a file over 10 MB, bad base64, no filename, both or neither source", async () => {
    const t = await connect();
    const big = "A".repeat(Math.ceil((10 * 1024 * 1024 + 10) / 3) * 4);
    expect(err(await tool(t.access_token, "saved_add_file", { filename: "big.bin", content_base64: big }))).toMatch(/at most 10 MB/);
    expect(err(await tool(t.access_token, "saved_add_file", { filename: "x.txt", content_base64: "not base64!" }))).toMatch(/base64/);
    expect(err(await tool(t.access_token, "saved_add_file", { content_base64: btoa("x") }))).toMatch(/filename/);
    expect(err(await tool(t.access_token, "saved_add_file", { filename: "x.txt", content_base64: btoa("x"), url: "https://e.test/x.pdf" }))).toMatch(/either/);
    expect(err(await tool(t.access_token, "saved_add_file", { filename: "x.txt" }))).toMatch(/either/);
    expect(await env.BACKUP.get("saved/files.json")).toBeNull();
  });

  it("a request too big even for a file is refused before parsing", async () => {
    const t = await connect();
    const huge = "A".repeat(15_000_000);
    const r = await rpc(t.access_token, "tools/call", { name: "saved_add_file", arguments: { filename: "x.bin", content_base64: huge } });
    expect(r.status).toBe(413);
  });

  it("given an address, it is queued like save_link (the file's name as the title)", async () => {
    const t = await connect();
    const d = data(await tool(t.access_token, "saved_add_file", { url: "https://e.test/docs/report.pdf", filename: "Q3 report.pdf" }));
    expect(d).toMatchObject({ url: "https://e.test/docs/report.pdf", already_waiting: false });
    const inbox = (await (await admin("GET", "/saved/inbox")).json()) as any;
    expect(inbox.links).toEqual([expect.objectContaining({ url: "https://e.test/docs/report.pdf", title: "Q3 report" })]);
    expect(inbox.files).toEqual([]);
  });
});
