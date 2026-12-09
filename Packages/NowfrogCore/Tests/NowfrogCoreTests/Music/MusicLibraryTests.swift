import XCTest
@testable import NowfrogCore

final class MusicLibraryTests: XCTestCase {
    func lib() async throws -> MusicLibrary {
        try await MusicLibrary.open(path: ":memory:", now: { 1_000 })
    }

    func testRestoreThenExportIsIdentical() async throws {
        let l = try await lib()
        let s = try parse(dossierExample).get()
        _ = try await l.replace(with: s)
        let out = try await l.snapshot()
        XCTAssertEqual(out, s)
    }

    func testDeviceSettingsSurviveRestore() async throws {
        let l = try await lib()
        try await l.setSetting("player", "{\"q\":1}")
        try await l.setSetting("onboarding.done", "0")
        _ = try await l.replace(with: try parse(dossierExample).get())
        let player = try await l.setting("player")
        let done = try await l.setting("onboarding.done")
        XCTAssertEqual(player, "{\"q\":1}")
        XCTAssertEqual(done, "1")
    }

    func testFailedRestoreLeavesLibraryIntact() async throws {
        let l = try await lib()
        let good = try parse(dossierExample).get()
        _ = try await l.replace(with: good)
        var bad = good
        bad.liked.append(LikedEntry(trackId: "missing0000", likedAt: 1))   // FK violation, skipped validation
        do { _ = try await l.replace(with: bad); XCTFail("should throw") } catch {}
        let out = try await l.snapshot()
        XCTAssertEqual(out, good)
    }

    func testDownloadsOfVanishedTracksRemoved() async throws {
        let l = try await lib()
        try await l.saveTrack(Track(id: "gone0000000", title: "Old", artists: ["X"], durationSec: 100))
        try await l.saveTrack(Track(id: "aaaaaaaaaa1", title: "Fake Song", artists: ["Some Artist"], durationSec: 215))
        try await l.markDownloaded("gone0000000", fileName: "gone0000000.m4a")
        try await l.markDownloaded("aaaaaaaaaa1", fileName: "aaaaaaaaaa1.m4a")
        let removed = try await l.replace(with: try parse(dossierExample).get())
        XCTAssertEqual(removed, ["gone0000000"])
    }

    func testMissingCoverDropped() async throws {
        let l = try await lib()
        _ = try await l.replace(with: try parse(dossierExample).get(), coverExists: { _ in false })
        let out = try await l.snapshot()
        XCTAssertNil(out.playlists[0].coverPath)
    }

    func testSaveTrackKeepsKnownFields() async throws {
        let l = try await lib()
        try await l.saveTrack(Track(id: "t1", title: "A", artists: ["X"], album: "Alb", durationSec: 200, artworkUrl: "u"))
        try await l.saveTrack(Track(id: "t1", title: "A2", artists: ["X"], durationSec: 0))
        let t = try await l.track("t1")
        XCTAssertEqual(t, Track(id: "t1", title: "A2", artists: ["X"], album: "Alb", durationSec: 200, artworkUrl: "u"))
    }

    func testLargeHistory() async throws {
        let l = try await lib()
        var s = try parse(dossierExample).get()
        s.plays = (0..<20_000).map { Play(trackId: "aaaaaaaaaa1", startedAt: Int64($0), listenedSec: 30, counted: true, skipped: false) }
        _ = try await l.replace(with: s)
        let n = try await l.snapshot().plays.count
        XCTAssertEqual(n, 20_000)
    }
}

final class MusicPlayTimesTests: XCTestCase {
    func testCountedPlayTimesSinceAMoment() async throws {
        let l = try await MusicLibrary.open(path: ":memory:", now: { 1_000 })
        let t = Track(id: "t1", title: "A", artists: ["X"], album: "Alb", durationSec: 200, artworkUrl: nil)
        try await l.finishPlay(nil, t, Play(trackId: "t1", startedAt: 5_000, listenedSec: 60, counted: true, skipped: false))
        try await l.finishPlay(nil, t, Play(trackId: "t1", startedAt: 9_000, listenedSec: 3, counted: false, skipped: true))
        try await l.finishPlay(nil, t, Play(trackId: "t1", startedAt: 12_000, listenedSec: 90, counted: true, skipped: false))
        try await l.finishPlay(nil, t, Play(trackId: "t1", startedAt: 1_000, listenedSec: 90, counted: true, skipped: false))
        let times = try await l.countedPlayTimes(sinceMs: 2_000)
        XCTAssertEqual(times, [5_000, 12_000])
    }
}
