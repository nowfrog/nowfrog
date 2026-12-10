import { Hono } from "hono";
import { listGrants, revokeGrant } from "./oauth";
import { bodyText } from "./util";
import {
  cleanConnections, mergeSettings, readAudit, readConnections, readSettings, writeConnections, writeSettings, SERVICES, type StoreEnv,
} from "./store";

/** Routes for the app's Settings → Claude screen (behind the app's Bearer token, like /backup). */
export const connector = new Hono<{ Bindings: StoreEnv }>();

connector.get("/settings", async (c) => c.json(await readSettings(c.env.BACKUP)));

connector.put("/settings", async (c) => {
  let raw: unknown;
  try {
    raw = await c.req.json();
  } catch {
    return c.json({ error: "Expected JSON" }, 400);
  }
  const next = mergeSettings(await readSettings(c.env.BACKUP), raw);
  if (!next) return c.json({ error: "Expected {sections, financeAmounts}" }, 400);
  await writeSettings(c.env.BACKUP, next);
  return c.json(next);
});

/** Authorized Claude clients, newest first; never the tokens themselves. */
connector.get("/grants", async (c) => {
  const grants = (await listGrants(c.env.BACKUP)).map((g) => ({
    id: g.id, clientName: g.clientName, createdAt: g.createdAt, lastUsedAt: g.lastUsedAt,
  }));
  return c.json({ grants });
});

connector.delete("/grants/:id", async (c) => {
  await revokeGrant(c.env.BACKUP, c.req.param("id"));
  return c.body(null, 204);
});

connector.delete("/grants", async (c) => {
  for (const g of await listGrants(c.env.BACKUP)) await revokeGrant(c.env.BACKUP, g.id);
  return c.body(null, 204);
});

connector.get("/audit", async (c) => {
  const days = Math.min(Math.max(Number(c.req.query("days") ?? 7) || 7, 1), 90);
  const limit = Math.min(Math.max(Number(c.req.query("limit") ?? 200) || 200, 1), 1000);
  return c.json({ entries: await readAudit(c.env.BACKUP, days, limit) });
});

/** Which services Claude can reach (no URLs, no tokens). */
connector.get("/connections", async (c) => {
  const conns = await readConnections(c.env);
  return c.json({ services: Object.fromEntries(SERVICES.map((s) => [s, Boolean(conns[s])])) });
});

/** The app shares the service logins it holds (URL + token per service); replaces the stored set. */
connector.put("/connections", async (c) => {
  const text = await bodyText(c.req.raw, 64_000);
  if (text === null) return c.json({ error: "Too large" }, 413);
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    return c.json({ error: "Expected JSON" }, 400);
  }
  const conns = cleanConnections(raw);
  if (!conns) return c.json({ error: "Expected {services: {id: {url, token}}}" }, 400);
  await writeConnections(c.env, conns);
  return c.json({ services: Object.fromEntries(SERVICES.map((s) => [s, Boolean(conns[s])])) });
});

connector.delete("/connections", async (c) => {
  await c.env.BACKUP.delete("mcp/connections.enc");
  return c.body(null, 204);
});
