nowfrog: Andrea's personal iOS super app (Swift 6 / SwiftUI, iOS 26+). Development on Windows, no Mac.
Design: docs/superpowers/specs/2026-12-08-nowfrog-app-design.md. Plans: docs/superpowers/plans/.

## Commands
- Core logic tests: `bash scripts/core-test.sh` (Windows: Swift 6.4.3 toolchain + MSVC via `scripts/swift-win.cmd`; macOS: plain `swift test`)
- Worker tests: `cd worker && npm test && npx tsc --noEmit`
- iOS build (GitHub Actions, macOS runner, unsigned IPA): `gh workflow run ios-build.yml` then `gh run watch`; optimised Release by default, artifacts `nowfrog-release-ipa` and `nowfrog-release-dsym` (symbolicates the phone's reports); `-f configuration=Debug` gives `nowfrog-dev-ipa`, many times slower: not for the phone. Install with SideStore (see C:\Users\nowfrog\dev\spotifrog\docs\setup\sidestore.md).
- Secret scan: `bash scripts/check-secrets.sh` (also the pre-commit hook: `git config core.hooksPath .githooks`).

## Rules
- The repo may become public at any time: never commit passwords, tokens, keys, `CREDENTIALS*` files. Tokens live in the Keychain; Worker secrets via `wrangler secret put`.
- `Packages/NowfrogCore` imports only Foundation (FoundationNetworking under `#if canImport`): it must compile on Windows. Apple-only code (SwiftUI, Keychain, LocalAuthentication, AVFoundation, Vision) lives in `App/`.
- `App/` cannot be compiled on Windows: be careful, group changes, build on CI once per milestone.
- Free Apple ID / SideStore: no push entitlement, no `remote-notification`; app extensions: the Share extension (`NowfrogShare`, App Group `group.com.nowfrog.app`, ad-hoc signed with entitlements in CI so SideStore provisions the group) plus the widget extension (`NowfrogWidgets`, same group: reads `Widgets/snapshot.json` and `Widgets/sidecar.json` written by `App/Widgets/WidgetPublisher`, queues reminder check-offs in `Widgets/Completions/` and counter +1s in `Widgets/CounterTaps/`, keeps its own copy of the last good files in its container and logs read failures and memory warnings to `Widgets/diagnostics.log` (Settings › Diagnostics › Widgets); the snapshot carries the week ahead and a `BGAppRefreshTask` (`WidgetRefresh`) rewrites it when iOS allows; Play/Pause is `ToggleMusicPlaybackIntent` run by the app; never Diary, Photos, money amounts or locked notes; pinned note titles and voice memos only while Today shows their cards); no more extensions: each costs a SideStore App ID.
- Every section starts from Andrea's existing app (logic, features, look) and adapts it; never reinvent. Spotifrog is ported 1:1 including its design.
- User data that is not server-backed lives as open-format files in `Documents/<Folder>/` (visible in Files); internal state in `Library/Application Support/nowfrog/`.
- Interface copy in English.

## Layout
- `project.yml`: XcodeGen spec (the .xcodeproj is generated, never committed).
- `App/`: SwiftUI app target. `Packages/NowfrogCore/`: tested logic. `worker/`: nowfrog Cloudflare Worker (auth, R2 backup, scheduled jobs).
