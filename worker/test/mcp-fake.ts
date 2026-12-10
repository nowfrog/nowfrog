import { afterEach, beforeEach, expect } from "vitest";
import { deps } from "../src/mcp/server";
import { resetBursts } from "../src/mcp/store";
import { admin, call, type ToolResult } from "./mcp-helpers";

/** Fake backends for the connector tests: every outbound call is recorded and answered by `fake.routes`. */

export type Call = { url: string; method: string; headers: Record<string, string>; body: any };

export const fake: { calls: Call[]; routes: (c: Call) => Response | undefined } = { calls: [], routes: () => undefined };

export function installFake(): void {
  const realFetch = deps.fetch;
  beforeEach(() => {
    fake.calls = [];
    fake.routes = () => undefined;
    resetBursts();
    deps.fetch = async (input, init) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      const headers = Object.fromEntries(new Headers(init?.headers).entries());
      let body: any = init?.body;
      try {
        body = typeof body === "string" ? JSON.parse(body) : body;
      } catch {
        // keep raw
      }
      const c = { url, method: init?.method ?? "GET", headers, body };
      fake.calls.push(c);
      return fake.routes(c) ?? new Response("not mocked", { status: 599 });
    };
  });
  afterEach(() => {
    deps.fetch = realFetch;
  });
}

export function json(v: unknown, status = 200): Response {
  return new Response(JSON.stringify(v), { status, headers: { "Content-Type": "application/json" } });
}

export const SERVICES = {
  tvfrog: { url: "https://tv.test/tvfrog/", token: "tv-tok" }, // secrets-ok (fake test fixtures)
  nowmovies: { url: "https://mv.test/nm", token: "nm-tok" }, // secrets-ok (fake test fixtures)
  bookfrog: { url: "https://bk.test/bookfrog/", token: "bk-tok" }, // secrets-ok (fake test fixtures)
  bufferbuddy: { url: "https://bb.test/", token: "bb-tok" }, // secrets-ok (fake test fixtures)
  frogshop: { url: "https://fs.test/", token: "fs-cookie" }, // secrets-ok (fake test fixtures)
  exploreit: { url: "https://ex.test/", token: "ex-tok" }, // secrets-ok (fake test fixtures)
  smileai: { url: "https://sm.test/", token: "sm-tok" }, // secrets-ok (fake test fixtures)
  halffrog: { url: "https://hf.test/", token: "hf-tok" }, // secrets-ok (fake test fixtures)
};

export async function share(): Promise<void> {
  const r = await admin("PUT", "/connector/connections", { services: SERVICES });
  expect(r.status).toBe(200);
}

export function data(r: ToolResult): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

export function err(r: ToolResult): string {
  expect(r.isError, r.content[0].text).toBe(true);
  return r.content[0].text;
}

/** Writes to the backends (anything but GET). */
export function writes(): Call[] {
  return fake.calls.filter((c) => c.method !== "GET");
}

/** A tools/call without a token: the transport answers 401 before any tool runs. */
export async function unauthenticated(name: string): Promise<number> {
  const r = await call("/mcp", {
    method: "POST",
    headers: { "Content-Type": "application/json", "MCP-Protocol-Version": "2025-11-25" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: {} } }),
  });
  return r.status;
}
