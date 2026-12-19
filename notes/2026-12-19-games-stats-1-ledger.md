# games-stats-1 ledger (2026-12-19)

Andrea, on Games › Stats: play time stopped at the year and nothing could be tapped; only part of the data was visible.

## Rules
- One rule for a number and its list: `GameStats.Selection` (NowfrogCore) holds the predicate, `library` counts with it,
  `GameStats.games(_:tags:in:)` lists with it. Hidden games and games in a hidden list are out of both.
- Time played counts every logged session, also of hidden or deleted games, as before and as games_play_time does.
- Week (from Monday) / month / year run up to now, as `GameStats.play` and games_play_time. The tiles said "7 days" and
  "30 days" over these values: only the labels were wrong. Values unchanged, no Worker change. A session dated in the
  future (wrong clock) counts in all time only.
- `GameStats.PlayLog` sorts and dates the log once; periods are cut from it by binary search. Deleted sessions never
  reach it (`ActivityLog.read()`).

## App
- Play Time card: Today, This week, This month, This year, All time, Sessions; 14-day chart, streaks and the five top
  games all open something. Tiles open Play Time on that period; Today opens the day's sessions (the week when zero).
- Play Time screen: Week / Month / Year / All, back as far as the first session; a day bar opens its sessions, a month or
  year bar its own Play Time; every game ranked; sessions of the period; all sessions.
- `GameSessionsView` takes a game or every game, and a period; same swipe / long press edit and delete.
- New Status card. Platforms, genres (See All past ten), ratings, years and months open their games. What a card left
  out is now written and opens too: no platform, no genre, not rated, completed without a date or month.
- Figures are worked out off the main thread when the library (`GamesModel.libraryRevision`), the sessions or the day change.

## Fixed on the way
- A genre written twice in one game counted twice.
- The months card went back for ever; it stops at the first completion, and is not shown without any.

## Tests / CI
- Core tests in CI: 3317, 7 skipped, 0 failures (20 new: GamePlayPeriodsTests 16, GameStatsSelectionTests 4).
- ios-build (xcode-27, Release) 50488648876 on f2445c0 green; the commit after it only adds these lines.
- Not seen on a device: the tap columns over the charts, VoiceOver, large text, light and dark.
