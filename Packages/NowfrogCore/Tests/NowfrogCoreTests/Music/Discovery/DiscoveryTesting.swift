import Foundation
import XCTest
@testable import NowfrogCore

// Port of SF `src/core/discovery/testing.ts`: fake source and library, seeded random, plus a virtual clock standing in
// for vitest's fake timers.

/// Test track: `artist` is the first artist ("" = no artists); `artistId` optional.
func track(_ id: String, _ artist: String, title: String? = nil, artistId: String? = nil) -> Track {
    Track(id: id, title: title ?? "Brano \(id)", artists: artist.isEmpty ? [] : [artist], durationSec: 200, artistId: artistId)
}

/// `n` tracks with ids `<prefix>1..n`, each by a different artist (`<prefix>-artista-i`).
func tracksOf(_ prefix: String, _ n: Int) -> [Track] {
    (0..<n).map { track("\(prefix)\($0 + 1)", "\(prefix)-artista-\($0 + 1)") }
}

func trackIds(_ ts: [Track]) -> [String] { ts.map(\.id) }

struct FakeError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

struct FakeArtist: Sendable {
    var name: String?
    var topTracks: [Track]?
    var similar: [ArtistSummary]?
    var albums: [AlbumSummary]?
    var singles: [AlbumSummary]?
    init(name: String? = nil, topTracks: [Track]? = nil, similar: [ArtistSummary]? = nil, albums: [AlbumSummary]? = nil,
         singles: [AlbumSummary]? = nil) {
        self.name = name; self.topTracks = topTracks; self.similar = similar; self.albums = albums; self.singles = singles
    }
}

struct FakeSourceData: Sendable {
    /// Radio by seed track id.
    var radio: [String: [Track]]?
    /// Details by artist id (missing fields are empty lists).
    var artists: [String: FakeArtist]?
    var charts: [ChartCountry: Charts]?
    var playlists: [String: [Track]]?
    /// Shelves by mood params.
    var moods: [String: [MoodShelf]]?
    var newReleases: [AlbumSummary]?
    /// Durations by id: ids missing or at 0 are not in the answer.
    var durations: [String: Int]?
    /// Delay (ms, on the discovery clock) before answering, by call key ("getRadio:t1"). `.infinity` = never answers.
    var delays: [String: Double]?
    /// Delay of the calls without an entry in `delays`.
    var defaultDelay: Double?
    /// Failing calls (key as in `calls`), or "*" for all.
    var failures: [String]?

    init(radio: [String: [Track]]? = nil, artists: [String: FakeArtist]? = nil, charts: [ChartCountry: Charts]? = nil,
         playlists: [String: [Track]]? = nil, moods: [String: [MoodShelf]]? = nil, newReleases: [AlbumSummary]? = nil,
         durations: [String: Int]? = nil, delays: [String: Double]? = nil, defaultDelay: Double? = nil, failures: [String]? = nil) {
        self.radio = radio; self.artists = artists; self.charts = charts; self.playlists = playlists; self.moods = moods
        self.newReleases = newReleases; self.durations = durations; self.delays = delays; self.defaultDelay = defaultDelay
        self.failures = failures
    }
}

/// Fake source: answers from the data; a missing element → "not found" error (like the real network).
@DiscoveryActor
final class FakeDiscoverySource: DiscoveryFeed {
    var data: FakeSourceData
    /// Calls made, in order: "getRadio:<id>", "getArtist:<id>", "getCharts:<country>", "getPlaylist:<id>",
    /// "getMoodPlaylists:<params>", "getNewReleases", "getTrackDurations".
    var calls: [String] = []
    /// Options of every getArtist, in call order.
    var artistOpts: [ArtistOptions?] = []
    /// Ids asked at every getTrackDurations.
    var durationIds: [[String]] = []
    /// Requests running right now and the maximum reached.
    var inFlight = 0
    var maxInFlight = 0
    private var hanging: [CheckedContinuation<Void, Never>] = []

    init(_ data: FakeSourceData = FakeSourceData()) { self.data = data }

