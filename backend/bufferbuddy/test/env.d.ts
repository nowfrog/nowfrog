declare module "cloudflare:test" {
  interface ProvidedEnv {
    DB: D1Database;
    R2: R2Bucket;
    APP_PASSWORD: string;
    BUFFER_API_KEY: string;
    TOKEN_SECRET: string;
    SESSION_SECRET: string;
    MAX_QUEUE_SIZE: string;
    TEST_MIGRATIONS: D1Migration[];
  }
}
