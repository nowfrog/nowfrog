import { readCappedText } from "../../http";
import type { PapersRecord, Snapshot } from "../../presence";
import { cleanFeeds, INBOX_KEY as RSS_INBOX_KEY, type CacheEntry, type FeedState } from "../../rss";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { listKeys, readJSON, writeJSON } from "../util";
import { schema } from "../validate";
import { callService, changedSince, fingerprint, limitProp, matches, orGone, stripHTML, target } from "./backend";
import { discardUploads, draftChannel, mediaIssues, mediaOf, photoCount, refuseBlocking, socialPhotoProps, uploadPhotos } from "./social-media";

/** Social queue (BufferBuddy v2), RSS (the Worker's own feed cache) and Presence (the Worker's snapshots). */

// MARK: BufferBuddy

export const V2 = "api/v2/";

export function draftOut(d: any) {
  return {
    id: d.id, status: d.status, channel: d.channel_name ?? d.channel_id, service: d.channel_service,
    text: typeof d.text === "string" && d.text.length > 600 ? d.text.slice(0, 600) + "…" : d.text,
    tags: Array.isArray(d.tags) && d.tags.length ? d.tags : undefined, media: Array.isArray(d.media) ? d.media.length : 0,
    media_items: mediaOf(d).length ? mediaOf(d).map((m, i) => ({ position: i + 1, type: m.type })) : undefined,
    scheduled_at: d.scheduled_at ?? undefined, created_at: d.created_at, published_at: d.published_at ?? undefined,
    last_error: d.last_error ?? undefined,
  };
}

export async function getDraft(ctx: ToolCtx, id: number): Promise<any> {
  return callService(ctx, "bufferbuddy", `${V2}drafts/${id}`);
}

/** Text, status, schedule, channel and media: what a confirmed draft must still be when the action runs. */
export const draftFp = (d: any) =>
  fingerprint(d?.text ?? null, d?.status ?? null, d?.scheduled_at ?? null, d?.channel_id ?? null, mediaOf(d).map((m) => m.url));

/** The draft pinned by a confirm tool's summarize(), reloaded by id; gone or changed → refused. */
export async function pinnedDraft(ctx: ToolCtx, a: Record<string, any>): Promise<any> {
  const t = target(a);
  const d = await orGone(getDraft(ctx, Number(t.id)), "draft");
  if (!d || draftFp(d) !== t.fp) throw changedSince("draft");
  return d;
}

function pin(d: any, id: number, extra: Record<string, unknown> = {}) {
  return { target: { id: String(id), fp: draftFp(d) }, ...extra };
}

export const draftId = { type: "integer" as const, minimum: 1, maximum: 1_000_000_000, description: "Draft id from social_queue" };

const socialChannels: Tool = {
  name: "social_channels",
  title: "Social: channels",
  description: "The Social (BufferBuddy) channels with their queue counts and state (paused, disconnected, auto-filler).",
  input: schema({}),
  kind: "read",
  async run(ctx) {
    const list = await callService<any[]>(ctx, "bufferbuddy", `${V2}channels`);
    return {
      channels: (Array.isArray(list) ? list : []).filter((c) => !c.retired_at).map((c) => ({
        id: c.id, service: c.service, name: c.label || c.display_name || c.name, kind: c.kind, counts: c.counts,
        paused: c.is_queue_paused || undefined, disconnected: c.is_disconnected || undefined, auto_filler: c.filler_enabled,
      })),
    };
  },
};

