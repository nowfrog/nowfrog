import Foundation
import XCTest
@testable import NowfrogCore

// Helpers of the stats page, milestones and Wrapped tests: ICU's Extended_Pictographic, call counting on the queries
// (SF `new Proxy(queries)` / `vi.spyOn`) and on the settings, and waiting for fire-and-forget callbacks.

/// SF `/\p{Extended_Pictographic}/u.test(text)`, with ICU (independent of `StatsText`).
func hasPictographic(_ text: String) -> Bool {
    text.range(of: "\\p{Extended_Pictographic}", options: .regularExpression) != nil
}

/// Thread-safe list (vi.fn().mock.calls).
final class StatsRecorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func append(_ x: T) { lock.lock(); items.append(x); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
    var count: Int { all.count }
}

/// Waits (real time, up to 2 s) until `condition` holds (SF `await Promise.resolve()` after fire-and-forget calls).
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<2000 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Gives fire-and-forget tasks time to run (to check that nothing happened).
func settleTasks() async {
    for _ in 0..<5 {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
}

/// Counts the calls of every query method (SF `counting(q)`).
final class CountingQueries: StatsQuerying, @unchecked Sendable {
    let inner: StatsQueries
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    init(_ inner: StatsQueries) { self.inner = inner }

    private func hit(_ name: String) { lock.lock(); counts[name, default: 0] += 1; lock.unlock() }
    func count(_ name: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[name] ?? 0 }
    var calls: [String: Int] { lock.lock(); defer { lock.unlock() }; return counts }
    /// Every call but `playsStamp` and `totals` (SF `heavy`).
    var heavy: Int { calls.filter { $0.key != "playsStamp" && $0.key != "totals" }.values.reduce(0, +) }
    /// Every call but `playsStamp`.
    var allButStamp: Int { calls.filter { $0.key != "playsStamp" }.values.reduce(0, +) }

    func playBounds() async throws -> PlayBounds? { hit("playBounds"); return try await inner.playBounds() }
    func playsStamp() async throws -> PlaysStamp { hit("playsStamp"); return try await inner.playsStamp() }
    func totals(_ r: StatsTimeRange) async throws -> StatsTotals { hit("totals"); return try await inner.totals(r) }
    func buckets(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsBuckets {
        hit("buckets"); return try await inner.buckets(r, segs: segs)
    }
    func topArtists(_ r: StatsTimeRange, limit: Int) async throws -> [RankedArtist] {
        hit("topArtists"); return try await inner.topArtists(r, limit: limit)
    }
    func topTracks(_ r: StatsTimeRange, limit: Int, options: TopTracksOptions) async throws -> [RankedTrack] {
        hit("topTracks"); return try await inner.topTracks(r, limit: limit, options: options)
    }
    func periodSummary(_ r: StatsTimeRange, limit: Int) async throws -> StatsPeriodSummary {
        hit("periodSummary"); return try await inner.periodSummary(r, limit: limit)
    }
    func firstPlays(_ keys: [String]) async throws -> [String: Int64] { hit("firstPlays"); return try await inner.firstPlays(keys) }
    func discovery(_ r: StatsTimeRange, warmupEnd: Int64) async throws -> StatsDiscovery {
        hit("discovery"); return try await inner.discovery(r, warmupEnd: warmupEnd)
    }
    func comebacks(_ r: StatsTimeRange, minGapMs: Int64) async throws -> [Comeback] {
        hit("comebacks"); return try await inner.comebacks(r, minGapMs: minGapMs)
    }
    func loops(_ r: StatsTimeRange, minPlays: Int, windowMs: Int64) async throws -> [LoopTrack] {
        hit("loops"); return try await inner.loops(r, minPlays: minPlays, windowMs: windowMs)
    }
    func mostSkipped(_ r: StatsTimeRange, limit: Int, minSkips: Int) async throws -> [SkippedTrack] {
        hit("mostSkipped"); return try await inner.mostSkipped(r, limit: limit, minSkips: minSkips)
    }
    func activeDays(_ segs: [OffsetSegment]) async throws -> [Int64] { hit("activeDays"); return try await inner.activeDays(segs) }
    func energy(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsEnergy {
        hit("energy"); return try await inner.energy(r, segs: segs)
    }
    func moodListening(_ r: StatsTimeRange) async throws -> [MoodListening] { hit("moodListening"); return try await inner.moodListening(r) }
    func palettes(_ urls: [String]) async throws -> [[String]] { hit("palettes"); return try await inner.palettes(urls) }
    func milestoneCounts(_ segs: [OffsetSegment]) async throws -> MilestoneCounts {
        hit("milestoneCounts"); return try await inner.milestoneCounts(segs)
    }
}

/// Library settings with the keys written recorded (SF `vi.spyOn(lib, 'setSetting')`).
final class SpySettings: StatsSettingsStore, CollectionCounting, @unchecked Sendable {
    let lib: MusicLibrary
    let writes = StatsRecorder<String>()
    init(_ lib: MusicLibrary) { self.lib = lib }
    func setting(_ key: String) async throws -> String? { try await lib.setting(key) }
    func setSetting(_ key: String, _ value: String) async throws {
        writes.append(key)
        try await lib.setSetting(key, value)
    }
    func collectionCounts() async throws -> CollectionCounts { try await lib.collectionCounts() }
}
