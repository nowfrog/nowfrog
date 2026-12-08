import Foundation
import XCTest
@testable import NowfrogCore

/// A call the test answers by hand; results given before the call wait for it.
final class Answer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<T, Error>] = []
    private var ready: [Result<T, Error>] = []
    private var count = 0

    var calls: Int { lock.withLock { count } }

    func wait() async throws -> T {
        try await withCheckedThrowingContinuation { c in
            let r: Result<T, Error>? = lock.withLock {
                count += 1
                if !ready.isEmpty { return ready.removeFirst() }
                waiters.append(c)
                return nil
            }
            if let r { c.resume(with: r) }
        }
    }

    func open(_ r: Result<T, Error>) {
        let c: CheckedContinuation<T, Error>? = lock.withLock {
            if waiters.isEmpty { ready.append(r); return nil }
            return waiters.removeFirst()
        }
        c?.resume(with: r)
    }
}

/// Yields until `cond` holds (tasks on the main actor and the gates get to run).
@MainActor
func eventually(_ cond: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
    for _ in 0..<20_000 {
        if cond() { return }
        await Task.yield()
    }
    XCTFail("condition never held", file: file, line: line)
}

/// Lets queued tasks run (to check that something did NOT happen).
@MainActor
func settle() async { for _ in 0..<500 { await Task.yield() } }

private struct Boom: Error {}

private func gen(_ id: String, _ tracks: [String] = ["t1"]) -> GeneratedPlaylist {
    GeneratedPlaylist(id: id, title: id, subtitle: "", periodKey: "p", tracks: tracks.map { Track(id: $0, title: $0, artists: ["a"], durationSec: 200) },
                      generatedAt: 0)
}

private func rel(_ id: String) -> NewRelease { NewRelease(AlbumSummary(id: id, title: id, artists: ["a"]), reason: .followed) }

/// Gates of the Home feed's sources and the feed under test.
@MainActor
final class HomeHarness {
    let stored = Answer<StoredDiscovery>()
    let weekly = Answer<GeneratedPlaylist?>()
    let mixes = Answer<[GeneratedPlaylist]>()
    let releases = Answer<[NewRelease]>()
    let invalidate = Answer<Void>()
    let delay = Answer<Void>()
    var feed: HomeFeed!

    init() {
        let s = stored, w = weekly, m = mixes, r = releases, i = invalidate, d = delay
        feed = HomeFeed(deps: HomeFeed.Deps(
            stored: { try await s.wait() }, weekly: { try await w.wait() }, dailyMixes: { try await m.wait() },
            newReleases: { try await r.wait() }, invalidateNewReleases: { try await i.wait() },
            sleep: { ms in XCTAssertEqual(ms, HomeFeed.generationDelayMs); try? await d.wait() }))
    }

    var generations: Int { weekly.calls }
    func openStored(_ weekly: GeneratedPlaylist? = nil, _ mixes: [GeneratedPlaylist] = [], _ releases: [NewRelease] = []) {
        stored.open(.success(StoredDiscovery(weekly: weekly, mixes: mixes, releases: releases)))
    }
}

/// SF state/discovery.test.ts "Home: mix, Scoperte e Nuove uscite".
final class HomeFeedTests: XCTestCase {
    @MainActor func testShowsStoredAtOnceAndGeneratesAfterDelay() async {
        let h = HomeHarness()
        XCTAssertEqual(HomeFeed.generationDelayMs, 3000)
        h.feed.request()
        h.openStored(gen("weekly"), [gen("daily:1")], [rel("r1")])
        await eventually { h.feed.state.loaded }
        XCTAssertEqual(h.feed.state.weekly?.id, "weekly")
        XCTAssertEqual(h.feed.state.mixes.map(\.id), ["daily:1"])
        XCTAssertEqual(h.feed.state.releases.map(\.id), ["r1"])
        await settle()
        XCTAssertEqual(h.generations, 0)
        h.delay.open(.success(()))
        await eventually { h.generations == 1 }
        await eventually { h.mixes.calls == 1 && h.releases.calls == 1 }
    }

