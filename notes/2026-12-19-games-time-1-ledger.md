# games-time-1 ledger (2026-12-19)

Andrea could not log time played on a game through the Claude connector. Asked for along the way: past days ("three days
ago I played 2 hours of X"), seeing every session of a game, deleting a wrong one. (A bulk history import was considered
and dropped: not wanted.)

## Claude connector (worker/src/mcp/tools/games-time.ts)

- `games_log_session {game, minutes? hours? when?}` (write): one session. Length has one meaning: minutes, or hours with
  decimals, or whole hours plus 0–59 minutes; anything else (hours 2 + minutes 120) is refused. `when`: now by default, a
  local date-time, or a day (today → now, another day → noon, as Finance dates its rows); never the future. Queues
  `games.logSession {sessionId, gameId, title, minutes, at}`.
- `games_play_time {game? limit? offset?}` (read): the phone's `Games/activity.jsonl` is in the backup, so it is read from
  there: the figures of `GameStats.play` (shared fixture `worker/test/fixtures/games-activity.json`, tested on both
  sides), per game, every session with its id, paged. Queued sessions are shown apart, not counted. Says when the log was
  last uploaded and when the phone was last seen.
- `games_delete_session {session}` (confirm): shows game, length and date; pinned by id + fingerprint; queues
  `games.deleteSession {sessionId}`. Also takes back a session still waiting for the phone (commands apply in order).
- `games_update` and its hours now say "expected, not time played" and point to `games_log_session`, and the other way
  round; the server instructions mention it too.

## App

- Removing: the log is append-only and the activity sync's cursor (`activitySent`) counts its lines, so a removal appends
  `{kind: "removed", removes: <id>}`. `ActivityLog.read()` leaves out both lines, so every reader (GameStats, Today,
  Activity, Diary suggestions) follows without changes; `readAll()` is for the sync. Older builds decode the line (the new
  key is ignored) and keep showing the session.
- Sync: lines go in file order, a removal as `DELETE /api/activity/:id` (the HalfFrog Worker already has the route and its
  own tombstones). Past-dated sessions are just the newest lines: tested that nothing is skipped or sent twice.
- Game page: Play Time card (total, sessions, last played, latest three) → See All: every session by month with totals,
  swipe or long press to Edit (= removal + new session in one write) or Delete (asks first). Activity shows 30, See All
  shows everything.
- Fixed: the Activity list, Stats and Today did not follow a logged session until reopened (logging does not change
  `game.ts`). `GamesStore.Snapshot.activityRevision` moves with every session logged, changed or removed.
- Commands: `GamesStore` in `ClaudeCommandStores`. A game the phone lacks (added by Claude a moment ago) → one HalfFrog
  sync first (`SyncEngine.syncAfresh`, which waits for a running one), then a clear failure. Replays are caught by the
  command ledger and by the session id in the log.

## Not kept for later builds

A phone with an older build answers `rejected: unknown command type` and the command is dropped, not kept. Update the app
before using the new tools, or log again (`command_status` shows the rejection).


## Tests / CI and deploy

- Core tests in CI: 3297, 7 skipped, 0 failures. Worker: 377 passed in 22 files (18 new in mcp-games-time), tsc clean.
- CI ios-build (xcode-27, Release): 50477990754 on 8fe7b63 green. main = 39611a0: the same plus one comment in
  worker/src/mcp/tools/phone.ts (worker only, not in the app build; no new CI run).
- Worker deployed from 39611a0: version 4cfc4518-cc4a-4939-8a8d-f165c5ebc6c7; previous (rollback target)
  10118dea-a600-4cc3-85a4-8eb6969804bb (`npx wrangler rollback 10118dea-a600-4cc3-85a4-8eb6969804bb`).
  Checked: /mcp, /commands/inbox, /commands/results, /saved/inbox 401 without a token, OAuth metadata 200, tv_library and
  activity_summary answer. Not seen: tools/list with the new tools (the connector must reconnect first).

## OPEN: the connector cannot reach HalfFrog, so games_log_session fails live

- games_list, shop_inventory, exploreit_photos and social_channels answer "… answered 404" through the connector. These
  four backends are on workers.dev; from outside, HalfFrog has the route (401 without a token), and TVfrog (custom domain)
  works. Likely cause: Cloudflare error 1042, a Worker fetching another workers.dev Worker of the same account. Runtime
  settings and bindings of 10118dea are the same, so it is not from this change.
- Proposed fix, not committed or deployed (needs the owner's go-ahead): in worker/wrangler.jsonc
  `"compatibility_flags": ["global_fetch_strictly_public"]`, deploy, then check games_list. Locally: suite 377 passed, tsc
  and `wrangler deploy --dry-run` clean. Roll back to 4cfc4518-cc4a-4939-8a8d-f165c5ebc6c7.
- games_play_time without a game, or with a game id in the log, and games_delete_session do not need HalfFrog.

## HalfFrog 404: fixed (owner approved the deploy)
- `global_fetch_strictly_public` added to worker/wrangler.jsonc. Live version 6e60422b-62ea-4ffe-9e9d-8b99b1cb581e; rollback 4cfc4518-cc4a-4939-8a8d-f165c5ebc6c7.
- `games_list` answered 404 before the deploy and answers normally after it.
