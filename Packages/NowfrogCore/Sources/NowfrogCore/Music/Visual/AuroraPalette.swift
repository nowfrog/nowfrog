import Foundation

/// What the palette needs of a track: id (fallback seed) and artwork URL.
public struct PaletteTrack: Equatable, Sendable {
    public var id: String
    public var artworkUrl: String?
    public init(id: String, artworkUrl: String?) { self.id = id; self.artworkUrl = artworkUrl }
}

public struct AuroraPaletteDeps: Sendable {
    public var getPalette: @Sendable (String) async throws -> [String]?
    public var savePalette: @Sendable (String, [String]) async throws -> Void
    /// Pixels `[r, g, b, …]` of the artwork drawn at size × size, nil when unavailable.
    public var artworkPixels: @Sendable (String, Int) async throws -> [Int]?
    /// Saved track (for prefetch); without it prefetch does nothing.
    public var getTrack: (@Sendable (String) async throws -> PaletteTrack?)?
    public var onError: (@Sendable (any Error) -> Void)?
    public var now: @Sendable () -> Int64
    public init(getPalette: @escaping @Sendable (String) async throws -> [String]?,
                savePalette: @escaping @Sendable (String, [String]) async throws -> Void,
                artworkPixels: @escaping @Sendable (String, Int) async throws -> [Int]?,
                getTrack: (@Sendable (String) async throws -> PaletteTrack?)? = nil,
                onError: (@Sendable (any Error) -> Void)? = nil,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.getPalette = getPalette; self.savePalette = savePalette; self.artworkPixels = artworkPixels
        self.getTrack = getTrack; self.onError = onError; self.now = now
    }
}

struct PaletteTimeout: Error { let what: String }

