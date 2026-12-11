# Deploy: Saved inbox and the `save_link` connector tool (nowfrog Worker)

Additive change: new routes `GET /saved/inbox` and `POST /saved/inbox/ack` (behind the same Bearer token as
`/backup`), one new MCP tool `save_link` (kind "write": additive, no confirmation step), and one new key in the
existing R2 bucket `nowfrog-backup`: `saved/inbox.json` (at most 500 links). No new bindings, secrets or crons.

The Worker never downloads anything for Saved: it only keeps the link until the iPhone takes it. The phone downloads
the page, video or post itself and acknowledges the link (`POST /saved/inbox/ack {urls}`).

## 1. Before

- Note the currently deployed version: `npx wrangler deployments list` (the top id is the rollback target).
- Back up: nothing to back up (the key is new).
- Run the tests: `cd worker && npm ci && npx vitest run && npx tsc --noEmit`.

## 2. Deploy

`cd worker && npx wrangler deploy`.

## 3. Verify (read-only, with a token from the app or `POST /auth/login`)

- `GET /saved/inbox` → `{"links":[]}`.
- In Claude (connector already added): "save https://example.com to nowfrog" → the tool answers
  `{ url, already_waiting: false, note }`; `GET /saved/inbox` lists it.
- Open nowfrog on the phone: Library → Saved shows the page being downloaded; `GET /saved/inbox` → empty again.

## 4. Roll back

`npx wrangler rollback <previous version id>`. The `saved/` key is harmless to the old version (delete it in the
dashboard if wanted). The app treats a 404 from `/saved/inbox` as "not deployed yet" and keeps working; links
shared from the phone never go through the Worker.
