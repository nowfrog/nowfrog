declare module "cloudflare:test" {
  interface ProvidedEnv {
    DB: D1Database;
    BUCKET: R2Bucket;
    APP_PASSWORD: string;
    JWT_SECRET: string;
  }
}
