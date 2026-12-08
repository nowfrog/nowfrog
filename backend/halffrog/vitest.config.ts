import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config";

export default defineWorkersConfig({
  test: {
    setupFiles: ["./test/setup.ts"],
    poolOptions: {
      workers: {
        singleWorker: true,
        // Windows keeps R2 files locked between tests: share storage (tests use distinct ids).
        isolatedStorage: false,
        wrangler: { configPath: "./wrangler.test.jsonc" },
        miniflare: {
          bindings: {
            APP_PASSWORD: "test-password-for-vitest", // secrets-ok
            JWT_SECRET: "test-jwt-secret", // secrets-ok
            IGDB_CLIENT_ID: "test-client",
            IGDB_CLIENT_SECRET: "test-client-secret", // secrets-ok
          },
        },
      },
    },
  },
});
