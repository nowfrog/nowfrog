import { SELF, env } from "cloudflare:test";

export async function login(password = env.TEST_PASSWORD, ip = "1.1.1.1"): Promise<Response> {
  return SELF.fetch("https://w/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": ip },
    body: JSON.stringify({ password }),
  });
}

export async function token(): Promise<string> {
  const r = await login();
  return ((await r.json()) as { token: string }).token;
}

export async function sha256Hex(data: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function encodePath(p: string): string {
  return p.split("/").map(encodeURIComponent).join("/");
}
