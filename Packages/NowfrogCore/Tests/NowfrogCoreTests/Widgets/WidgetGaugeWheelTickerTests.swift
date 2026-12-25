import Foundation
import Testing
@testable import NowfrogCore

/// The fuel gauge of today's time against the daily limit.
@Suite struct WidgetTimeGaugeTests {
    @Test func theFractionIsUsedOverTheLimit() {
        let g = TimeGauge(usedMinutes: 60, limitMinutes: 240)
        #expect(g.fraction == 0.25)
        #expect(g.hasLimit)
        #expect(g.remaining == 180)
        #expect(g.level == .low)
    }

    @Test func itNeverOverflowsTheDialButSaysSo() {
        let g = TimeGauge(usedMinutes: 300, limitMinutes: 240)
        #expect(g.fraction == 1)
        #expect(g.overflow == 60)
        #expect(g.remaining == 0)
        #expect(g.level == .over)
    }

    @Test func levelsStepUpTowardsTheLimit() {
        #expect(TimeGauge(usedMinutes: 119, limitMinutes: 240).level == .low)
        #expect(TimeGauge(usedMinutes: 120, limitMinutes: 240).level == .mid)
        #expect(TimeGauge(usedMinutes: 204, limitMinutes: 240).level == .high)
        #expect(TimeGauge(usedMinutes: 240, limitMinutes: 240).level == .over)
    }

    @Test func withoutALimitTheDialIsTheDefaultDay() {
        let g = TimeGauge(usedMinutes: 120, limitMinutes: nil)
        #expect(!g.hasLimit)
        #expect(g.limit == Double(TimeLimit.defaultMinutes(.total, .day)))
        #expect(g.fraction == 0.5)
        // a zero or negative limit is no limit
        #expect(!TimeGauge(usedMinutes: 10, limitMinutes: 0).hasLimit)
        #expect(!TimeGauge(usedMinutes: 10, limitMinutes: -5).hasLimit)
    }

    @Test func negativeOrMissingTimeReadsAsZero() {
        #expect(TimeGauge(usedMinutes: -20, limitMinutes: 60).fraction == 0)
        #expect(TimeGauge(usedMinutes: .nan, limitMinutes: 60).fraction == 0)
    }

    @Test func shortDurationsForSmallWidgets() {
        #expect(WidgetDuration.short(0) == "0m")
        #expect(WidgetDuration.short(45) == "45m")
        #expect(WidgetDuration.short(60) == "1h")
        #expect(WidgetDuration.short(90.4) == "1h 30m")
        #expect(WidgetDuration.short(-3) == "0m")
    }
}

/// The backlog wheel: a seeded, repeatable pick that a re-roll always changes.
@Suite struct WidgetBacklogWheelTests {
    @Test func theSameSeedPicksTheSameItem() {
        for seed in [UInt64(0), 1, 42, .max] {
            #expect(BacklogWheel.pick(count: 17, seed: seed) == BacklogWheel.pick(count: 17, seed: seed))
        }
    }

    @Test func picksStayInRange() {
        for seed in UInt64(0)..<500 {
            let p = BacklogWheel.pick(count: 7, seed: seed)!
            #expect((0..<7).contains(p))
        }
    }

    @Test func anEmptyWheelPicksNothingAndOneItemIsAlwaysIt() {
        #expect(BacklogWheel.pick(count: 0, seed: 9) == nil)
        #expect(BacklogWheel.pick(count: 1, seed: 9) == 0)
        #expect(BacklogWheel.reroll(9, count: 1) != 9)
    }

    @Test func aRerollAlwaysLandsSomewhereElse() {
        var seed: UInt64 = 2026
        for _ in 0..<200 {
            let before = BacklogWheel.pick(count: 5, seed: seed)
            seed = BacklogWheel.reroll(seed, count: 5)
            #expect(BacklogWheel.pick(count: 5, seed: seed) != before)
        }
    }

