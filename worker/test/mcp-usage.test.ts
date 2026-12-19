import { env } from "cloudflare:test";
import { expect, it } from "vitest";
import { countUsage, DAILY_CALLS, DAILY_WRITES } from "../src/mcp/store";

const day = new Date("2031-03-04T10:00:00Z");
const key = "mcp/usage/2031-03-04.json";
const set = (calls: number, writes: number) => env.BACKUP.put(key, JSON.stringify({ g: { calls, writes } }));

it("allows 2000 changes and 10000 calls a day, then stops until the next UTC day", async () => {
  expect([DAILY_WRITES, DAILY_CALLS]).toEqual([2000, 10_000]);

  await set(1999, 1999);
  expect(await countUsage(env.BACKUP, "g", true, day)).toBeNull();
  expect(await countUsage(env.BACKUP, "g", true, day)).toMatch(/limit of changes/);
  expect(await countUsage(env.BACKUP, "g", false, day)).toBeNull();

  await set(9999, 0);
  expect(await countUsage(env.BACKUP, "g", false, day)).toBeNull();
  expect(await countUsage(env.BACKUP, "g", false, day)).toMatch(/limit of tool calls/);
  expect(await countUsage(env.BACKUP, "g", true, new Date("2031-03-05T00:00:00Z"))).toBeNull();
});
