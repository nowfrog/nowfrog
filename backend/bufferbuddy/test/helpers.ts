import { SELF, env, fetchMock } from "cloudflare:test";

export const ORIGIN = "https://bb.test";

export async function token(): Promise<string> {
  const r = await SELF.fetch(`${ORIGIN}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ password: env.APP_PASSWORD }),
  });
  return ((await r.json()) as { token: string }).token;
}

export async function api(path: string, init: RequestInit & { json?: unknown } = {}, tok?: string): Promise<Response> {
  const t = tok ?? (await token());
  const headers = new Headers(init.headers);
  headers.set("Authorization", `Bearer ${t}`);
  headers.set("Accept", "application/json");
  let body = init.body;
  if (init.json !== undefined) {
    headers.set("Content-Type", "application/json");
    body = JSON.stringify(init.json);
  }
  return SELF.fetch(`${ORIGIN}${path}`, { ...init, headers, body });
}

export async function seedChannel(id: string, service: string, extra: Record<string, unknown> = {}): Promise<void> {
  const cols = ["id", "service", "name", "display_name", ...Object.keys(extra)];
  const vals = [id, service, `${service}-${id}`, `${service} ${id}`, ...Object.values(extra)];
  await env.DB.prepare(`INSERT INTO channels (${cols.join(",")}) VALUES (${cols.map(() => "?").join(",")})`).bind(...vals).run();
}

export async function seedDraft(fields: Record<string, unknown>): Promise<number> {
  const row = { text: "hello", created_at: new Date().toISOString(), status: "pending", ...fields };
  const cols = Object.keys(row);
  const r = await env.DB.prepare(`INSERT INTO drafts (${cols.join(",")}) VALUES (${cols.map(() => "?").join(",")})`)
    .bind(...Object.values(row)).run();
  return r.meta.last_row_id as number;
}

export async function setConfig(key: string, value: string): Promise<void> {
  await env.DB.prepare("INSERT INTO config (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value")
    .bind(key, value).run();
}

export interface BufferCall {
  query: string;
  variables: any;
}

type MockOpts = {
  queues?: Record<string, number>;
  create?: (input: any, n: number) => { status?: number; body: any } | undefined;
  outcomes?: Record<string, { id: string; status: string; sentAt?: string; error?: string }[]>;
  uploads?: boolean;
  /** Buffer's channel list. Not set: the channels query fails (the filler then keeps the stored list). */
  channels?: any[];
  /** Channels this API key may not use: their post queries fail like Buffer's ("Actor can not access…"). */
  denied?: string[];
};

export const BUFFER_CHANNELS = [
  { id: "tt", name: "tiktok", displayName: "TikTok", service: "tiktok", avatar: "", isQueuePaused: false, type: "profile", descriptor: "TikTok", isDisconnected: false, isLocked: false },
  { id: "ig", name: "insta", displayName: "Insta", service: "instagram", avatar: "", isQueuePaused: false, type: "profile", descriptor: "Instagram", isDisconnected: false, isLocked: false },
];

export function bufferChannel(id: string, service: string, extra: Record<string, unknown> = {}) {
  return { id, name: `${service}-${id}`, displayName: `${service} ${id}`, service, avatar: "", isQueuePaused: false, type: "profile",
           descriptor: service, isDisconnected: false, isLocked: false, ...extra };
}

const state: { opts: MockOpts; calls: BufferCall[]; created: number } = { opts: {}, calls: [], created: 0 };
let registered = false;

function graphql(req: { body?: unknown }): { statusCode: number; data: any } {
  const body = JSON.parse(String(req.body));
  state.calls.push(body);
  const opts = state.opts;
  const q: string = body.query;
  const v = body.variables;
  const ok = (data: any) => ({ statusCode: 200, data: JSON.stringify({ data }) });
  const denied = (msg: string) => ({ statusCode: 200, data: JSON.stringify({ data: null, errors: [{ message: msg }] }) });
  const ids: string[] = v?.input?.filter?.channelIds ?? (v?.input?.channelId ? [v.input.channelId] : []);
  if (ids.some((id) => opts.denied?.includes(id))) return denied("Actor can not access the specified channels.");
  if (q.includes("query Pending")) {
    const n = opts.queues?.[v.input.filter.channelIds[0]] ?? 0;
    return ok({ posts: { edges: Array.from({ length: n }, (_, i) => ({ node: { id: `q${i}` } })), pageInfo: { hasNextPage: false, endCursor: null } } });
  }
  if (q.includes("query Outcomes")) {
    const list = opts.outcomes?.[v.input.filter.channelIds[0]] ?? [];
    return ok({ posts: { edges: list.map((o) => ({ node: { id: o.id, status: o.status, dueAt: null, sentAt: o.sentAt ?? null, error: o.error ? { message: o.error } : null } })) } });
  }
  if (q.includes("mutation Create")) {
    state.created++;
    const custom = opts.create?.(v.input, state.created);
    if (custom) return { statusCode: custom.status ?? 200, data: JSON.stringify(custom.body) };
    return ok({ createPost: { __typename: "PostActionSuccess", post: { id: `bp${state.created}`, status: "scheduled" } } });
  }
  if (q.includes("mutation Delete")) return ok({ deletePost: { __typename: "DeletePostSuccess" } });
  if (q.includes("query Channels")) {
    if (!opts.channels) return { statusCode: 500, data: JSON.stringify({ errors: [{ message: "channels not mocked" }] }) };
    return ok({ channels: opts.channels });
  }
  return ok({});
}

/** A fake Buffer API for this test. Returns the GraphQL calls it receives. */
export function mockBuffer(opts: MockOpts = {}): BufferCall[] {
  state.opts = opts;
  state.calls = [];
  state.created = 0;
  fetchMock.activate();
  fetchMock.disableNetConnect();
  if (!registered) {
    registered = true;
    fetchMock.get("https://api.buffer.com").intercept({ path: "/", method: "POST" }).reply(graphql).persist();
    fetchMock.get("https://uploads.buffer.com").intercept({ path: "/uploads/url", method: "POST" })
      .reply(() => (state.opts.uploads === false
        ? { statusCode: 403, data: JSON.stringify({ error: "scope" }) }
        : { statusCode: 200, data: JSON.stringify({ id: "asset1", status: "ready" }) }))
      .persist();
  }
  return state.calls;
}
