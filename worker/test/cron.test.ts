import { createExecutionContext, createScheduledController, env, waitOnExecutionContext } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker, { PRESENCE_CRON } from "../src/index";

describe("cron", () => {
  it("the daily trigger stores a Presence snapshot", async () => {
    const ctx = createExecutionContext();
    await worker.scheduled(createScheduledController({ cron: PRESENCE_CRON, scheduledTime: Date.now() }), env, ctx);
    await waitOnExecutionContext(ctx);
    const list = await env.BACKUP.list({ prefix: "presence/snapshots/" });
    expect(list.objects).toHaveLength(1);
  });

  it("the other trigger runs the RSS fetch", async () => {
    const ctx = createExecutionContext();
    await worker.scheduled(createScheduledController({ cron: "30 */4 * * *", scheduledTime: Date.now() }), env, ctx);
    await waitOnExecutionContext(ctx);
    expect(await env.BACKUP.head("rss/state.json")).not.toBeNull();
    expect((await env.BACKUP.list({ prefix: "presence/snapshots/" })).objects).toHaveLength(0);
  });
});
