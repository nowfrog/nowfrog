import { defineWorkersConfig, readD1Migrations } from "@cloudflare/vitest-pool-workers/config";
import path from "node:path";

export default defineWorkersConfig(async () => {
  const migrations = await readD1Migrations(path.join(__dirname, "migrations"));
  return {
    test: {
      setupFiles: ["./test/apply-migrations.ts"],
      poolOptions: {
        workers: {
          singleWorker: true,
          isolatedStorage: true,
          wrangler: { configPath: "./wrangler.test.toml" },
          miniflare: {
            bindings: {
              TEST_MIGRATIONS: migrations,
              APP_PASSWORD: "test-password", // secrets-ok
              BUFFER_API_KEY: "test-buffer-key", // secrets-ok
              TOKEN_SECRET: "test-token-secret", // secrets-ok
              SESSION_SECRET: "test-session-secret", // secrets-ok
            },
          },
        },
      },
    },
  };
});
