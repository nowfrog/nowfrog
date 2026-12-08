import { env } from "cloudflare:test";
import { beforeEach } from "vitest";
// @ts-ignore: raw imports are resolved by vite
import schema from "../schema.sql?raw";
// @ts-ignore
import activity from "../migrations/004_nowfrog_activity.sql?raw";

function statements(sql: string): string[] {
  return sql.split("\n").filter((l) => !l.trim().startsWith("--")).join("\n")
    .split(";").map((s) => s.trim()).filter(Boolean);
}

beforeEach(async () => {
  await env.DB.batch([...statements(schema), ...statements(activity)].map((s) => env.DB.prepare(s)));
});
