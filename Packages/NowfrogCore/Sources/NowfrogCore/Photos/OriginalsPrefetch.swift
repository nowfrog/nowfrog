import Foundation

/// What the background download of originals (Drive → this phone's disk cache) takes next. Pure bookkeeping: the app
/// supplies the library, what is cached, what the grid shows and the room left, and runs the downloads.
///
/// - Order: the photos the grid shows (`focus`), then the whole library newest first. Videos are never prefetched.
/// - At most `maxConcurrent` downloads at once.
/// - Never past the cap: a download starts only if what is cached, what is running and one more (`estimate`, the
///   average real size so far) still fit; nothing already cached is evicted to make room. Unlimited (`capBytes` nil)
///   still leaves `minimumFreeBytes` free on the phone.
/// - A failed photo is not tried again in the same run; a cancelled one (the viewer needed the network) is.
public struct OriginalsPrefetchQueue: Sendable {
    public var capBytes: Int?
    public var maxConcurrent: Int
    /// Bytes of originals on the phone now.
    public var usedBytes = 0
    /// Free space on the phone (`.max` when unknown).
    public var freeBytes = Int.max
    public var minimumFreeBytes = 2_000_000_000
    /// The expected size of the next original: the average of those downloaded, else the initial guess.
    public private(set) var estimate: Int
    public private(set) var running: Set<String> = []

    private var library: [String] = []
    private var inLibrary: Set<String> = []
    /// Cached, failed or downloaded: never started again in this run.
    private var settled: Set<String> = []
    /// How many library photos are settled (kept so `remaining` costs nothing).
    private var settledInLibrary = 0
    private var focusList: [String] = []
    /// The first library position that may still be pending (everything before it is settled or running).
    private var cursor = 0
    private var measured = 0
    private var measuredBytes = 0

    public init(capBytes: Int?, maxConcurrent: Int = 2, estimate: Int = 4_000_000) {
        self.capBytes = capBytes
        self.maxConcurrent = maxConcurrent
        self.estimate = estimate
    }

    /// Photo ids (no videos) newest first; undated last, in manifest order.
    public static func recentFirst(_ photos: [PhotoEntry]) -> [String] {
        let list = photos.enumerated().filter { !$0.element.isVideo }
        return list.sorted { a, b in
            switch (a.element.taken, b.element.taken) {
            case let (x?, y?): return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.element.id)
    }

    /// The library in download order and what is on the phone already.
    public mutating func setLibrary(_ ids: [String], cached: Set<String>) {
        library = ids
        inLibrary = Set(ids)
        settled.formUnion(cached)
        settledInLibrary = ids.reduce(0) { $0 + (settled.contains($1) ? 1 : 0) }
        cursor = 0
    }

    public mutating func markCached(_ id: String) { settle(id) }

    private mutating func settle(_ id: String) {
        if settled.insert(id).inserted && inLibrary.contains(id) { settledInLibrary += 1 }
    }

    /// The photos the grid shows now (replaces the previous ones; ids outside the library are ignored).
    public mutating func focus(on ids: [String]) {
        focusList = ids.filter { inLibrary.contains($0) }
    }

    /// Whether one more download would pass the cap (or eat the phone's last free space).
    public var isFull: Bool { !hasRoom }

    private var hasRoom: Bool {
        let pending = (running.count + 1) * estimate
        if let capBytes, usedBytes + pending > capBytes { return false }
        if freeBytes != .max, freeBytes - pending < minimumFreeBytes { return false }
        return true
    }

    /// Photos still to download (not cached, not failed, not running).
    public var remaining: Int {
        library.count - settledInLibrary - running.reduce(0) { $0 + (inLibrary.contains($1) ? 1 : 0) }
    }

    /// The next photo to download, now marked running; nil when the slots are taken, there is no room, or nothing is left.
    public mutating func next() -> String? {
        guard running.count < maxConcurrent, hasRoom else { return nil }
        if let id = focusList.first(where: { !settled.contains($0) && !running.contains($0) }) {
            running.insert(id)
            return id
        }
        while cursor < library.count, settled.contains(library[cursor]) { cursor += 1 }
        var i = cursor
        while i < library.count {
            let id = library[i]
            if !settled.contains(id) && !running.contains(id) {
                running.insert(id)
                return id
            }
            i += 1
        }
        return nil
    }

    /// A download ended: `bytes` of the original now cached, or nil (failed, refused by the cap: not tried again).
    public mutating func finished(_ id: String, bytes: Int?) {
        running.remove(id)
        settle(id)
        guard let bytes else { return }
        usedBytes += bytes
        if freeBytes != .max { freeBytes -= bytes }
        measured += 1
        measuredBytes += bytes
        estimate = max(1, measuredBytes / measured)
    }

    /// A download was stopped before it finished (the person opened a photo): it is tried again later.
    public mutating func cancelled(_ id: String) {
        running.remove(id)
    }
}
