// Buffer's GraphQL API (https://developers.buffer.com). Every value travels as a GraphQL variable (B-8): no string
// concatenation, so post text with CR, U+2028 or quotes can no longer break a request.

const API_URL = 'https://api.buffer.com';
const UPLOADS_URL = 'https://uploads.buffer.com';

export interface BufferPost {
  id: string;
  text?: string;
  dueAt?: string | null;
  status?: string;
}

export interface BufferChannel {
  id: string;
  name: string;
  displayName: string;
  service: string;
  avatar: string;
  isQueuePaused: boolean;
  /** Present when the extended channel query works: profile, page, business, account… */
  type?: string;
  descriptor?: string;
  isDisconnected?: boolean;
  isLocked?: boolean;
}

export interface BufferOrg {
  id: string;
  name: string;
}

export interface PendingResult {
  posts: BufferPost[];
  totalCount: number;
}

export interface MediaAsset {
  url: string;
  type: 'image' | 'video';
  altText?: string;
}

export interface CreatePostOpts {
  /** Buffer asset ids (preferred, current API) or public URLs (older API, used when uploads are not available). */
  assets?: { image?: { id: string }; video?: { id: string } }[];
  media?: MediaAsset[];
  scheduledAt?: string;
  mode?: 'addToQueue' | 'shareNext' | 'shareNow' | 'customScheduled';
  schedulingType?: 'automatic' | 'notification';
  metadata?: Record<string, unknown>;
  tagIds?: string[];
}

export interface PostOutcome {
  id: string;
  status: string;
  dueAt: string | null;
  sentAt: string | null;
  error: string | null;
}

/** Buffer said "too many requests": stop the whole run, leave drafts pending (B-4). */
export class BufferRateLimited extends Error {}
/** Network failure or Buffer 5xx: stop the run, leave drafts pending (B-4). */
export class BufferUnavailable extends Error {}
/** The channel's queue is full or the plan limit is reached: stop this channel, leave drafts pending. */
export class BufferLimitReached extends Error {}
/** Buffer refused this post (invalid input, past date, missing media…): the draft fails with this message. */
export class BufferRejected extends Error {}
/**
 * Buffer refuses this API key access to a channel ("Actor can not access the specified channels"): the channel is
 * locked by the plan's channel limit, was removed, or belongs to another organisation. A problem of that channel only.
 */
export class BufferNoAccess extends BufferRejected {}

export function isNoAccessMessage(message: string): boolean {
  return /can ?not access the specified channel/i.test(message);
}

type Fetch = typeof fetch;