    @Test func everyItemComesUpEventually() {
        var seen = Set<Int>()
        var seed: UInt64 = 1
        for _ in 0..<200 {
            seed = BacklogWheel.reroll(seed, count: 6)
            seen.insert(BacklogWheel.pick(count: 6, seed: seed)!)
        }
        #expect(seen == Set(0..<6))
    }

    @Test func theDailySeedChangesWithTheDay() {
        let rome = calendar("Europe/Rome")
        let a = BacklogWheel.dailySeed(at(2026, 12, 8, 9, 0), calendar: rome)
        #expect(a == BacklogWheel.dailySeed(at(2026, 12, 8, 23, 0), calendar: rome))
        #expect(a != BacklogWheel.dailySeed(at(2026, 12, 9, 9, 0), calendar: rome))
    }

    @Test func candidatesAlternateGamesAndFilms() {
        let g = (0..<3).map { WidgetItem(id: "g\($0)", kind: .game, title: "G\($0)", link: ItemRoute.game("g\($0)").string) }
        let m = (0..<1).map { WidgetItem(id: "\($0)", kind: .movie, title: "M\($0)", link: ItemRoute.movie($0, list: nil).string) }
        #expect(BacklogWheel.candidates(games: g, movies: m, limit: 10).map(\.id) == ["g0", "0", "g1", "g2"])
        #expect(BacklogWheel.candidates(games: g, movies: m, limit: 2).map(\.id) == ["g0", "0"])
    }
}

/// The Presence ticker: change over the window, its direction and the sparkline.
@Suite struct WidgetPresenceTickerTests {
    @Test func theChangeIsLastMinusFirst() {
        let c = PresenceTicker.change([100, 104, 103, 110])
        #expect(c?.delta == 10)
        #expect(c?.percent == 10)
        #expect(c?.direction == .up)
    }

    @Test func fallsAndFlatsHaveTheirDirection() {
        #expect(PresenceTicker.change([200, 150])?.direction == .down)
        #expect(PresenceTicker.change([200, 150])?.percent == -25)
        #expect(PresenceTicker.change([5, 5, 5])?.direction == .flat)
        #expect(PresenceTicker.change([0, 12])?.percent == nil)
        #expect(PresenceTicker.change([12]) == nil)
        #expect(PresenceTicker.change([]) == nil)
    }

    @Test func theSparklineIsNormalisedAndKeepsTheLatestPoints() {
        let s = PresenceTicker.spark([10, 20, 30, 40, 50], maxPoints: 3)
        #expect(s == [0, 0.5, 1])
        #expect(PresenceTicker.spark([10, 30, 20], maxPoints: 10) == [0, 1, 0.5])
    }

    @Test func aFlatLineSitsInTheMiddle() {
        #expect(PresenceTicker.spark([7, 7, 7], maxPoints: 5) == [0.5, 0.5, 0.5])
        #expect(PresenceTicker.spark([], maxPoints: 5) == [])
    }

    @Test func rowsComeFromThePresenceHistory() {
        func snap(_ day: String, _ yt: Double, _ ig: Double?) -> PresenceSnapshot {
            var readings = [PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": yt])]
            if let ig { readings.append(PresenceReading(platform: .instagram, status: .ok, metrics: ["followers": ig])) }
            return PresenceSnapshot(date: day, takenAt: Date(timeIntervalSince1970: 0), readings: readings)
        }
        let history = [snap("2026-12-01", 100, 50), snap("2026-12-02", 110, nil), snap("2026-12-03", 120, 48)]
        let rows = PresenceTicker.rows(history, maxPoints: 14)
        let yt = rows.first { $0.id == "youtube" }
        #expect(yt?.value == 120)
        #expect(yt?.delta == 20)
        #expect(yt?.spark == [0, 0.5, 1])
        #expect(yt?.link == ItemRoute.presence("youtube").string)
        let ig = rows.first { $0.id == "instagram" }
        #expect(ig?.delta == -2)
        #expect(ig?.spark.count == 2)
    }
}
