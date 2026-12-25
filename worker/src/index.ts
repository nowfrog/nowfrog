import { Hono } from "hono";
import { AuthEnv, isLocked, issueToken, recordFailure, tokenKey, verifyPassword, verifyToken } from "./auth";
import { backup } from "./backup";
import { photos } from "./photos";
import { presence, runPresence, type PresenceKeys } from "./presence";
import { notes } from "./notes";
import { commands } from "./commands";
import { rss, runRss } from "./rss";
import { saved } from "./saved";
import { inventory, runEbayWatch, type EbayEnv } from "./inventory";
import { youtube } from "./youtube";
import { storage, type StorageKeys } from "./storage";
import { usage } from "./usage";
import { connector } from "./mcp/connector";
import { oauth } from "./mcp/oauth";
import { handleMcp, withConfirm } from "./mcp/server";
import { pruneConnector } from "./mcp/store";
import { allTools } from "./mcp/tools";

type Bindings = AuthEnv & PresenceKeys & StorageKeys & EbayEnv & { BACKUP: R2Bucket; STORAGE_LIMIT_BYTES?: string };
type Env = { Bindings: Bindings };

const app = new Hono<Env>();

app.post("/auth/login", async (c) => {
  const ip = c.req.header("CF-Connecting-IP") ?? "unknown";
  if (isLocked(ip)) return c.json({ error: "Too many attempts, try again later" }, 429);
  let password = "";
  try {
    password = String(((await c.req.json()) as { password?: unknown }).password ?? "");
  } catch {
    return c.json({ error: "Expected JSON {password}" }, 400);
  }
  if (!(await verifyPassword(password, c.env.NOWFROG_PASSWORD_HASH))) {
    recordFailure(ip);
    return c.json({ error: "Wrong password" }, 401);
  }
  return c.json(await issueToken(tokenKey(c.env)));
});

// Claude connector: OAuth discovery/authorization and the MCP endpoint have their own auth (not the app token).
app.route("/", oauth);
const TOOLS = withConfirm(allTools);
app.all("/mcp", (c) => handleMcp(c.req.raw, c.env, TOOLS));

app.use("*", async (c, next) => {
  const h = c.req.header("Authorization") ?? "";
  const token = h.startsWith("Bearer ") ? h.slice(7) : "";
  if (!token || !(await verifyToken(tokenKey(c.env), token))) return c.json({ error: "Unauthorized" }, 401);
  await next();
});

app.get("/health", (c) => c.json({ ok: true }));
app.route("/backup", backup);
app.route("/photos", photos);
app.route("/presence", presence);
app.route("/rss", rss);
app.route("/notes", notes);
app.route("/commands", commands);
app.route("/saved", saved);
app.route("/inventory", inventory);
app.route("/youtube", youtube);
app.route("/storage", storage);
app.route("/usage", usage);
app.route("/connector", connector);

app.notFound((c) => c.json({ error: "Not found" }, 404));
app.onError((err, c) => {
  console.error(err);
  return c.json({ error: "Server error" }, 500);
});

/** Cron triggers (wrangler.jsonc): the daily Presence snapshot, the weekly eBay re-pricing, and the RSS fetch every few hours. */
export const PRESENCE_CRON = "0 5 * * *";
export const EBAY_CRON = "0 4 * * 1";

export default {
  fetch: app.fetch,
  async scheduled(controller: ScheduledController, env: Bindings, ctx: ExecutionContext): Promise<void> {
    const job: Promise<unknown> = controller.cron === PRESENCE_CRON
      ? runPresence(env)
      : controller.cron === EBAY_CRON
        ? runEbayWatch(env)
        : runRss(env).then(async (r) => ({ ...r, pruned: await pruneConnector(env.BACKUP).catch(() => -1) }));
    ctx.waitUntil(job.then((r) => console.log(controller.cron, JSON.stringify(r).slice(0, 500))).catch((e) => console.error(controller.cron, e)));
  },
} satisfies ExportedHandler<Bindings>;
