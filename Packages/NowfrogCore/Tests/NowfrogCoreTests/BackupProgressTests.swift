import Foundation
import Testing
@testable import NowfrogCore

/// The backup's progress: phase, bytes and files done of the total, the section being sent, speed and time left.
@Suite struct BackupProgressTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func tracker() -> BackupProgressTracker {
        var t = BackupProgressTracker(start: t0)
        t.begin(files: [("Music/a.m4a", 600), ("Music/b.m4a", 300), ("Journal/2026/12/x.md", 100)], at: t0)
        return t
    }

    @Test func startsPreparingWithNothingKnown() {
        let p = BackupProgressTracker(start: t0).progress
        #expect(p.phase == .preparing)
        #expect(p.bytesTotal == 0 && p.filesTotal == 0)
        #expect(p.fraction == 0)
        #expect(p.bytesPerSecond == nil && p.secondsLeft == nil)
    }

    @Test func beginSumsTheFilesToSend() {
        let p = tracker().progress
        #expect(p.phase == .uploading)
        #expect(p.bytesTotal == 1000)
        #expect(p.filesTotal == 3)
        #expect(p.filesDone == 0 && p.bytesSent == 0)
    }

    @Test func countsBytesAndFilesAsTheyGo() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        t.sent(250, at: t0.addingTimeInterval(1))
        t.sent(350, at: t0.addingTimeInterval(2))
        t.finishFile(at: t0.addingTimeInterval(2))
        let p = t.progress
        #expect(p.bytesSent == 600)
        #expect(p.filesDone == 1)
        #expect(abs(p.fraction - 0.6) < 1e-9)
    }

    @Test func aFileFinishedWithoutByteUpdatesCountsItsWholeSize() {
        var t = tracker()
        t.startFile("Music/b.m4a")
        t.finishFile(at: t0.addingTimeInterval(3))
        #expect(t.progress.bytesSent == 300)
        // part of a file sent in pieces, then the rest at the end
        t.startFile("Music/a.m4a")
        t.sent(100, at: t0.addingTimeInterval(4))
        t.finishFile(at: t0.addingTimeInterval(5))
        #expect(t.progress.bytesSent == 900)
    }

    @Test func aFailedFileLeavesTheTotalSoTheBarCanEnd() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        t.sent(100, at: t0.addingTimeInterval(1))
        t.failFile()
        let p = t.progress
        #expect(p.filesDone == 1)
        #expect(p.bytesSent == 100)
        #expect(p.bytesTotal == 500) // 1000 - the 500 never sent
    }

    @Test func showsTheSectionNeverTheFileName() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        #expect(t.progress.section == "Music")
        t.startFile("Journal/2026/12/x.md")
        #expect(t.progress.section == "Journal")
        #expect(BackupProgress.section(of: "Wardrobe/Items/shirt.json") == "Wardrobe")
        #expect(BackupProgress.section(of: "Voice Memos/Idea città.m4a") == "Voice Memos")
        #expect(BackupProgress.section(of: "photo-of-someone.jpg") == "Other files")
    }

    @Test func speedNeedsAFewSecondsOfSending() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        t.sent(100, at: t0.addingTimeInterval(0.5))
        #expect(t.progress.bytesPerSecond == nil)
        #expect(t.progress.secondsLeft == nil)
    }

    @Test func speedAndTimeLeftFromTheBytesSent() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        t.sent(200, at: t0.addingTimeInterval(2))
        t.sent(200, at: t0.addingTimeInterval(4))
        let p = t.progress
        #expect(p.bytesPerSecond == 100)
        #expect(p.secondsLeft == 6) // 600 left at 100 B/s
    }

    @Test func speedFollowsTheRecentPastNotTheWholeBackup() {
        var t = BackupProgressTracker(start: t0, window: 10)
        t.begin(files: [("Music/a.m4a", 100_000)], at: t0)
        t.startFile("Music/a.m4a")
        // fast at first...
        t.sent(10_000, at: t0.addingTimeInterval(1))
        // ...then 100 B/s for a minute
        for s in stride(from: 2, through: 61, by: 1) { t.sent(100, at: t0.addingTimeInterval(Double(s))) }
        let speed = t.progress.bytesPerSecond ?? 0
        #expect(abs(speed - 100) < 1)
    }

    @Test func finishingHasNoTimeLeft() {
        var t = tracker()
        t.startFile("Music/a.m4a")
        t.sent(200, at: t0.addingTimeInterval(2))
        t.sent(200, at: t0.addingTimeInterval(4))
        t.finishing()
        let p = t.progress
        #expect(p.phase == .finishing)
        #expect(p.section == nil)
        #expect(p.secondsLeft == nil)
    }

    @Test func nothingToSendIsComplete() {
        var t = BackupProgressTracker(start: t0)
        t.begin(files: [], at: t0)
        #expect(t.progress.fraction == 1)
    }

    // MARK: Lines for Settings

    @Test func compactLine() {
        var t = tracker()
        #expect(BackupProgressTracker(start: t0).progress.compactLine == "Preparing…")
        t.startFile("Music/a.m4a")
        t.sent(200, at: t0.addingTimeInterval(2))
        t.sent(200, at: t0.addingTimeInterval(4))
        #expect(t.progress.compactLine == "Uploading 0 of 3 files · 40%")
        t.finishing()
        #expect(t.progress.compactLine == "Finishing…")
    }

    @Test func detailLines() {
        var t = BackupProgressTracker(start: t0)
        t.begin(files: [("Music/a.m4a", 30_000_000), ("Music/b.m4a", 50_000_000)], at: t0)
        t.startFile("Music/a.m4a")
        t.sent(2_000_000, at: t0.addingTimeInterval(2))
        t.sent(2_000_000, at: t0.addingTimeInterval(4))
        let p = t.progress
        #expect(p.bytesLine == "4.0 MB of 80.0 MB")
        #expect(p.filesLine == "0 of 2 files")
        #expect(p.speedLine == "1.0 MB/s · about 1 min left")
    }

    @Test func timeLeftWording() {
        #expect(BackupProgress.timeLeft(20) == "less than a minute left")
        #expect(BackupProgress.timeLeft(61) == "about 1 min left")
        #expect(BackupProgress.timeLeft(14 * 60 + 40) == "about 15 min left")
        #expect(BackupProgress.timeLeft(3600 + 5 * 60) == "about 1 h 5 min left")
        #expect(BackupProgress.speed(1_500) == "2 KB/s")
        #expect(BackupProgress.speed(2_500_000) == "2.5 MB/s")
    }
}
