# Deploy: Notes for the Claude connector

Additive change. New connector tools `list_notes`, `read_note` (read) and `create_note`, `append_note` (write, run at
once like `rss_add_feed`), all closed until Andrea switches on **Notes** in Settings → Claude (new `notes` key in
`mcp/settings.json`, default off; older settings files read as off). New routes behind the app token:
`GET /notes/inbox` and `POST /notes/inbox/ack`. New R2 key `notes/inbox.json` in the existing bucket. No new bindings,
secrets or crons.

The Worker only reads the notes from the phone backup (`documents/Notes/...`) and never writes them: Claude's new
notes and additions wait in `notes/inbox.json` until the app applies them and acknowledges them. Locked notes (and any
note whose front matter cannot be parsed safely) are never listed, searched, read or appended to. `activity_summary`
includes Notes counts only when Notes is shared, without note titles.

## Before

- `npx wrangler deployments list` (top id = rollback target).
- `cd worker && npm ci && npx vitest run && npx tsc --noEmit`.

## Deploy

`cd worker && npx wrangler deploy`.

## Verify (no login needed)

- `GET /notes/inbox` without a token → `401`.
- `POST /notes/inbox/ack` without a token → `401`.
- In the app: Settings → Claude shows the Notes switch (off) and still loads settings, clients and the log.

## Andrea's steps

1. Install the nowfrog build with the Notes section, and let it back up once (the notes reach R2 under `documents/Notes/`).
2. Settings → Claude → switch on **Notes**.
3. In a Claude chat with the nowfrog connector: "what's on my shopping note?", "make a note with a packing list".
   New notes and additions appear in nowfrog Notes the next time the app opens.

## Roll back

`npx wrangler rollback <previous version id>`. `notes/inbox.json` and the `notes` settings key are inert for the old
version; delete `notes/inbox.json` in the dashboard to clean up (any ops still in it are lost). Switching Notes off in
Settings → Claude closes the tools without a rollback.
