# Deploy: Claude connector, full coverage (phone command inbox + write tools)

Additive change. New routes behind the app token: `GET /commands/inbox`, `POST /commands/ack`, `GET /commands/results`.
New R2 keys: `commands/inbox.json` (waiting commands), `commands/results.json` (last 300 results),
`commands/device.json` (the phone's time zone). No new bindings, secrets or crons. New connector tools for every
section (see MCP-COVERAGE.md); destructive ones keep the two-step `confirm_action` flow and now pin the confirmed item
(id + fingerprint) in the pending action. Older app builds ignore the command inbox: queued commands simply wait
until a build with the applier opens.

## Before

- `npx wrangler deployments list` (top id = rollback target).
- `cd worker && npm ci && npx vitest run && npx tsc --noEmit`.

## Deploy

`cd worker && npx wrangler deploy`.

## Verify (no login needed)

- `POST /mcp` without a token → `401`.
- `GET /commands/inbox`, `POST /commands/ack`, `GET /commands/results` without a token → `401`.

## Andrea's steps

1. Install the nowfrog build with the command applier (branch mcp-full-1).
2. In Claude: "remind me to call mum tomorrow at 18:30" → `reminders_create`; open nowfrog → the reminder appears and
   alerts at 18:30; "did it go through?" → `command_status` shows applied.

## Roll back

`npx wrangler rollback <previous version id>`. The `commands/` keys are inert for the old version; delete them in the
dashboard to clean up (queued commands are lost).

## Deployed

- 2026-12-11 from main 2af102a (includes Saved and Notes): version `283c945f-6f93-4909-89f4-e64a3d4c708c`.
- Rollback target: `fd774faf-4534-4959-a361-a7bee51fe092` (main e6e8b0f, Saved without the full connector).
- Checked without a token: `POST /mcp`, `GET /commands/inbox`, `GET /commands/results`, `POST /commands/ack`,
  `GET /saved/inbox`, `GET /notes/inbox` → 401; OAuth metadata → 200.
