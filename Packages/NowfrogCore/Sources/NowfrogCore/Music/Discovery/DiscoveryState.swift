import Foundation

// SF `src/state/discovery.ts`: the discovery's UI state (Home feed, Familiar ↔ Unknown slider, startRadio) without the
// UI. The app wraps these in its observable models and wires them to Discovery, the library and the player.

/// Generated content of the Home (SF `createHomeFeed`). `request()` (Home opened, app back in the foreground):
/// 1. reads at once what is saved (storedDiscovery: nothing generated, no wait);
/// 2. after `generationDelayMs` calls weekly(), dailyMixes() and newReleases(), which regenerate only if the period
///    changed (even tens of seconds); every section updates as soon as its result arrives, an error keeps the value.
/// One generation at a time: requests during the wait or the generation start no other. A read of the saved content
/// started before a more recent result does not overwrite it.
@MainActor
public final class HomeFeed {
    public struct State: Equatable, Sendable {
        /// True after the first read of what is saved (even failed): the Home can draw its sections.
        public var loaded = false
        /// Weekly Discoveries; nil = none (or not read yet).
        public var weekly: GeneratedPlaylist?
        /// Daily Mixes (daily:1…).
        public var mixes: [GeneratedPlaylist] = []
        /// New Releases.
        public var releases: [NewRelease] = []
        public init() {}
    }

    public struct Deps: Sendable {
        public var stored: @Sendable () async throws -> StoredDiscovery
        public var weekly: @Sendable () async throws -> GeneratedPlaylist?
        public var dailyMixes: @Sendable () async throws -> [GeneratedPlaylist]
        public var newReleases: @Sendable () async throws -> [NewRelease]
        public var invalidateNewReleases: @Sendable () async throws -> Void
        /// Waits `ms` milliseconds.
        public var sleep: @Sendable (Int) async -> Void
        public init(stored: @escaping @Sendable () async throws -> StoredDiscovery,
                    weekly: @escaping @Sendable () async throws -> GeneratedPlaylist?,
                    dailyMixes: @escaping @Sendable () async throws -> [GeneratedPlaylist],
                    newReleases: @escaping @Sendable () async throws -> [NewRelease],
                    invalidateNewReleases: @escaping @Sendable () async throws -> Void,
                    sleep: @escaping @Sendable (Int) async -> Void = { ms in try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }) {
            self.stored = stored; self.weekly = weekly; self.dailyMixes = dailyMixes; self.newReleases = newReleases
            self.invalidateNewReleases = invalidateNewReleases; self.sleep = sleep
        }
    }

    /// Wait between the Home's request and the generations: at app start the first playback and the first screen do
    /// not compete with the generations' YouTube requests.
    public nonisolated static let generationDelayMs = 3000

    private enum Field { case weekly, mixes, releases }

    private let deps: Deps
    public private(set) var state = State() {
        didSet { if state != oldValue { onChange?(state) } }
    }
    /// Called on every change of `state`.
    public var onChange: (@MainActor (State) -> Void)?
    /// Writes per section: a read of the saved content applies only to the sections unchanged since it started.
    private var writes: [Field: Int] = [.weekly: 0, .mixes: 0, .releases: 0]
    private var waiting = false
    private var running = false
    /// Generation to repeat as soon as the running one ends (refreshAfterOnboarding).
    private var again = false
    /// Read of the saved content in progress: simultaneous requests share it.
    private var reading: Task<Void, Never>?

    public init(deps: Deps) { self.deps = deps }

    /// The generated playlist `id` ('weekly', 'daily:N') shown in the Home; nil if there is none.
    public func playlist(_ id: String) -> GeneratedPlaylist? {
        state.weekly?.id == id ? state.weekly : state.mixes.first { $0.id == id }
    }

    private func write(_ field: Field, _ change: (inout State) -> Void) {
        writes[field, default: 0] += 1
        change(&state)
    }

    /// Reads only what is saved (a mix page opened without going through the Home).
    public func loadStored() async {
        if let reading {
            await reading.value
            return
        }
        let task = Task { await self.readStored() }
        reading = task
        await task.value
        reading = nil
    }

    private func readStored() async {
        let seen = writes
        if let stored = try? await deps.stored() {
            if writes[.weekly] == seen[.weekly] { write(.weekly) { $0.weekly = stored.weekly } }
            if writes[.mixes] == seen[.mixes] { write(.mixes) { $0.mixes = stored.mixes } }
            if writes[.releases] == seen[.releases] { write(.releases) { $0.releases = stored.releases } }
        }
        if !state.loaded { state.loaded = true }
    }

    /// Reads what is saved and, after the wait, starts the generations (unless one is already on its way).
    public func request() {
        Task { await self.loadStored() }
        if waiting || running { return }
        waiting = true
        Task {
            await self.deps.sleep(Self.generationDelayMs)
            self.waiting = false
            await self.generate()
        }
    }

    private func generate() async {
        running = true
        let deps = self.deps
        let weekly = Task {
            do { let v = try await deps.weekly(); self.write(.weekly) { $0.weekly = v } } catch {}
        }
        let mixes = Task {
            do { let v = try await deps.dailyMixes(); self.write(.mixes) { $0.mixes = v } } catch {}
        }
        let releases = Task {
            do { let v = try await deps.newReleases(); self.write(.releases) { $0.releases = v } } catch {}
        }
        await weekly.value
        await mixes.value
        await releases.value
        running = false
        if again {
            again = false
            request()
        }
    }