    private func respond<T>(_ key: String, _ value: () throws -> T) async throws -> T {
        calls.append(key)
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        let delay = data.delays?[key] ?? data.defaultDelay ?? 0
        if delay == .infinity {
            await withCheckedContinuation { hanging.append($0) } // never resumed: the request never answers
        } else if delay > 0 {
            await discoverySleep(delay)
        } else {
            await Task.yield() // a microtask: other requests start meanwhile
        }
        inFlight -= 1
        if let f = data.failures, f.contains(key) || f.contains("*") { throw FakeError("errore di rete: \(key)") }
        return try value()
    }

    func getRadio(_ seedTrackId: String, limit: Int?) async throws -> [Track] {
        try await respond("getRadio:\(seedTrackId)") { data.radio?[seedTrackId] ?? [] }
    }

    func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail {
        artistOpts.append(options)
        return try await respond("getArtist:\(artistId)") {
            guard let a = data.artists?[artistId] else { throw FakeError("artista \(artistId) non trovato") }
            return ArtistDetail(id: artistId, name: a.name ?? artistId, topTracks: a.topTracks ?? [], albums: a.albums ?? [],
                                singles: a.singles ?? [], similar: a.similar ?? [])
        }
    }

    func getCharts(_ country: ChartCountry) async throws -> Charts {
        try await respond("getCharts:\(country.rawValue)") { data.charts?[country] ?? Charts() }
    }

    func getPlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail {
        try await respond("getPlaylist:\(id)") {
            guard let tracks = data.playlists?[id] else { throw FakeError("playlist \(id) non trovata") }
            return RemotePlaylistDetail(summary: RemotePlaylistSummary(id: id, title: id), tracks: tracks)
        }
    }

    func getMoodPlaylists(_ params: String) async throws -> [MoodShelf] {
        try await respond("getMoodPlaylists:\(params)") { data.moods?[params] ?? [] }
    }

    func getNewReleases() async throws -> [AlbumSummary] {
        try await respond("getNewReleases") { data.newReleases ?? [] }
    }

    func getTrackDurations(_ ids: [String]) async throws -> [String: Int] {
        durationIds.append(ids)
        return try await respond("getTrackDurations") {
            var out: [String: Int] = [:]
            for id in ids { if let d = data.durations?[id], d > 0 { out[id] = d } }
            return out
        }
    }
}

struct FakeLibraryData: Sendable {
    var dislikes: [Dislike]?
    var heard: [String]?
    var topArtists: [ArtistPlays]?
    var topTracks: [Track]?
    var followed: [ArtistSummary]?
    var settings: [String: String]?
    init(dislikes: [Dislike]? = nil, heard: [String]? = nil, topArtists: [ArtistPlays]? = nil, topTracks: [Track]? = nil,
         followed: [ArtistSummary]? = nil, settings: [String: String]? = nil) {
        self.dislikes = dislikes; self.heard = heard; self.topArtists = topArtists; self.topTracks = topTracks
        self.followed = followed; self.settings = settings
    }
}

/// Fake library: returns the data; `topArtists`/`topTracks` honour only `limit`. `dislikesImpl` and `saveMoodTitleImpl`
/// replace the methods (SF tests reassign `library.dislikes`).
@DiscoveryActor
final class FakeLibrary: DiscoveryLibrary {
    var data: FakeLibraryData
    var settings: [String: String]
    var moodTitles: [(String, String)] = []
    var dislikesImpl: (@DiscoveryActor @Sendable () async throws -> [Dislike])?
    var saveMoodTitleImpl: (@DiscoveryActor @Sendable (String, String) async throws -> Void)?

    init(_ data: FakeLibraryData = FakeLibraryData()) {
        self.data = data
        settings = data.settings ?? [:]
    }