const socialQueue: Tool = {
  name: "social_queue",
  title: "Social: queue and drafts",
  description: "Posts in the Social queue: view all (default), pending (drafts not yet in Buffer), upcoming, overdue or archive (published), optionally for one channel.",
  input: schema({
    view: { type: "string", enum: ["all", "pending", "upcoming", "overdue", "archive"] },
    channel_id: { type: "string", maxLength: 80 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const r = await callService<any>(ctx, "bufferbuddy", `${V2}drafts`, {
      query: { view: a.view ?? "all", channel_id: a.channel_id, limit: a.limit ?? 25, page: 1, sort: "created-desc" },
    });
    return { total: r?.total ?? 0, drafts: ((r?.drafts ?? []) as any[]).map(draftOut) };
  },
};

const socialCreateDraft: Tool = {
  name: "social_create_draft",
  title: "Social: create a draft",
  description:
    "Creates an unscheduled draft in the Social queue (BufferBuddy) for a channel (default: the active one), optionally with photos: " +
    "one by content or address (photo_base64 / photo_url) and more by address (photo_urls), JPEG, PNG or WebP, at most 10 MB each " +
    "(convert HEIC and GIF first; videos only from the app). Photos are uploaded to BufferBuddy like the app's, within the channel's " +
    "limits (X, Bluesky, Mastodon 4, LinkedIn 9, Pinterest 1, YouTube video only, others 10). It is not published; scheduling or " +
    "publishing needs social_schedule_post / social_publish_now and Andrea's confirmation.",
  input: schema({
    text: { type: "string", minLength: 1, maxLength: 5000 },
    channel_id: { type: "string", maxLength: 80 },
    tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    ...socialPhotoProps("A photo for the post"),
  }, ["text"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const body: Record<string, unknown> = { client_id: crypto.randomUUID(), text: a.text, tags: a.tags ?? [], media: [], scheduled_at: null, platform_metadata: {} };
    if (a.channel_id) body.channel_id = a.channel_id;
    const n = photoCount(a);
    if (!n) return { created: draftOut(await callService(ctx, "bufferbuddy", `${V2}drafts`, { method: "POST", body })) };
    // The network's rules are checked before anything is uploaded (the app refuses such a post too).
    const ch = await draftChannel(ctx, a.channel_id);
    const issues = mediaIssues(ch.service, Array(n).fill("image"));
    refuseBlocking(issues);
    const media = await uploadPhotos(ctx, a, "social_create_draft");
    body.channel_id = String(ch.id);
    body.media = media;
    let created: any;
    try {
      created = await callService(ctx, "bufferbuddy", `${V2}drafts`, { method: "POST", body });
    } catch (e) {
      await discardUploads(ctx, media);
      throw e;
    }
    return { created: draftOut(created), photos_added: media.length, warnings: issues.warnings.length ? issues.warnings : undefined };
  },
};

/** What the network will refuse or may not like about the draft's media, for a schedule or publish summary. */
export function mediaNote(d: any): string {
  const i = mediaIssues(d?.channel_service, mediaOf(d).map((m) => m.type), d?.platform_metadata);
  const all = [...i.blocking, ...i.warnings];
  return all.length ? ` (note: ${all.join(" ")})` : "";
}

export function describe(d: any): string {
  const text = String(d?.text ?? "").replace(/\s+/g, " ");
  const media = mediaOf(d);
  const count = (n: number, w: string) => (n ? [`${n} ${w}${n === 1 ? "" : "s"}`] : []);
  const kinds = [...count(media.filter((m) => m.type === "image").length, "photo"), ...count(media.filter((m) => m.type === "video").length, "video")];
  return `draft #${d?.id} on ${d?.channel_name ?? d?.channel_id ?? "the active channel"} ("${text.length > 120 ? text.slice(0, 120) + "…" : text}")` +
    (kinds.length ? `, with ${kinds.join(" and ")}` : "");
}

const socialSchedule: Tool = {
  name: "social_schedule_post",
  title: "Social: schedule a post",
  description: "Prepares scheduling a draft for a date and time (ISO 8601 with time zone). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ draft_id: draftId, scheduled_at: { type: "string", maxLength: 40, description: "e.g. 2026-12-12T09:30:00+01:00" } }, ["draft_id", "scheduled_at"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const t = Date.parse(a.scheduled_at);
    if (!Number.isFinite(t)) throw new ToolError("scheduled_at must be an ISO date-time");
    if (t < ctx.now.getTime() - 60_000) throw new ToolError("scheduled_at is in the past");
    const d = await getDraft(ctx, a.draft_id);
    if (!["pending", "failed"].includes(d?.status)) throw new ToolError(`Draft #${a.draft_id} is ${d?.status}: only pending or failed drafts can be rescheduled`);
    const iso = new Date(t).toISOString();
    return { summary: `Schedule ${describe(d)} for ${iso}${mediaNote(d)}`, args: pin(d, a.draft_id, { scheduled_at: iso }) };
  },
  async run(ctx, a) {
    await pinnedDraft(ctx, a);
    return draftOut(await callService(ctx, "bufferbuddy", `${V2}drafts/${target(a).id}`, { method: "PATCH", body: { scheduled_at: a.scheduled_at } }));
  },
};

const socialPublish: Tool = {
  name: "social_publish_now",
  title: "Social: publish now",
  description: "Prepares publishing a draft immediately through Buffer. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ draft_id: draftId }, ["draft_id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const d = await getDraft(ctx, a.draft_id);
    if (["published", "sending"].includes(d?.status)) throw new ToolError(`Draft #${a.draft_id} is already ${d.status}`);
    return { summary: `Publish ${describe(d)} now${mediaNote(d)}`, args: pin(d, a.draft_id) };
  },
  async run(ctx, a) {
    await pinnedDraft(ctx, a);
    return draftOut(await callService(ctx, "bufferbuddy", `${V2}drafts/${target(a).id}/send-now`, { method: "POST", body: {} }));
  },
};

const socialDelete: Tool = {
  name: "social_delete_draft",
  title: "Social: delete a draft",
  description: "Prepares deleting a draft from the Social queue. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ draft_id: draftId }, ["draft_id"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const d = await getDraft(ctx, a.draft_id);
    return { summary: `Delete ${describe(d)}`, args: pin(d, a.draft_id) };
  },
  async run(ctx, a) {
    await pinnedDraft(ctx, a);
    const id = target(a).id;
    await callService(ctx, "bufferbuddy", `${V2}drafts/${id}`, { method: "DELETE" });
    return { deleted: Number(id) };
  },
};

