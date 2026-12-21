import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { parseR2Storage, readStorage, FREE_TIER_BYTES } from "../src/storage";
import { token } from "./helpers";

const ANSWER = {
  data: { viewer: { accounts: [{ r2StorageAdaptiveGroups: [
    // newest first: each bucket counts once, at its latest reading
    { max: { payloadSize: 2_600_000_000, metadataSize: 40_000_000 }, dimensions: { bucketName: "smile-ai", datetime: "2026-12-21T17:00:00Z" } },
    { max: { payloadSize: 600_000_000, metadataSize: 20_000_000 }, dimensions: { bucketName: "nowfrog-backup", datetime: "2026-12-21T17:10:00Z" } },
    { max: { payloadSize: 1_000_000_000, metadataSize: 0 }, dimensions: { bucketName: "smile-ai", datetime: "2026-12-20T17:00:00Z" } },
  ] }] } },
};

describe("R2 storage of the whole account", () => {
  it("counts every bucket once, at its latest reading, biggest first", () => {
    const s = parseR2Storage(ANSWER);
    expect(s.buckets).toEqual([
      { name: "smile-ai", bytes: 2_640_000_000 },
      { name: "nowfrog-backup", bytes: 620_000_000 },
    ]);
    expect(s.usedBytes).toBe(3_260_000_000);
    expect(s.maxBytes).toBe(FREE_TIER_BYTES);
    expect(s.measuredAt).toBe("2026-12-21T17:10:00Z");
  });

  it("asks Cloudflare with the token as a header, for this account only", async () => {
    let seen: Request | undefined;
    const s = await readStorage("tok", "acc", async (req) => {
      seen = req;
      return new Response(JSON.stringify(ANSWER));
    });
    expect(s.usedBytes).toBe(3_260_000_000);
    expect(seen!.headers.get("Authorization")).toBe("Bearer tok");
    expect(await seen!.text()).toContain('accountTag:\\"acc\\"');
  });

  it("an error from Cloudflare is an error, not an empty account", async () => {
    await expect(readStorage("tok", "acc", async () =>
      new Response(JSON.stringify({ errors: [{ message: "not authorized for that account" }] })))).rejects.toThrow(/not authorized/);
  });

  it("needs the app's token, and says when the Worker is not set up", async () => {
    expect((await SELF.fetch("https://w/storage")).status).toBe(401);
    const r = await SELF.fetch("https://w/storage", { headers: { Authorization: `Bearer ${await token()}` } });
    expect(r.status).toBe(503);
  });
});
