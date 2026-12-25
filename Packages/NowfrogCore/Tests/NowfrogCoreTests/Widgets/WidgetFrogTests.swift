import Foundation
import Testing
@testable import NowfrogCore

/// The frog companion: its mood from the day, its line, and the pixel frames it is drawn from.
@Suite struct WidgetFrogMoodTests {
    let rome = calendar("Europe/Rome")

    private func day(done: Int = 0, open: Int = 0, overdue: Int = 0, tv: Double = 0, total: Double = 0, limit: Int? = nil,
                     newEpisodes: Int = 0, eventsLeft: Int = 0) -> FrogDay {
        FrogDay(remindersDone: done, remindersOpen: open, overdue: overdue, tvMinutes: tv, totalMinutes: total,
                limitMinutes: limit, newEpisodes: newEpisodes, eventsLeft: eventsLeft)
    }

    @Test func aQuietDayIsCalm() {
        #expect(FrogMoods.mood(day(), at: at(2026, 12, 8, 10, 0), calendar: rome) == .calm)
    }

    @Test func completingRemindersMakesItHappy() {
        #expect(FrogMoods.mood(day(done: 1, open: 0), at: at(2026, 12, 8, 15, 0), calendar: rome) == .happy)
        #expect(FrogMoods.mood(day(done: 3, open: 2), at: at(2026, 12, 8, 15, 0), calendar: rome) == .happy)
        // one done but more still waiting: not yet
        #expect(FrogMoods.mood(day(done: 1, open: 2), at: at(2026, 12, 8, 15, 0), calendar: rome) == .calm)
    }

    @Test func lateNightAfterLotsOfTVIsSleepy() {
        let lateTV = day(tv: 150)
        #expect(FrogMoods.mood(lateTV, at: at(2026, 12, 8, 23, 30), calendar: rome) == .sleepy)
        #expect(FrogMoods.mood(lateTV, at: at(2026, 12, 9, 1, 0), calendar: rome) == .sleepy)
        // the same TV in the afternoon is not sleepy
        #expect(FrogMoods.mood(lateTV, at: at(2026, 12, 8, 16, 0), calendar: rome) != .sleepy)
        // late at night without much TV: just winding down
        #expect(FrogMoods.mood(day(tv: 30), at: at(2026, 12, 8, 23, 30), calendar: rome) == .calm)
        // 4 h of screen time counts as a lot too
        #expect(FrogMoods.mood(day(total: 300), at: at(2026, 12, 8, 23, 30), calendar: rome) == .sleepy)
    }

    @Test func aNewEpisodeIsExciting() {
        #expect(FrogMoods.mood(day(newEpisodes: 1), at: at(2026, 12, 8, 20, 0), calendar: rome) == .excited)
        // excitement beats a finished list
        #expect(FrogMoods.mood(day(done: 4, newEpisodes: 1), at: at(2026, 12, 8, 20, 0), calendar: rome) == .excited)
        // but not at 1am after a binge
        #expect(FrogMoods.mood(day(tv: 200, newEpisodes: 1), at: at(2026, 12, 9, 1, 0), calendar: rome) == .sleepy)
    }

    @Test func overdueRemindersWorryIt() {
        #expect(FrogMoods.mood(day(done: 3, open: 1, overdue: 1), at: at(2026, 12, 8, 15, 0), calendar: rome) == .worried)
    }

    @Test func fourHoursOfScreenTimeMakeItDizzy() {
        // a fixed 4 h: Time Spent has no limits any more (1.1.2), so the limit plays no part
        #expect(FrogMoods.mood(day(total: 240), at: at(2026, 12, 8, 17, 0), calendar: rome) == .dizzy)
        #expect(FrogMoods.mood(day(total: 250, limit: nil), at: at(2026, 12, 8, 17, 0), calendar: rome) == .dizzy)
        #expect(FrogMoods.mood(day(total: 239), at: at(2026, 12, 8, 17, 0), calendar: rome) == .calm)
        #expect(FrogMoods.mood(day(total: 100, limit: 60), at: at(2026, 12, 8, 17, 0), calendar: rome) == .calm)
        #expect(FrogMoods.line(.dizzy, day: day(total: 250)) == "Lots of screen time. A walk?")
    }

    @Test func aFullAgendaKeepsItBusy() {
        #expect(FrogMoods.mood(day(eventsLeft: 3), at: at(2026, 12, 8, 9, 0), calendar: rome) == .busy)
        #expect(FrogMoods.mood(day(eventsLeft: 2), at: at(2026, 12, 8, 9, 0), calendar: rome) == .calm)
    }

    @Test func everyMoodHasALine() {
        for mood in FrogMood.allCases {
            #expect(!FrogMoods.line(mood, day: day(done: 2, newEpisodes: 1)).isEmpty)
        }
        #expect(FrogMoods.line(.happy, day: day(done: 2)) == "2 done today. Ribbit!")
        #expect(FrogMoods.line(.excited, day: day(newEpisodes: 1)) == "A new episode is out!")
        #expect(FrogMoods.line(.excited, day: day(newEpisodes: 2)) == "2 new episodes are out!")
    }
}

@Suite struct WidgetFrogSpriteTests {
    @Test func everyFrameIsASquareGridOfKnownColours() {
        for mood in FrogMood.allCases {
            let frame = FrogSprite.frame(mood)
            #expect(frame.count == FrogSprite.size, "\(mood) has \(frame.count) rows")
            for row in frame {
                #expect(row.count == FrogSprite.size, "\(mood) row \(row) is \(row.count) wide")
                for ch in row {
                    #expect(ch == "." || FrogSprite.palette[ch] != nil, "\(mood) uses an unknown colour \(ch)")
                }
            }
        }
    }

    @Test func eachMoodLooksDifferent() {
        let frames = FrogMood.allCases.map { FrogSprite.frame($0) }
        #expect(Set(frames).count == FrogMood.allCases.count)
    }

    @Test func theFrogIsSymmetricWhereItShouldBe() {
        // the body (below the eyes) mirrors left to right in the calm frame
        let frame = FrogSprite.frame(.calm)
        for row in frame[6...] {
            #expect(String(row.reversed()) == row, "row \(row) is not symmetric")
        }
    }

    @Test func pixelsGroupByColourForDrawing() {
        let runs = FrogSprite.pixels(.happy)
        let total = runs.values.reduce(0) { $0 + $1.count }
        let filled = FrogSprite.frame(.happy).joined().filter { $0 != "." }.count
        #expect(total == filled)
        #expect(runs["G"]?.isEmpty == false)
    }
}