// MARK: RSS

const FEEDS_KEY = "rss/feeds.json";
const STATE_KEY = "rss/state.json";

const MAX_PARSE = 1_000_000;
const MAX_BODIES = 10;

export interface InboxFeed {
  url: string;
  title?: string;
  folder?: string;
  addedAt: string;
}

function tagText(block: string, tag: string): string | undefined {
  const m = block.match(new RegExp(`<${tag}(?:\\s[^>]*)?>([\\s\\S]*?)</${tag}>`, "i"));
  if (!m) return undefined;
  return stripHTML(m[1].replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1"), 300);
}

/** Titles, links and dates of the items in an RSS or Atom body (the app keeps the full parser). */
export function parseFeedItems(xml: string): { title?: string; items: { title?: string; link?: string; date?: string }[] } {
  const head = xml.split(/<(?:item|entry)[\s>]/i)[0];
  const blocks = xml.match(/<(item|entry)[\s>][\s\S]*?<\/\1>/gi) ?? [];
  return {
    title: tagText(head, "title"),
    items: blocks.slice(0, 50).map((b) => {
      const href = b.match(/<link[^>]*href="([^"]+)"/i)?.[1];
      return {
        title: tagText(b, "title"),
        link: href ?? tagText(b, "link"),
        date: tagText(b, "pubDate") ?? tagText(b, "published") ?? tagText(b, "updated") ?? tagText(b, "dc:date"),
      };
    }),
  };
}

