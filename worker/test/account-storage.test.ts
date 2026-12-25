import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { MISSING_PERMISSION, parseAccountBuckets, readAccountStorage } from "../src/account-storage";
import { measureBucket, resetUsageCache, withAccount, OWN_BUCKET } from "../src/usage";
import { env } from "cloudflare:test";
import { token } from "./helpers";

const ANSWER = {
  data: { viewer: { accounts: [{ r2StorageAdaptiveGroups: [
    // newest first: each bucket counts once, at its latest reading
    { max: { payloadSize: 2_600_000_000, metadataSize: 40_000_000, objectCount: 900 }, dimensions: { bucketName: "smile-ai", datetime: "2026-12-25T09:00:00Z" } },
    { max: { payloadSize: 890_000_000, metadataSize: 10_000_000, objectCount: 2600 }, dimensions: { bucketName: "nowfrog-backup", datetime: "2026-12-25T09:10:00Z" } },
    { max: { payloadSize: 1_000_000_000, metadataSize: 0, objectCount: 10 }, dimensions: { bucketName: "smile-ai", datetime: "2026-12-24T09:00:00Z" } },
    { max: { payloadSize: 50_000_000, metadataSize: 0, objectCount: 70 }, dimensions: { bucketName: "exploreit", datetime: "2026-12-25T08:00:00Z" } },
  ] }] } },
};

describe("every R2 bucket of the account", () => {
  it("counts each bucket once, at its latest reading, with its objects, biggest first", () => {
    const a = parseAccountBuckets(ANSWER);
    expect(a).toEqual({
      status: "ok",
      buckets: [
        { name: "smile-ai", bytes: 2_640_000_000, objects: 900 },
        { name: "nowfrog-backup", bytes: 900_000_000, objects: 2600 },
        { name: "exploreit", bytes: 50_000_000, objects: 70 },
      ],
      measuredAt: "2026-12-25T09:10:00Z",
    });
  });

  it("tells a token without Account Analytics Read apart from other errors", async () => {
    const denied = { data: null, errors: [{ message: "not authorized for that account", extensions: { code: "authz" } }] };
    expect(parseAccountBuckets(denied)).toEqual({ status: "missing-permission", message: MISSING_PERMISSION });
    expect(MISSING_PERMISSION).toContain("Account Analytics › Read");
    expect(await readAccountStorage("tok", "acc", async () => new Response("{}", { status: 403 })))
      .toEqual({ status: "missing-permission", message: MISSING_PERMISSION });
    expect(await readAccountStorage("tok", "acc", async () =>
      new Response(JSON.stringify({ errors: [{ message: "Authentication error" }] }), { status: 400 })))
      .toEqual({ status: "missing-permission", message: MISSING_PERMISSION });
    const other = parseAccountBuckets({ errors: [{ message: "query too complex" }] });
    expect(other.status).toBe("unavailable");
  });

  it("never throws: no answer and no setup are statuses", async () => {
    expect((await readAccountStorage("tok", "acc", async () => { throw new Error("network"); })).status).toBe("unavailable");
    expect((await readAccountStorage("tok", "acc", async () => new Response("oops", { status: 502 }))).status).toBe("unavailable");
    expect((await readAccountStorage(undefined, "acc")).status).toBe("not-configured");
    expect((await readAccountStorage("tok", undefined)).status).toBe("not-configured");
  });

  it("asks with the token as a header, for this account, with the object counts", async () => {
    let seen: Request | undefined;
    await readAccountStorage("tok", "acc", async (req) => {
      seen = req;
      return new Response(JSON.stringify(ANSWER));
    });
    expect(seen!.headers.get("Authorization")).toBe("Bearer tok");
    const body = await seen!.text();
    expect(body).toContain('accountTag:\\"acc\\"');
    expect(body).toContain("objectCount");
  });

  it("the account total is this bucket as listed now plus the other buckets' readings", async () => {
    await env.BACKUP.put("documents/a.md", new Uint8Array(1000));
    const own = await measureBucket(env.BACKUP, 10_000_000_000);
    expect(own.bucket).toBe(OWN_BUCKET);
    const u = withAccount(own, parseAccountBuckets(ANSWER));
    // nowfrog-backup's 900 MB reading is replaced by its listing (1000 bytes)
    expect(u.accountUsedBytes).toBe(1000 + 2_640_000_000 + 50_000_000);
    const unknown = withAccount(own, { status: "missing-permission", message: MISSING_PERMISSION });
    expect(unknown.accountUsedBytes).toBeNull();
    expect(unknown.account?.status).toBe("missing-permission");
  });

  it("/usage still answers when the account's storage is not set up, and says so", async () => {
    resetUsageCache();
    const r = await SELF.fetch("https://w/usage", { headers: { Authorization: `Bearer ${await token()}` } });
    expect(r.status).toBe(200);
    const u = (await r.json()) as { account: { status: string }; accountUsedBytes: number | null; bucket: string };
    expect(u.account.status).toBe("not-configured");
    expect(u.accountUsedBytes).toBeNull();
    expect(u.bucket).toBe("nowfrog-backup");
  });
});
