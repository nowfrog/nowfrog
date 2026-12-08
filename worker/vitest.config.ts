import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config";
import { pbkdf2Sync } from "node:crypto";
import { ITERATIONS } from "./src/auth";

export const TEST_PASSWORD = "test-password-for-vitest"; // secrets-ok
const SALT = Buffer.from("fixed-test-salt!");
const HASH = `pbkdf2$${ITERATIONS}$${SALT.toString("base64")}$` +
  pbkdf2Sync(TEST_PASSWORD, SALT, ITERATIONS, 32, "sha256").toString("base64");

export default defineWorkersConfig({
  test: {
    poolOptions: {
      workers: {
        singleWorker: true,
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            NOWFROG_PASSWORD_HASH: HASH,
            NOWFROG_TOKEN_SECRET: "test-token-secret", // secrets-ok
            TEST_PASSWORD,
          },
        },
      },
    },
  },
});