    func dislikes() async throws -> [Dislike] {
        if let dislikesImpl { return try await dislikesImpl() }
        return data.dislikes ?? []
    }
    func heardTrackIds() async throws -> Set<String> { Set(data.heard ?? []) }
    func topArtists(since: Int64, limit: Int) async throws -> [ArtistPlays] { Array((data.topArtists ?? []).prefix(limit)) }
    func topTracks(since: Int64, limit: Int) async throws -> [Track] { Array((data.topTracks ?? []).prefix(limit)) }
    func followedArtists() async throws -> [ArtistSummary] { data.followed ?? [] }
    func setting(_ key: String) async throws -> String? { settings[key] }
    func saveMoodTitle(_ params: String, _ title: String) async throws {
        if let saveMoodTitleImpl { return try await saveMoodTitleImpl(params, title) }
        moodTitles.append((params, title))
    }
}

/// Deterministic pseudo-random generator (mulberry32), same sequence as SF's `seededRandom`.
func seededRandom(_ seed: UInt32 = 1) -> DiscoveryRandom {
    let state = SeedState(seed)
    return { state.next() }
}

final class SeedState: @unchecked Sendable {
    private let lock = NSLock()
    private var a: UInt32
    init(_ seed: UInt32) { a = seed }
    func next() -> Double {
        lock.lock(); defer { lock.unlock() }
        a = a &+ 0x6d2b79f5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4294967296
    }
}

/// Virtual time (vitest fake timers): timers fire only in `advance`, in due order, letting the discovery run between
/// them.
final class VirtualClock: DiscoveryClock, @unchecked Sendable {
    private struct Pending { let id: Int; let due: Double; let fire: @DiscoveryActor @Sendable () -> Void }
    private let lock = NSLock()
    private var current: Double
    private var seq = 0
    private var timers: [Pending] = []

    init(start: Double = 0) { current = start }

    func now() -> Double { lock.lock(); defer { lock.unlock() }; return current }

    func schedule(after ms: Double, _ fire: @escaping @DiscoveryActor @Sendable () -> Void) -> DiscoveryTimer {
        lock.lock()
        seq += 1
        let id = seq
        timers.append(Pending(id: id, due: current + max(0, ms.isNaN ? 0 : ms), fire: fire))
        lock.unlock()
        return DiscoveryTimer { [weak self] in self?.cancel(id) }
    }

    private func cancel(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        timers.removeAll { $0.id == id }
    }

    /// Earliest timer due by `target` (ties: creation order), removed; the clock moves to its time.
    private func popDue(_ target: Double) -> Pending? {
        lock.lock(); defer { lock.unlock() }
        var best: Int?
        for (i, t) in timers.enumerated() where t.due <= target {
            if let b = best, timers[b].due < t.due || (timers[b].due == t.due && timers[b].id < t.id) { continue }
            best = i
        }
        guard let best else { return nil }
        let t = timers.remove(at: best)
        current = max(current, t.due)
        return t
    }

    /// SF `vi.advanceTimersByTimeAsync(ms)`.
    @DiscoveryActor
    func advance(_ ms: Double) async {
        let target = now() + ms
        await flush()
        while let t = popDue(target) {
            t.fire()
            await flush()
        }
        moveTo(target)
        await flush()
    }

    private func moveTo(_ target: Double) { lock.lock(); defer { lock.unlock() }; current = max(current, target) }