    @MainActor func testEachResultUpdatesItsSectionWhenItArrives() async {
        let h = HomeHarness()
        h.feed.request()
        h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 1 && h.releases.calls == 1 && h.mixes.calls == 1 }
        h.mixes.open(.success([gen("daily:1"), gen("daily:2")]))
        await eventually { h.feed.state.mixes.count == 2 }
        XCTAssertNil(h.feed.state.weekly)
        h.weekly.open(.success(gen("weekly")))
        await eventually { h.feed.state.weekly != nil }
        XCTAssertEqual(h.feed.state.releases, [])
        h.releases.open(.success([rel("x")]))
        await eventually { h.feed.state.releases.count == 1 }
    }

    @MainActor func testOneGenerationAtATime() async {
        let h = HomeHarness()
        h.feed.request()
        h.feed.request()   // during the wait
        h.openStored(); h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 1 }
        h.feed.request()   // during the generation
        h.openStored()
        await settle()
        XCTAssertEqual(h.generations, 1)
        h.weekly.open(.success(nil)); h.mixes.open(.success([])); h.releases.open(.success([]))
        await settle()
        // finished: a new request generates again (after the wait)
        h.feed.request()
        h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 2 }
    }

    @MainActor func testAfterOnboardingInvalidatesAndGeneratesAgainEvenIfOneIsRunning() async {
        let h = HomeHarness()
        h.feed.request()
        h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 1 }
        h.feed.refreshAfterOnboarding()
        h.invalidate.open(.success(()))
        await eventually { h.invalidate.calls == 1 }
        await settle()
        XCTAssertEqual(h.generations, 1)
        h.weekly.open(.success(nil)); h.mixes.open(.success([])); h.releases.open(.success([]))
        h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 2 }
    }

    @MainActor func testAfterOnboardingInvalidateFailureStillGenerates() async {
        let h = HomeHarness()
        h.feed.refreshAfterOnboarding()
        h.invalidate.open(.failure(Boom()))
        h.openStored()
        h.delay.open(.success(()))
        await eventually { h.generations == 1 }
    }

    @MainActor func testFailedGenerationKeepsWhatWasThere() async {
        let h = HomeHarness()
        h.feed.request()
        h.openStored(gen("weekly"), [gen("daily:1")], [rel("old")])
        await eventually { h.feed.state.loaded }
        h.delay.open(.success(()))
        await eventually { h.generations == 1 }
        h.weekly.open(.failure(Boom()))
        h.mixes.open(.success([gen("daily:2")]))
        h.releases.open(.failure(Boom()))
        await eventually { h.feed.state.mixes.map(\.id) == ["daily:2"] }
        await settle()
        XCTAssertEqual(h.feed.state.weekly?.id, "weekly")
        XCTAssertEqual(h.feed.state.releases.map(\.id), ["old"])
    }

    @MainActor func testLateStoredReadDoesNotOverwriteGeneration() async {
        let h = HomeHarness()
        h.feed.request()
        h.delay.open(.success(()))
        await eventually { h.generations == 1 && h.mixes.calls == 1 }
        h.mixes.open(.success([gen("daily:new")]))
        await eventually { h.feed.state.mixes.map(\.id) == ["daily:new"] }
        h.openStored(gen("weekly"), [gen("daily:old")])
        await eventually { h.feed.state.loaded }
        XCTAssertEqual(h.feed.state.mixes.map(\.id), ["daily:new"])
        XCTAssertEqual(h.feed.state.weekly?.id, "weekly")
    }

    @MainActor func testStoredReadFailureStillLoads() async {
        let h = HomeHarness()
        h.feed.request()
        h.stored.open(.failure(Boom()))
        await eventually { h.feed.state.loaded }
        XCTAssertNil(h.feed.state.weekly)
    }

    @MainActor func testSimultaneousStoredReadsShareOneRead() async {
        let h = HomeHarness()
        let feed = h.feed!
        let a = Task { await feed.loadStored() }
        let b = Task { await feed.loadStored() }
        await eventually { h.stored.calls == 1 }
        h.openStored(nil, [gen("daily:1")])
        await a.value; await b.value
        XCTAssertEqual(h.stored.calls, 1)
        XCTAssertEqual(h.feed.state.mixes.count, 1)
    }

    @MainActor func testPlaylistLookup() async {
        let h = HomeHarness()
        XCTAssertNil(h.feed.playlist("weekly"))
        h.openStored(gen("weekly"), [gen("daily:1")])
        await h.feed.loadStored()
        XCTAssertEqual(h.feed.playlist("weekly")?.id, "weekly")
        XCTAssertEqual(h.feed.playlist("daily:1")?.id, "daily:1")
        XCTAssertNil(h.feed.playlist("daily:9"))
    }
}

/// Saved value, writes and player notifications seen by the familiarity setting.
@MainActor
final class SettingProbe {
    var saved: String?
    var writes: [String] = []
    var refreshes = 0
    var failures = 0
    var failSave = false
    let sleeps = Answer<Void>()

    func save(_ value: String) throws {
        if failSave { throw Boom() }
        writes.append(value)
        saved = value
    }

    func make(_ initial: String? = nil, readGate: Answer<String?>? = nil) -> FamiliaritySetting {
        saved = initial
        let sleeps = self.sleeps
        return FamiliaritySetting(deps: FamiliaritySetting.Deps(
            read: {
                if let readGate { return try await readGate.wait() }
                return await self.saved
            },
            save: { value in try await self.save(value) },
            sleep: { ms in XCTAssertEqual(ms, FamiliaritySetting.debounceMs); try? await sleeps.wait() },
            onSaved: { self.refreshes += 1 },
            onSaveFailed: { self.failures += 1 }))
    }
}

/// SF state/discovery.test.ts "impostazioni della scoperta" (the familiarity slider).
final class FamiliaritySettingTests: XCTestCase {
    @MainActor func testDefaultsWithoutSavedValue() async {
        let p = SettingProbe()
        let s = p.make()
        XCTAssertEqual(s.value, 0.3)
        await s.load()
        XCTAssertTrue(s.loaded)
        XCTAssertEqual(s.value, 0.3)
    }