const rssFeeds: Tool = {
  name: "rss_feeds",
  title: "RSS: subscribed feeds",
  description: "The RSS feeds the nowfrog server fetches for Andrea, with the last fetch time and error.",
  input: schema({ query: { type: "string", maxLength: 100 } }),
  kind: "read",
  async run(ctx, a) {
    const feeds = (await readJSON<string[]>(ctx.env.BACKUP, FEEDS_KEY)) ?? [];
    const state = (await readJSON<Record<string, FeedState>>(ctx.env.BACKUP, STATE_KEY)) ?? {};
    const out = feeds.filter((u) => matches(a.query, u)).map((u) => ({ url: u, fetched_at: state[u]?.fetchedAt, error: state[u]?.error }));
    return { total: out.length, feeds: out };
  },
};

const rssLatest: Tool = {
  name: "rss_latest",
  title: "RSS: latest articles",
  description: "Recent articles from the feeds (from the server's cache of the last 14 days), newest first, optionally only from feeds whose URL or title matches `feed`, or articles matching `query`.",
  input: schema({
    feed: { type: "string", maxLength: 200 },
    query: { type: "string", maxLength: 100 },
    days: { type: "integer", minimum: 1, maximum: 14 },
    limit: limitProp,
  }),
  kind: "read",
  async run(ctx, a) {
    const days = a.days ?? 3;
    const keys: string[] = [];
    for (let d = 0; d < days; d++) {
      const day = new Date(ctx.now.getTime() - d * 86_400_000).toISOString().slice(0, 10);
      keys.push(...(await listKeys(ctx.env.BACKUP, `rss/cache/${day}/`, 2000)));
    }
    // Newest body per feed (keys are rss/cache/<day>/<hash>.xml; later days first).
    keys.sort().reverse();
    const seen = new Set<string>();
    const items: { feed?: string; title?: string; link?: string; date?: string }[] = [];
    const since = ctx.now.getTime() - days * 86_400_000;
    let read = 0;
    for (const k of keys) {
      const hash = k.slice(-20);
      if (seen.has(hash)) continue;
      seen.add(hash);
      if (read >= MAX_BODIES) break;
      const o = await ctx.env.BACKUP.get(k);
      if (!o) continue;
      const url = o.customMetadata?.url ?? "";
      if (o.size > MAX_PARSE) {
        await o.body.cancel();
        continue;
      }
      const parsed = parseFeedItems(await o.text());
      read++;
      if (a.feed && !matches(a.feed, url, parsed.title)) continue;
      for (const it of parsed.items) {
        const t = it.date ? Date.parse(it.date) : NaN;
        if (Number.isFinite(t) && t < since) continue;
        if (!matches(a.query, it.title)) continue;
        items.push({ feed: parsed.title ?? url, ...it, date: Number.isFinite(t) ? new Date(t).toISOString() : it.date });
      }
    }
    items.sort((x, y) => String(y.date ?? "").localeCompare(String(x.date ?? "")));
    return { total: items.length, articles: items.slice(0, a.limit ?? 25) };
  },
};

const rssAdd: Tool = {
  name: "rss_add_feed",
  title: "RSS: subscribe to a feed",
  description: "Subscribes to an RSS/Atom feed URL: the server starts fetching it and the app adds it to the subscriptions (feeds.opml) at its next sync.",
  input: schema({
    url: { type: "string", format: "uri", maxLength: 500 },
    folder: { type: "string", maxLength: 80 },
  }, ["url"]),
  kind: "write",
  async run(ctx, a) {
    const clean = cleanFeeds({ feeds: [a.url] });
    if (!clean?.length) throw new ToolError("Not a valid feed URL");
    const url = clean[0];
    let r: Response;
    try {
      r = await ctx.fetch(url, { headers: { Accept: "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.8", "User-Agent": "nowfrog-rss/1.0" }, signal: AbortSignal.timeout(10_000) });
    } catch {
      throw new ToolError("The feed did not answer");
    }
    if (!r.ok) throw new ToolError(`The feed answered ${r.status}`);
    const body = await readCappedText(r, MAX_PARSE).catch(() => "");
    if (!/<(rss|feed|rdf:RDF)[\s>]/i.test(body)) throw new ToolError("That address is not an RSS or Atom feed");
    const title = parseFeedItems(body).title;
    const feeds = (await readJSON<string[]>(ctx.env.BACKUP, FEEDS_KEY)) ?? [];
    const inbox = (await readJSON<InboxFeed[]>(ctx.env.BACKUP, RSS_INBOX_KEY)) ?? [];
    const already = feeds.includes(url);
    if (!already) await writeJSON(ctx.env.BACKUP, FEEDS_KEY, cleanFeeds({ feeds: [...feeds, url] }));
    if (!inbox.some((f) => f.url === url) && inbox.length < 200) {
      inbox.push({ url, title, folder: a.folder, addedAt: ctx.now.toISOString() });
      await writeJSON(ctx.env.BACKUP, RSS_INBOX_KEY, inbox);
    }
    return { url, title, already_subscribed: already, note: "The app adds it to the subscription list at its next RSS sync." };
  },
};