    /// Lets every runnable discovery task (and the SQLite actor) run.
    @DiscoveryActor
    func flush() async {
        for _ in 0..<4 {
            for _ in 0..<60 { await Task.yield() }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

/// Runs a test body on the discovery actor, with `clock` as discovery clock when given.
func onDiscovery(clock: VirtualClock? = nil, _ body: @escaping @DiscoveryActor @Sendable () async throws -> Void) async throws {
    if let clock {
        try await DiscoveryTime.$clock.withValue(clock) { try await body() }
    } else {
        try await body()
    }
}

/// A value set later by a background task (the tests' `settled` variables).
@DiscoveryActor
final class Box<T: Sendable> {
    var value: T?
    init(_ value: T? = nil) { self.value = value }
}

/// Italian and English translators (SF setLanguage).
let italian = SFTranslator(language: .it, locale: "it-IT")
let english = SFTranslator(language: .en, locale: "en-US")

/// Gregorian calendar in Europe/Rome (the SF tests set TZ=Europe/Rome).
let romeCalendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Rome")!
    return c
}()

/// SF `new Date(y, m0, d, h, min)` in Rome, as ms.
func romeMs(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Int64 {
    let date = romeCalendar.date(from: DateComponents(year: y, month: m0 + 1, day: d, hour: h, minute: min))!
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

func romeDate(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    DiscoveryPeriods.date(romeMs(y, m0, d, h, min))
}

/// SF `Date.UTC(y, m0, d, h)`.
func utcMs(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0) -> Int64 {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    let date = c.date(from: DateComponents(year: y, month: m0 + 1, day: d, hour: h))!
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

/// Fresh in-memory library (SF openTestDb + migrate + createLibrary).
func openMemoryLibrary(now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) async throws -> MusicLibrary {
    try await MusicLibrary.open(path: ":memory:", now: now)
}


/// Starts `work` in the background (an SF promise not awaited yet); its outcome lands in the box.
@DiscoveryActor
func spawn<T: Sendable>(_ work: @escaping @DiscoveryActor @Sendable () async throws -> T) -> Box<Result<T, Error>> {
    let box = Box<Result<T, Error>>()
    Task { @DiscoveryActor in
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
    }
    return box
}

/// Outcome of a spawned work that must have settled (SF `await promise` after advancing the timers).
@DiscoveryActor
func settled<T>(_ box: Box<Result<T, Error>>, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(box.value, "non ancora conclusa", file: file, line: line).get()
}

/// Error of a spawned work that must have failed.
@DiscoveryActor
func settledError<T>(_ box: Box<Result<T, Error>>, file: StaticString = #filePath, line: UInt = #line) -> Error? {
    guard let v = box.value else { XCTFail("non ancora conclusa", file: file, line: line); return nil }
    if case .failure(let e) = v { return e }
    XCTFail("conclusa senza errore", file: file, line: line)
    return nil
}

/// Settable wall clock (SF `let t = 0; now: () => t`).
final class TestNow: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Int64
    init(_ v: Int64 = 0) { self.v = v }
    var value: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); defer { lock.unlock() }; v = newValue }
    }
    var ms: @Sendable () -> Int64 { { self.value } }
    var msDouble: @Sendable () -> Double { { Double(self.value) } }
}

func art(_ id: String) -> ArtistSummary { ArtistSummary(id: id, name: "Artista \(id)") }

/// A promise resolved by the test (`new Promise(r => release = r)`); never opened = never resolves.
@DiscoveryActor
final class Gate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        let w = waiters
        waiters = []
        for c in w { c.resume() }
    }
}

/// Call counter (vi.fn().toHaveBeenCalledTimes).
@DiscoveryActor
final class Calls {
    var count = 0
    func hit() { count += 1 }
}

/// Waits (real time, up to 5 s) for a spawned work to settle and returns its outcome (SF `await promise`).
@DiscoveryActor
func awaited<T>(_ box: Box<Result<T, Error>>, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    var waited = 0
    while box.value == nil && waited < 5000 {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 1_000_000)
        waited += 1
    }
    return try settled(box, file: file, line: line)
}

/// Data with every artist page's top tracks at duration 0 (pages without durations).
func withZeroTopDurations(_ data: FakeSourceData) -> FakeSourceData {
    var d = data
    d.artists = d.artists?.mapValues { a in
        var a = a
        a.topTracks = a.topTracks?.map { t in var t = t; t.durationSec = 0; return t }
        return a
    }
    return d
}

/// Every top track of the artist pages with the given duration (FakeSourceData.durations).
func topTrackDurations(_ data: FakeSourceData, _ seconds: Int) -> [String: Int] {
    var out: [String: Int] = [:]
    for a in (data.artists ?? [:]).values { for t in a.topTracks ?? [] { out[t.id] = seconds } }
    return out
}
