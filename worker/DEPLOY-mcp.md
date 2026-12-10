# Deploy: Claude connector (remote MCP server on the nowfrog Worker)

Additive change. New public routes: `/.well-known/oauth-protected-resource[/mcp]`, `/.well-known/oauth-authorization-server`,
`/oauth/register|authorize|token|revoke|about`, `/mcp`. New routes behind the app token: `/connector/*` (settings,
grants, audit, shared service logins) and `/rss/inbox`, `/rss/inbox/ack`. New R2 keys under `mcp/` and `rss/inbox.json`
in the existing bucket. No new bindings or secrets: the OAuth signing and the encryption of the shared logins derive
from `NOWFROG_TOKEN_SECRET` + `NOWFROG_PASSWORD_HASH` (changing the password revokes every Claude grant and drops
the shared logins until the app shares them again).

## Before

- `npx wrangler deployments list` (top id = rollback target).
- `cd worker && npm ci && npx vitest run && npx tsc --noEmit`.

## Deploy

`cd worker && npx wrangler deploy` (the two crons stay; the 4-hourly one also prunes the connector's audit log after 90 days).

## Verify (no login needed)

- `POST /mcp` without a token → `401` with `WWW-Authenticate: Bearer resource_metadata=".../.well-known/oauth-protected-resource/mcp"`.
- `GET /.well-known/oauth-protected-resource/mcp` → `resource` = `<origin>/mcp`, `authorization_servers` = `[<origin>]`.
- `GET /.well-known/oauth-authorization-server` → endpoints, `code_challenge_methods_supported: ["S256"]`, `registration_endpoint`.
- In the app: Settings → Claude loads (settings, clients, log).

## Andrea's steps

1. Install the nowfrog build with Settings → Claude. Open it, tap **Share connections** (sends the logins the iPhone
   holds, stored encrypted in R2), switch on Voice Memos / Wardrobe / Finance if wanted, and "Allow Siri & Claude to read amounts" if wanted.
2. Claude (web or app) → Settings → Connectors → **Add custom connector** → URL `https://<nowfrog worker host>/mcp`
   (copy it from Settings → Claude) → Add → Connect → the nowfrog page asks for the nowfrog password → Allow.
3. In a chat, enable the connector and ask ("what's my next episode of Severance?", "add Dune to my watchlist").

## Roll back

`npx wrangler rollback <previous version id>`. The `mcp/` keys are inert for the old version; delete the prefix in
the dashboard to clean up. Remove the connector in Claude.