    @MainActor func testLoadsSavedValue() async {
        let s = SettingProbe().make("0.8")
        await s.load()
        XCTAssertEqual(s.value, 0.8)
    }

    @MainActor func testSavesOnceAfterTheLastMove() async {
        XCTAssertEqual(FamiliaritySetting.debounceMs, 600)
        let p = SettingProbe()
        let s = p.make()
        await s.load()
        s.set(0.5)
        s.set(0.6)
        s.set(0.7)
        XCTAssertEqual(s.value, 0.7)
        p.sleeps.open(.success(())); p.sleeps.open(.success(())); p.sleeps.open(.success(()))
        await eventually { p.refreshes == 1 }
        await settle()
        XCTAssertEqual(p.writes, ["0.7"])
        XCTAssertEqual(p.refreshes, 1)
    }

    @MainActor func testBackToSavedValueDoesNotWrite() async {
        let p = SettingProbe()
        let s = p.make("0.4")
        await s.load()
        s.set(0.9)
        s.set(0.4)
        p.sleeps.open(.success(())); p.sleeps.open(.success(()))
        await settle()
        XCTAssertEqual(p.writes, [])
        XCTAssertEqual(p.refreshes, 0)
    }

    @MainActor func testClampedToUnitRange() async {
        let p = SettingProbe()
        let s = p.make()
        await s.load()
        s.set(1.7)
        XCTAssertEqual(s.value, 1)
        p.sleeps.open(.success(()))
        await eventually { p.writes == ["1"] }
        s.set(-3)
        XCTAssertEqual(s.value, 0)
        p.sleeps.open(.success(()))
        await eventually { p.writes == ["1", "0"] }
        s.set(0.333)
        p.sleeps.open(.success(()))
        await eventually { p.writes == ["1", "0", "0.33"] }
    }

    @MainActor func testSaveFailureRevertsAndDoesNotRefresh() async {
        let p = SettingProbe()
        let s = p.make("0.4")
        await s.load()
        p.failSave = true
        s.set(0.9)
        p.sleeps.open(.success(()))
        await eventually { p.failures == 1 }
        await eventually { s.value == 0.4 }
        XCTAssertEqual(p.refreshes, 0)
    }

    @MainActor func testChangeBeforeLoadIsNotOverwritten() async {
        let p = SettingProbe()
        let read = Answer<String?>()
        let s = p.make(readGate: read)
        let loading = Task { await s.load() }
        await eventually { read.calls == 1 }
        s.set(0.9)
        read.open(.success("0.1"))
        await loading.value
        XCTAssertEqual(s.value, 0.9)
        p.sleeps.open(.success(()))
        await eventually { p.writes == ["0.9"] }
    }
}

/// Events and stations played by the radio starter.
@MainActor
final class RadioProbe {
    var events: [RadioStarter.Event] = []
    var played: [StationStart] = []
    var failPlay = false

    func make(_ start: @escaping @Sendable (RadioSeed) async throws -> StationStart) -> RadioStarter {
        RadioStarter(start: start, play: { s in
            if self.failPlay { throw Boom() }
            self.played.append(s)
        }, notify: { e in self.events.append(e) })
    }
}

private let radioCtx = PlayContext(type: .radio, id: "mine", title: "La tua radio")
private func station(_ ids: String...) -> StationStart {
    StationStart(tracks: ids.map { Track(id: $0, title: $0, artists: ["a"], durationSec: 200) }, context: radioCtx)
}

/// SF state/discovery.test.ts "startRadio".
final class RadioStarterTests: XCTestCase {
    @MainActor func testPreparesThenPlaysFromFirstTrack() async {
        let p = RadioProbe()
        let s = station("r1", "r2")
        await p.make { _ in s }.start(.mine)
        XCTAssertEqual(p.events, [.preparing])
        XCTAssertEqual(p.played, [s])
    }

    @MainActor func testStationFailureNotifies() async {
        let p = RadioProbe()
        await p.make { _ in throw Boom() }.start(.mine)
        XCTAssertEqual(p.events, [.preparing, .failed])
        XCTAssertEqual(p.played, [])
    }

    @MainActor func testEmptyStationIsAnError() async {
        let p = RadioProbe()
        let s = station()
        await p.make { _ in s }.start(.mine)
        XCTAssertEqual(p.events, [.preparing, .failed])
        XCTAssertEqual(p.played, [])
    }

    @MainActor func testPlayFailureNotifies() async {
        let p = RadioProbe()
        p.failPlay = true
        let s = station("r1")
        await p.make { _ in s }.start(.mine)
        XCTAssertEqual(p.events, [.preparing, .failed])
    }

    @MainActor func testLastRequestedRadioWins() async {
        let p = RadioProbe()
        let first = Answer<StationStart>()
        let a = station("a1"), b = station("b1")
        let r = p.make { seed in
            if case .artist = seed { return try await first.wait() }
            return b
        }
        let slow = Task { await r.start(.artist(id: "x", name: "X")) }
        await eventually { first.calls == 1 }
        await r.start(.mine)
        first.open(.success(a))
        await slow.value
        XCTAssertEqual(p.played, [b])
        XCTAssertEqual(p.events, [.preparing, .preparing])
    }
}