// MARK: Presence

const presenceMetrics: Tool = {
  name: "presence_metrics",
  title: "Presence: online metrics",
  description: "Andrea's latest online presence numbers (YouTube, Scopus, Google Scholar, LinkedIn, TikTok, Instagram) and the change over the last N days.",
  input: schema({ days: { type: "integer", minimum: 1, maximum: 365, description: "Compare with this many days ago (default 30)" } }),
  kind: "read",
  async run(ctx, a) {
    const keys = (await listKeys(ctx.env.BACKUP, "presence/snapshots/", 5000)).sort();
    if (keys.length === 0) return { note: "No snapshots yet" };
    const latest = await readJSON<Snapshot>(ctx.env.BACKUP, keys[keys.length - 1]);
    const target = new Date(ctx.now.getTime() - (a.days ?? 30) * 86_400_000).toISOString().slice(0, 10);
    const baseKey = keys.filter((k) => k.slice(-15, -5) <= target).pop() ?? keys[0];
    const base = baseKey === keys[keys.length - 1] ? null : await readJSON<Snapshot>(ctx.env.BACKUP, baseKey);
    return {
      date: latest?.date,
      compared_with: base?.date,
      platforms: (latest?.readings ?? []).filter((r) => r.status !== "skipped").map((r) => {
        const old = base?.readings.find((x) => x.platform === r.platform && x.status === "ok")?.metrics ?? {};
        const change = Object.fromEntries(Object.entries(r.metrics).filter(([k]) => typeof old[k] === "number").map(([k, v]) => [k, v - old[k]]));
        return { platform: r.platform, status: r.status, metrics: r.metrics, change: Object.keys(change).length ? change : undefined, error: r.error };
      }),
    };
  },
};

const presencePapers: Tool = {
  name: "presence_papers",
  title: "Presence: papers",
  description: "Andrea's academic papers as listed by Scopus and Google Scholar, most cited first, optionally filtered by text or platform.",
  input: schema({ platform: { type: "string", enum: ["scopus", "scholar"] }, query: { type: "string", maxLength: 100 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const rec = await readJSON<PapersRecord>(ctx.env.BACKUP, "presence/papers.json");
    const lists = (rec?.lists ?? []).filter((l) => !a.platform || l.platform === a.platform);
    return {
      updated_at: rec?.updatedAt ?? null,
      lists: lists.map((l) => {
        const papers = l.papers.filter((p) => matches(a.query, p.title, p.authors, p.venue)).sort((x, y) => (y.citations ?? 0) - (x.citations ?? 0));
        return { platform: l.platform, total: l.total, matching: papers.length, papers: papers.slice(0, a.limit ?? 25) };
      }),
    };
  },
};

export const socialTools: Tool[] = [
  socialChannels, socialQueue, socialCreateDraft, socialSchedule, socialPublish, socialDelete,
  rssFeeds, rssLatest, rssAdd, presenceMetrics, presencePapers,
];

export type { CacheEntry };