    /// Artists chosen at the first launch (or a restored backup): the day's New Releases to redo and a new generation,
    /// even if one is running (started without the artists: another follows as soon as it ends).
    public func refreshAfterOnboarding() {
        let deps = self.deps
        Task {
            // without the cache cleared it regenerates anyway (today's releases stay the cached ones)
            try? await deps.invalidateNewReleases()
            if self.running { self.again = true } else { self.request() }
        }
    }
}

/// The Familiar ↔ Unknown slider (SF `createDiscoverySettings`, familiarity). The value changes at once (the UI answers
/// the touch); it is saved `debounceMs` after the last move, one save at a time, and only if the saved value really
/// changes the player is told (refreshGenerated: cuts the tracks generated with the old rules and asks new ones). If
/// the save fails a notice is shown and the value goes back to the saved one.
@MainActor
public final class FamiliaritySetting {
    public struct Deps: Sendable {
        /// The saved DiscoverySettings.familiarity.
        public var read: @Sendable () async throws -> String?
        public var save: @Sendable (String) async throws -> Void
        /// Waits `ms` milliseconds.
        public var sleep: @Sendable (Int) async -> Void
        /// The saved value changed (player.refreshGenerated).
        public var onSaved: @MainActor @Sendable () -> Void
        /// The save failed (toast).
        public var onSaveFailed: @MainActor @Sendable () -> Void
        public init(read: @escaping @Sendable () async throws -> String?, save: @escaping @Sendable (String) async throws -> Void,
                    sleep: @escaping @Sendable (Int) async -> Void = { ms in try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) },
                    onSaved: @escaping @MainActor @Sendable () -> Void, onSaveFailed: @escaping @MainActor @Sendable () -> Void) {
            self.read = read; self.save = save; self.sleep = sleep; self.onSaved = onSaved; self.onSaveFailed = onSaveFailed
        }
    }

    /// The slider saves (and regenerates the queue) only after this pause in the drag.
    public nonisolated static let debounceMs = 600

    private let deps: Deps
    /// 0 = Familiar, 1 = Unknown.
    public private(set) var value = Familiarity.defaultValue {
        didSet { if value != oldValue { onChange?() } }
    }
    /// True after the saved value was read.
    public private(set) var loaded = false
    public var onChange: (@MainActor () -> Void)?
    /// Last value saved (or read): "really changed" is decided on it.
    private var saved = FamiliaritySetting.stored(Familiarity.defaultValue)
    /// Moved by the user before the load ended: the load does not overwrite it.
    private var touched = false
    private var moves = 0
    private var debouncing = false
    /// Saves one at a time, in order.
    private var chain: Task<Void, Never>?

    public init(deps: Deps) { self.deps = deps }

    private static func clamp01(_ f: Double) -> Double { f.isFinite ? min(1, max(0, f)) : Familiarity.defaultValue }

    /// Saved form: two decimals (JS `String(Math.round(f * 100) / 100)`: "0.3", "1", "0.33").
    static func stored(_ f: Double) -> String {
        let r = (clamp01(f) * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    private func enqueue(_ job: @escaping @MainActor () async -> Void) async {
        let previous = chain
        let task = Task { @MainActor in
            await previous?.value
            await job()
        }
        chain = task
        await task.value
    }

    /// Reads the saved value (once, after the services start).
    public func load() async {
        await enqueue { [self] in
            var raw: String?
            do { raw = try await deps.read() } catch { raw = nil }
            saved = Self.stored(Familiarity.parse(raw))
            loaded = true
            if !touched { value = Double(saved) ?? Familiarity.defaultValue }
        }
    }

    /// Every move of the slider (also while dragging).
    public func set(_ f: Double) {
        let familiarity = Self.clamp01(f)
        touched = true
        value = familiarity
        moves += 1
        let move = moves
        debouncing = true
        Task {
            await deps.sleep(Self.debounceMs)
            guard move == moves else { return }
            debouncing = false
            await enqueue { [self] in await persist(familiarity) }
        }
    }

    private func persist(_ familiarity: Double) async {
        let text = Self.stored(familiarity)
        if text == saved { return }
        do {
            try await deps.save(text)
        } catch {
            deps.onSaveFailed()
            // back only if the slider has not moved again meanwhile
            if !debouncing && value == familiarity { value = Double(saved) ?? Familiarity.defaultValue }
            return
        }
        saved = text
        deps.onSaved()
    }
}

/// Starts radio stations (SF `startRadioWith`): "Preparing the radio…" (a station can take a few seconds), then the
/// station's tracks play from the first. The last request wins: an older radio arriving later is dropped.
@MainActor
public final class RadioStarter {
    public enum Event: Equatable, Sendable {
        /// toast.radio.preparing
        case preparing
        /// toast.radio.failed
        case failed
    }

    private let startStation: @Sendable (RadioSeed) async throws -> StationStart
    private let play: @MainActor (StationStart) async throws -> Void
    private let notify: @MainActor (Event) -> Void
    private var request = 0

    public init(start: @escaping @Sendable (RadioSeed) async throws -> StationStart,
                play: @escaping @MainActor (StationStart) async throws -> Void,
                notify: @escaping @MainActor (Event) -> Void) {
        startStation = start; self.play = play; self.notify = notify
    }

    public func start(_ seed: RadioSeed) async {
        request += 1
        let mine = request
        notify(.preparing)
        do {
            let station = try await startStation(seed)
            if mine != request { return }
            if station.tracks.isEmpty { throw DiscoveryError.noTracks }
            try await play(station)
        } catch {
            if mine == request { notify(.failed) }
        }
    }
}