/// Aurora colours of the current track (SF `core/visual/auroraPalette.ts`): memory (64) → database → computation
/// (16×16 pixels of the 180 px artwork → quantize(5) → auroraColors) and save. Unreadable artwork: the track's
/// fallback (never saved), not retried for 2 minutes. Same URL at once: one computation. Each step ≤ 15 s.
/// Prefetches run one at a time, after the current track's palette.
public actor AuroraPalette {
    public static let pixelSize = 16
    public static let artworkSourcePx = 180
    public static let failureTTLms: Int64 = 2 * 60_000
    public static let operationTimeout: Duration = .seconds(15)
    static let memoryLimit = 64
    static let dominantColors = 5

    let deps: AuroraPaletteDeps
    let onShow: @Sendable ([String]) -> Void
    private var memory: [String: [String]] = [:]
    private var memoryOrder: [String] = []
    private var pending: [String: Task<[String]?, Never>] = [:]
    private var failures: [String: Int64] = [:]
    private var shown: [String]?
    private var showToken = 0
    private var current: Task<Void, Never>?
    private var queue: [String] = []
    private var queued: Set<String> = []
    private var draining: Task<Void, Never>?

    public init(deps: AuroraPaletteDeps, onShow: @escaping @Sendable ([String]) -> Void) { self.deps = deps; self.onShow = onShow }

    /// Cache key: the URL at 180 px, so sizes of the same image share a palette.
    public static func paletteKey(_ url: String) -> String { ArtworkSize.remote(url, artworkSourcePx) }

    static func valid(_ colors: [String]?) -> Bool {
        guard let colors, colors.count == 9 else { return false }
        return colors.allSatisfy { c in
            let u = Array(c.utf8)
            return u.count == 7 && u[0] == UInt8(ascii: "#") && u.dropFirst().allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }
        }
    }

    /// `job`, or `fallback` if it does not answer within 15 s (errors pass through).
    private func limited<T: Sendable>(_ fallback: T, _ what: String, _ job: @escaping @Sendable () async throws -> T) async throws -> T {
        let report = deps.onError
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, any Error>) in
            let once = Once()
            let timer = Task {
                try? await Task.sleep(for: Self.operationTimeout)
                if !Task.isCancelled, once.claim() { report?(PaletteTimeout(what: what)); cont.resume(returning: fallback) }
            }
            Task {
                do { let v = try await job(); if once.claim() { timer.cancel(); cont.resume(returning: v) } }
                catch { if once.claim() { timer.cancel(); cont.resume(throwing: error) } }
            }
        }
    }

    private func remember(_ key: String, _ colors: [String]) {
        memory[key] = colors
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        if memoryOrder.count > Self.memoryLimit { memory[memoryOrder.removeFirst()] = nil }
    }

    private func failedRecently(_ key: String) -> Bool {
        guard let at = failures[key] else { return false }
        if deps.now() - at < Self.failureTTLms { return true }
        failures[key] = nil
        return false
    }

    private func compute(_ key: String) async -> [String]? {
        let d = deps
        do {
            let saved = try await limited(nil, "getPalette") { try await d.getPalette(key) }
            if Self.valid(saved) { return saved }
        } catch { d.onError?(error) }
        var pixels: [Int]?
        do { pixels = try await limited(nil, "artworkPixels") { try await d.artworkPixels(key, Self.pixelSize) } }
        catch { d.onError?(error); pixels = nil }
        guard let pixels, !pixels.isEmpty else { return nil }
        let colors = Palette.auroraColors(Palette.quantize(pixels, Self.dominantColors))
        do { try await limited((), "savePalette") { try await d.savePalette(key, colors) } } catch { d.onError?(error) }
        return colors
    }

    private func paletteOf(_ url: String) async -> [String]? {
        let key = Self.paletteKey(url)
        if let known = memory[key] { return known }
        if let job = pending[key] { return await job.value }
        if failedRecently(key) { return nil }
        let job = Task { await self.compute(key) }
        pending[key] = job
        let colors = await job.value
        pending[key] = nil
        if let colors { failures[key] = nil; remember(key, colors) } else { failures[key] = deps.now() }
        return colors
    }

    /// The 9 colours for the track (never fails: the fallback on problems).
    public func colorsFor(_ track: PaletteTrack) async -> [String] {
        guard let url = track.artworkUrl else { return Palette.fallbackAuroraColors(track.id) }
        return await paletteOf(url) ?? Palette.fallbackAuroraColors(track.id)
    }

    /// Colours already known in this session, without waiting.
    public func peek(_ track: PaletteTrack?) -> [String]? { track?.artworkUrl.flatMap { memory[Self.paletteKey($0)] } }

    private func emit(_ colors: [String]) {
        if shown == colors { return }
        shown = colors
        onShow(colors)
    }

    /// Current track: known colours at once; otherwise the fallback first if nothing was shown yet, then the real
    /// colours. A result for a track that is no longer current is saved but not shown. nil: keep what is shown.
    public func show(_ track: PaletteTrack?) {
        showToken += 1
        let token = showToken
        guard let track else { return }
        if let url = track.artworkUrl, let known = memory[Self.paletteKey(url)] { emit(known); return }
        guard track.artworkUrl != nil else { emit(Palette.fallbackAuroraColors(track.id)); return }
        if shown == nil { emit(Palette.fallbackAuroraColors(track.id)) }
        current = Task {
            let colors = await self.colorsFor(track)
            if token == self.showToken { self.emit(colors) }
        }
    }

    /// Queue the palette of a just-downloaded track (saved, not shown); one at a time, after the current track.
    public func prefetch(_ trackId: String) {
        guard deps.getTrack != nil, !queued.contains(trackId) else { return }
        queued.insert(trackId)
        queue.append(trackId)
        if draining == nil { draining = Task { await self.drain() } }
    }

    private func drain() async {
        while true {
            while let c = current { await c.value; if current == c { current = nil } }
            guard !queue.isEmpty else { draining = nil; return }
            let id = queue.removeFirst()
            queued.remove(id)
            guard let getTrack = deps.getTrack else { continue }
            do {
                let track = try await limited(nil, "getTrack") { try await getTrack(id) }
                if let url = track?.artworkUrl {
                    let key = Self.paletteKey(url)
                    if memory[key] == nil && !failedRecently(key) { _ = await paletteOf(url) }
                }
            } catch { deps.onError?(error) }
        }
    }

    /// Waits for the current track's computation and the prefetch queue.
    public func idle() async {
        while let c = current { await c.value; if current == c { current = nil } }
        while let d = draining { await d.value }
    }
}

/// One-shot flag shared by a job and its timeout.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}