async function call(fetcher: Fetch, apiKey: string, query: string, variables: Record<string, unknown> = {}): Promise<any> {
  let res: Response;
  try {
    res = await fetcher(API_URL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}` },
      body: JSON.stringify({ query, variables }),
    });
  } catch (err: any) {
    throw new BufferUnavailable(`Buffer unreachable: ${err?.message ?? err}`);
  }
  if (res.status === 429) {
    const retryAfter = res.headers.get('RateLimit-Reset') || res.headers.get('Retry-After') || '?';
    throw new BufferRateLimited(`Rate limited by Buffer. Try again in a few minutes (reset: ${retryAfter}s)`);
  }
  const raw = await res.text();
  let json: any;
  try {
    json = JSON.parse(raw);
  } catch {
    if (res.status >= 500) throw new BufferUnavailable(`Buffer API error ${res.status}`);
    throw new BufferRejected(`Buffer API returned non-JSON: ${res.status}`);
  }
  if (res.status >= 500) throw new BufferUnavailable(`Buffer API error ${res.status}`);
  if (!res.ok || json.errors) {
    const detail = json.errors ? json.errors.map((e: any) => e.message).join(', ') : JSON.stringify(json).slice(0, 300);
    if (/rate limit/i.test(detail)) throw new BufferRateLimited(detail);
    if (isNoAccessMessage(detail)) throw new BufferNoAccess(`GraphQL error: ${detail}`);
    throw new BufferRejected(res.ok ? `GraphQL error: ${detail}` : `Buffer API error: ${res.status} - ${detail}`);
  }
  return json.data;
}

const CHANNEL_FIELDS_BASIC = 'id name displayName service avatar isQueuePaused';
const CHANNEL_FIELDS_FULL = `${CHANNEL_FIELDS_BASIC} type descriptor isDisconnected isLocked`;

export function createBufferClient(apiKey: string, fetcher: Fetch = fetch) {
  const q = (query: string, variables?: Record<string, unknown>) => call(fetcher, apiKey, query, variables);

  return {
    async getOrganizations(): Promise<BufferOrg[]> {
      const data = await q(`query { account { id organizations { id name } } }`);
      return data.account.organizations;
    },

    async getChannels(organizationId: string): Promise<BufferChannel[]> {
      const run = (fields: string) =>
        q(`query Channels($input: ChannelsInput!) { channels(input: $input) { ${fields} } }`, { input: { organizationId } });
      try {
        return (await run(CHANNEL_FIELDS_FULL)).channels;
      } catch (err) {
        // Older schema without the extra fields: fall back to the fields the first version used.
        if (err instanceof BufferRejected) return (await run(CHANNEL_FIELDS_BASIC)).channels;
        throw err;
      }
    },

    /** Posts waiting in one channel's Buffer queue, following every page (B-15). */
    async getPendingPosts(organizationId: string, channelId: string): Promise<PendingResult> {
      const posts: BufferPost[] = [];
      let after: string | null = null;
      for (let page = 0; page < 20; page++) {
        const data: any = await q(
          `query Pending($input: PostsInput!, $first: Int, $after: String) {
             posts(input: $input, first: $first, after: $after) {
               edges { node { id text dueAt status } }
               pageInfo { hasNextPage endCursor }
             }
           }`,
          {
            input: {
              organizationId,
              sort: [{ field: 'dueAt', direction: 'asc' }],
              filter: { status: ['scheduled'], channelIds: [channelId] },
            },
            first: 100,
            after,
          },
        );
        posts.push(...data.posts.edges.map((e: any) => e.node));
        if (!data.posts.pageInfo?.hasNextPage) break;
        after = data.posts.pageInfo.endCursor;
      }
      return { posts, totalCount: posts.length };
    },

    /** The most recent sent or failed posts of a channel, to tell which queued drafts went out (B-27). */
    async getOutcomes(organizationId: string, channelId: string, first = 50): Promise<PostOutcome[]> {
      const data = await q(
        `query Outcomes($input: PostsInput!, $first: Int) {
           posts(input: $input, first: $first) {
             edges { node { id status dueAt sentAt error { message } } }
           }
         }`,
        {
          input: {
            organizationId,
            sort: [{ field: 'dueAt', direction: 'desc' }],
            filter: { status: ['sent', 'error'], channelIds: [channelId] },
          },
          first,
        },
      );
      return data.posts.edges.map((e: any) => ({
        id: e.node.id,
        status: e.node.status,
        dueAt: e.node.dueAt ?? null,
        sentAt: e.node.sentAt ?? null,
        error: e.node.error?.message ?? null,
      }));
    },

    async createPost(channelId: string, text: string, opts: CreatePostOpts = {}): Promise<BufferPost> {
      const mode = opts.mode ?? (opts.scheduledAt ? 'customScheduled' : 'addToQueue');
      const input: Record<string, unknown> = {
        channelId,
        text,
        schedulingType: opts.schedulingType ?? 'automatic',
        mode,
      };
      if (opts.scheduledAt && mode === 'customScheduled') input.dueAt = opts.scheduledAt;
      if (opts.assets && opts.assets.length > 0) {
        input.assets = opts.assets;
      } else if (opts.media && opts.media.length > 0) {
        // Older Buffer API shape (what the first version sent): public URLs.
        const images = opts.media.filter(m => m.type === 'image');
        const videos = opts.media.filter(m => m.type === 'video');
        const assets: Record<string, unknown> = {};
        if (images.length > 0) {
          assets.images = images.map(i => (i.altText ? { url: i.url, metadata: { altText: i.altText } } : { url: i.url }));
        }
        if (videos.length > 0) assets.video = { url: videos[0].url };
        input.assets = assets;
      }
      if (opts.metadata && Object.keys(opts.metadata).length > 0) input.metadata = opts.metadata;
      if (opts.tagIds && opts.tagIds.length > 0) input.tagIds = opts.tagIds;

      const data = await q(
        `mutation Create($input: CreatePostInput!) {
           createPost(input: $input) {
             __typename
             ... on PostActionSuccess { post { id text dueAt status } }
             ... on MutationError { message }
           }
         }`,
        { input },
      );
      const result = data.createPost;
      if (result?.post) return result.post;
      const message = result?.message ?? 'unknown error';
      if (result?.__typename === 'LimitReachedError') throw new BufferLimitReached(`Buffer limit reached: ${message}`);
      if (result?.__typename === 'UnexpectedError' || result?.__typename === 'RestProxyError') {
        throw new BufferUnavailable(`Buffer could not create the post: ${message}`);
      }
      throw new BufferRejected(`Failed to create post: ${message}`);
    },

    async deletePost(postId: string): Promise<void> {
      const data = await q(
        `mutation Delete($input: DeletePostInput!) {
           deletePost(input: $input) {
             __typename
             ... on MutationError { message }
           }
         }`,
        { input: { id: postId } },
      );
      if (data.deletePost?.message) throw new BufferRejected(`Failed to delete post: ${data.deletePost.message}`);
    },

    /**
     * Hands a public media URL to Buffer's upload service and returns the asset id the current API expects.
     * Returns null when the upload service is not available to this key (older plan/scope): the caller then
     * falls back to the URL form.
     */
    async uploadFromUrl(organizationId: string, url: string, name: string, wait: (ms: number) => Promise<void>): Promise<string | null> {
      let res: Response;
      try {
        res = await fetcher(`${UPLOADS_URL}/uploads/url`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}`, Prefer: 'wait=30' },
          body: JSON.stringify({ url, metadata: { name, organizationId } }),
        });
      } catch (err: any) {
        throw new BufferUnavailable(`Buffer uploads unreachable: ${err?.message ?? err}`);
      }
      if (res.status === 401 || res.status === 403 || res.status === 404) return null;
      if (res.status === 429) throw new BufferRateLimited('Buffer upload rate limit reached');
      if (res.status >= 500) throw new BufferUnavailable(`Buffer uploads error ${res.status}`);
      const body: any = await res.json().catch(() => ({}));
      if (res.status === 422 || !res.ok) throw new BufferRejected(`Buffer could not fetch the media: ${body?.message ?? body?.error ?? res.status}`);
      if (!body.id) throw new BufferRejected('Buffer upload returned no asset id');
      if (body.status !== 'processing') {
        if (body.status === 'failed') throw new BufferRejected('Buffer could not process the media');
        return body.id;
      }
      // Poll: 5 s, then doubling, capped at 60 s (Buffer's guidance); give up after about 3 minutes.
      let delay = 5000;
      for (let i = 0; i < 5; i++) {
        await wait(delay);
        let data: any;
        try {
          data = await q(
            `query Assets($input: AssetsInput!) { assets(input: $input) { edges { node { id status } } } }`,
            { input: { organizationId, ids: [body.id] } },
          );
        } catch (err) {
          // The polling query's input type name is not documented verbatim: never fail the draft because of it.
          if (err instanceof BufferRejected) throw new BufferUnavailable(`Buffer media status unknown: ${err.message}`);
          throw err;
        }
        const node = data.assets?.edges?.[0]?.node;
        if (!node) throw new BufferRejected('Buffer lost the uploaded media');
        if (node.status === 'ready') return node.id;
        if (node.status === 'failed') throw new BufferRejected('Buffer could not process the media');
        delay = Math.min(delay * 2, 60000);
      }
      throw new BufferUnavailable('Buffer is still processing the media; will try again on the next fill');
    },
  };
}

export type BufferClient = ReturnType<typeof createBufferClient>;
