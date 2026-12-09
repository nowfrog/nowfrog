# BufferBuddy 2 — deploy notes

What this is: the BufferBuddy Worker (`post-scheduler`) with the bugs from the research dossier fixed and a typed,
multi-channel `/api/v2` for nowfrog's Social › Queue section. Every first-version route keeps its path and answer
shape, so the PWA keeps working. The schema change is additive (new tables and columns only).

`src/` here replaces `src/` in the BufferBuddy project folder; `migrations/` is new there. `public/`, `wrangler.toml`,
`.env` and the secrets stay where they are. Nothing here holds a secret or an account hostname.

## 0. Before you start

- Wrangler 4 in the BufferBuddy folder (`npm i -D wrangler@4 @cloudflare/workers-types hono@4`; the old wrangler 3 also
  works for `deploy`, but `d1 migrations` and `--remote` behave best on 4).
- Run the tests here: `cd backend/bufferbuddy && npm install && npm test && npx tsc --noEmit` (31 tests, local only).

## 1. Back up (mandatory)

From the BufferBuddy project folder:

```bash
# Full D1 dump (schema + data)
npx wrangler d1 export post-scheduler-db --remote --output=backup-bufferbuddy-$(date +%Y%m%d-%H%M).sql
# Copy of the current Worker code
cp -r src src.backup-$(date +%Y%m%d)
```

R2 media is not touched by the migration. The archive backup of 2026-11-07 already holds the videos; take a fresh
one too if anything was uploaded since.

## 2. Copy the files

```bash
cp -r <nowfrog repo>/backend/bufferbuddy/src/*        src/
mkdir -p migrations && cp <nowfrog repo>/backend/bufferbuddy/migrations/*.sql migrations/
```

Add to `wrangler.toml` (inside the existing `[[d1_databases]]` block):

```toml
migrations_dir = "migrations"
```

Recommended (optional) changes in `wrangler.toml`:

```toml
compatibility_date = "2026-11-01"   # B-32; was 2024-01-01

[triggers]
crons = ["0 * * * *"]               # hourly; the fill runs only at the hour chosen in the app (default 08 UTC)
```

With the old daily trigger `0 8 * * *` everything works too; the "hour" setting in the app then has no effect.

## 3. Migrate the database

```bash
npx wrangler d1 migrations list  post-scheduler-db --remote   # shows 0000_initial and 0001_multichannel
npx wrangler d1 migrations apply post-scheduler-db --remote
```

