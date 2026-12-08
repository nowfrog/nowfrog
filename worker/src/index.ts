import { Hono } from "hono";
import { AuthEnv, isLocked, issueToken, recordFailure, verifyPassword, verifyToken } from "./auth";
import { backup } from "./backup";

type Env = { Bindings: AuthEnv & { BACKUP: R2Bucket } };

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
  return c.json(await issueToken(c.env.NOWFROG_TOKEN_SECRET));
});

app.use("*", async (c, next) => {
  const h = c.req.header("Authorization") ?? "";
  const token = h.startsWith("Bearer ") ? h.slice(7) : "";
  if (!token || !(await verifyToken(c.env.NOWFROG_TOKEN_SECRET, token))) return c.json({ error: "Unauthorized" }, 401);
  await next();
});

app.get("/health", (c) => c.json({ ok: true }));
app.route("/backup", backup);

app.notFound((c) => c.json({ error: "Not found" }, 404));
app.onError((err, c) => {
  console.error(err);
  return c.json({ error: "Server error" }, 500);
});

export default app;
