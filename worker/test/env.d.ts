declare module "cloudflare:test" {
  interface ProvidedEnv {
    BACKUP: R2Bucket;
    NOWFROG_PASSWORD_HASH: string;
    NOWFROG_TOKEN_SECRET: string;
    TEST_PASSWORD: string;
  }
}
