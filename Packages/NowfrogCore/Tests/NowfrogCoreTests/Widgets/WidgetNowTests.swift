import Foundation
import Testing
@testable import NowfrogCore

/// The "Now" widget: which part of the day it is, what it then shows, and when it changes by itself.
@Suite struct WidgetNowPeriodTests {
    let rome = calendar("Europe/Rome")

    @Test func periodsFollowTheClock() {
        #expect(NowPeriod.at(at(2026, 12, 8, 5, 0), calendar: rome) == .morning)
        #expect(NowPeriod.at(at(2026, 12, 8, 10, 59), calendar: rome) == .morning)
        #expect(NowPeriod.at(at(2026, 12, 8, 11, 0), calendar: rome) == .day)
        #expect(NowPeriod.at(at(2026, 12, 8, 17, 59), calendar: rome) == .day)
        #expect(NowPeriod.at(at(2026, 12, 8, 18, 0), calendar: rome) == .evening)
        #expect(NowPeriod.at(at(2026, 12, 8, 22, 59), calendar: rome) == .evening)
        #expect(NowPeriod.at(at(2026, 12, 8, 23, 0), calendar: rome) == .night)
        #expect(NowPeriod.at(at(2026, 12, 8, 0, 30), calendar: rome) == .night)
        #expect(NowPeriod.at(at(2026, 12, 8, 4, 59), calendar: rome) == .night)
    }

    @Test func boundariesAreThePeriodStartsAfterNow() {
        let now = at(2026, 12, 8, 9, 30)
        let dates = NowPeriod.boundaries(after: now, until: at(2026, 12, 9, 12, 0), calendar: rome)
        #expect(dates.map { wall($0, rome) } == ["2026-12-08 11:00", "2026-12-08 18:00", "2026-12-08 23:00",
                                                 "2026-12-09 05:00", "2026-12-09 11:00"])
    }

    @Test func aBoundaryAtNowIsNotRepeated() {
        let now = at(2026, 12, 8, 18, 0)
        let dates = NowPeriod.boundaries(after: now, until: at(2026, 12, 8, 23, 30), calendar: rome)
        #expect(dates.map { wall($0, rome) } == ["2026-12-08 23:00"])
    }

    @Test func boundariesSurviveTheDaylightSavingNight() {
        // 29 March 2026: the clocks go from 02:00 to 03:00 in Rome; 05:00 still exists.
        let dates = NowPeriod.boundaries(after: at(2026, 3, 28, 23, 30), until: at(2026, 3, 29, 12, 0), calendar: rome)
        #expect(dates.map { wall($0, rome) } == ["2026-03-29 05:00", "2026-03-29 11:00"])
    }

    @Test func eachPeriodShowsItsOwnThingWhenThereIsOne() {
        let all = NowFocus.Inputs(agenda: 2, hasNext: true, hasWatch: true, hasTimeSpent: true)
        #expect(NowFocus.resolve(.morning, all) == .agenda)
        #expect(NowFocus.resolve(.day, all) == .nextUp)
        #expect(NowFocus.resolve(.evening, all) == .watch)
        #expect(NowFocus.resolve(.night, all) == .rest)
    }

    @Test func emptyPeriodsFallBackToSomethingUseful() {
        let nothingToday = NowFocus.Inputs(agenda: 0, hasNext: true, hasWatch: true, hasTimeSpent: false)
        #expect(NowFocus.resolve(.morning, nothingToday) == .nextUp)
        let noWatch = NowFocus.Inputs(agenda: 0, hasNext: true, hasWatch: false, hasTimeSpent: true)
        #expect(NowFocus.resolve(.evening, noWatch) == .nextUp)
        let quiet = NowFocus.Inputs(agenda: 0, hasNext: false, hasWatch: false, hasTimeSpent: false)
        #expect(NowFocus.resolve(.day, quiet) == .rest)
        #expect(NowFocus.resolve(.morning, quiet) == .rest)
        // the night always rests: time spent or not, it nudges towards bed
        #expect(NowFocus.resolve(.night, quiet) == .rest)
    }

    @Test func theNightNudgeIsGentleAndKnowsTheLimit() {
        #expect(NowNudge.line(minutes: 0, limit: nil) == "A quiet day. Sleep well.")
        #expect(NowNudge.line(minutes: 90, limit: 240) == "1h 30m today, well within your limit. Sleep well.")
        #expect(NowNudge.line(minutes: 230, limit: 240) == "3h 50m today, close to your limit. Time to wind down.")
        #expect(NowNudge.line(minutes: 300, limit: 240) == "5h today, past your 4h limit. Screens off, rest now.")
        #expect(NowNudge.line(minutes: 200, limit: nil) == "3h 20m today. Time to wind down.")
        #expect(NowNudge.line(minutes: 45, limit: nil) == "45m today. Sleep well.")
    }
}