`0000_initial.sql` is the original `schema.sql` (`CREATE TABLE IF NOT EXISTS`, a no-op on the live database).
`0001_multichannel.sql`:
- creates `channels` (seeded from the PWA's cached channel list), `devices`, `login_attempts`;
- adds columns to `drafts` (`channel_name`, `channel_service`, `client_id`, `last_error`, `attempts`, `updated_at`,
  `claimed_at`, `published_at`, `buffer_asset_ids`) and `activity` (`channel_id`, `draft_id`), plus indexes;
- fills `drafts.channel_name/channel_service` from the channels table;
- rewrites `scheduled_at` values to one format (`...:00Z` → `...:00.000Z`, same instant; unparsable values untouched).

Apply the migration BEFORE deploying the code (the new code expects the new columns).

## 4. Secrets (optional but recommended)

```bash
npx wrangler secret put SESSION_SECRET   # any long random string: the PWA cookie becomes an HMAC (B-2b)
npx wrangler secret put TOKEN_SECRET     # any long random string: nowfrog gets a per-device, revocable token (B-2a)
```

Setting `SESSION_SECRET` logs the PWA out once (old cookies stop matching). Without `TOKEN_SECRET` nowfrog uses the
legacy shared token, exactly like the PWA.

## 5. Deploy

```bash
npx wrangler deploy
```

## 6. Verify (read-only checks first)

```bash
BASE=https://<your worker>.workers.dev
TOKEN=...   # from the PWA (localStorage.bb_token) or a fresh POST /api/login
curl -s $BASE/api/v2/version -H "Authorization: Bearer $TOKEN"                       # {"api":2}
curl -s $BASE/api/v2/state   -H "Authorization: Bearer $TOKEN" | head -c 600          # channels + counts + plan
curl -s -o /dev/null -w "%{http_code}\n" $BASE/api/v2/state -H "Accept: application/json"   # 401 (JSON, not HTML)
curl -s -o /dev/null -w "%{http_code} %{content_type}\n" -H "Range: bytes=0-99" $BASE/media/uploads/<an existing file>  # 206
```

Then in the PWA: Home loads, Draft Pool lists drafts (overdue unsent drafts now appear here instead of the Archive),
Archive lists only sent posts. In nowfrog: Social › Queue › Channels › Refresh from Buffer.

Watch the first fill (`wrangler tail`): the log shows one "Queue check"/"Fill complete" per channel.

## 7. Roll back

```bash
cp -r src.backup-<date>/* src/ && npx wrangler deploy
```

The added tables and columns are ignored by the old code, so the database does not need to be restored. Only if
something went wrong with the data: `npx wrangler d1 execute post-scheduler-db --remote --file=backup-bufferbuddy-<stamp>.sql`
into a fresh database (D1 import into the same database fails on existing tables; create a new DB, import, and point
`database_id` at it).

## 2.1 (2026-12-09): channels Buffer refuses

Fixes "GraphQL error: Actor can not access the specified channels." failing the fill. Additive, same routes.

- `migrations/0002_channel_lock.sql`: `channels.is_locked` (INTEGER, default 0). Apply it BEFORE the code.
- The filler asks Buffer for the channel list first (best effort): channels Buffer no longer lists get `missing_since`
  and are not queried; locked channels (`isLocked`, plan limit) are skipped with reason `locked`.
- A channel Buffer refuses ("Actor can not access the specified channels") ends with reason `no_access` on that channel
  only (activity "Channel unavailable"); the other channels fill normally.
- Pending drafts whose date has passed join the queue at its next slot instead of failing with "Scheduled time must be
  in the future" (same rule as Retry, B-21).
- `/api/v2/state` and `/api/v2/channels` channels carry `is_locked`.

Deploy: back up (section 1), copy `src/` and `migrations/`, then
`npx wrangler d1 migrations apply post-scheduler-db --remote` (applies 0002 only) and `npx wrangler deploy`.
Verify: `SELECT id, is_locked, missing_since FROM channels` works; the next fill's activity shows no "Error" for a
locked or removed channel. Roll back: `wrangler rollback <previous version id>`; the extra column is ignored by 2.0.

## What changed (dossier bug ids)

Security: B-1 SQL injection (bound parameters), B-2a per-device revocable tokens + constant-time compare, B-2b HMAC
cookie, B-3a login throttling (10 failures / 15 min / IP), B-3b JSON 400 on bad bodies, B-3c unguessable media names,
B-3d media URLs validated and R2 deletes limited to this Worker's uploads that no other draft uses.

Correctness: B-2 Clear Archive deletes only posts Buffer has (published, or queued with a date over an hour old),
per channel if asked, and overdue unsent drafts show in the Draft Pool; B-4 rate limits/outages leave drafts pending
and stop the run, rejections store `last_error`/`attempts`; B-5 atomic claim + fill lock + stale-claim recovery;
B-6 streaming upload `PUT /api/v2/media` and a Content-Length check on the old upload; B-7 media/metadata/tags/text
validation; B-8 GraphQL variables (no string building) and the Instagram post type sent as an enum; B-9 one date
format; B-10 clamped paging; B-11 deleting a queued post removes it from Buffer first, R2 after the row; B-12 stats
from the stored last fill, `COUNT(*)`; B-13 per-channel filler; B-14 `app.onError` JSON; B-15 queue count follows
pages; B-16 Range/HEAD/ETag on media; B-18 `DELETE /api/v2/media`; B-21 retry clears a past date; B-22 PUT keeps the
channel, 404/409; B-24 delete-post puts the draft back to pending; B-25 30 s manual-fill cool-down; B-26 paused
channels skipped; B-27 `published` status read from Buffer; B-28 id tie-breakers and indexes; B-29 config validation;
B-33 no "Deleted" log for missing ids; B-34 activity insert+trim batched; B-35 `X-Stale` / `stale:true`.

Buffer API (checked against developers.buffer.com, 2026-12): post media now go to Buffer as **asset ids** (upload by
URL to `uploads.buffer.com`, then `assets: [{video: {id}}]`). If the API key lacks the `assets:write` scope (403), the
Worker falls back to the old URL form. Instagram channels that are not Business accounts linked to a Facebook Page are
sent with `schedulingType: notification` (Buffer reminds you in its mobile app; you publish from Instagram). This can
be overridden per channel in the app.

Not changed: B-17 (absolute media URLs; a custom domain would need a URL rewrite), B-23 (no thread editor), B-30/B-31
(PWA cache, local cookies file), B-32 (only recommended above).
