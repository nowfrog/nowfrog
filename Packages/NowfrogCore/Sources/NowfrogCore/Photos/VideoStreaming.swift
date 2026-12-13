import Foundation

/// Byte ranges of a file that are on the phone: sorted, disjoint, never touching (touching ranges are joined).
public struct ByteRanges: Codable, Sendable, Equatable {
    public private(set) var ranges: [Range<Int>]

    public init(_ ranges: [Range<Int>] = []) {
        self.ranges = []
        for r in ranges { insert(r) }
    }

    /// Bytes held in all.
    public var count: Int { ranges.reduce(0) { $0 + $1.count } }

    public mutating func insert(_ r: Range<Int>) {
        guard !r.isEmpty else { return }
        var lo = r.lowerBound, hi = r.upperBound
        var out: [Range<Int>] = []
        out.reserveCapacity(ranges.count + 1)
        var placed = false
        for x in ranges {
            if x.upperBound < lo {
                out.append(x)
            } else if x.lowerBound > hi {
                if !placed {
                    out.append(lo..<hi)
                    placed = true
                }
                out.append(x)
            } else {
                lo = min(lo, x.lowerBound)
                hi = max(hi, x.upperBound)
            }
        }
        if !placed { out.append(lo..<hi) }
        ranges = out
    }

    /// How many bytes are held without a gap starting at `offset` (0 when `offset` itself is missing).
    public func contiguous(from offset: Int) -> Int {
        for x in ranges where x.contains(offset) { return x.upperBound - offset }
        return 0
    }

    /// Where the next held range after `offset` starts (nil: nothing held after it).
    public func nextStart(after offset: Int) -> Int? {
        ranges.first { $0.lowerBound > offset }?.lowerBound
    }

    /// The parts of `r` not held, in order.
    public func missing(in r: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var cursor = r.lowerBound
        for x in ranges where x.upperBound > cursor && x.lowerBound < r.upperBound {
            if x.lowerBound > cursor { out.append(cursor..<x.lowerBound) }
            cursor = max(cursor, x.upperBound)
            if cursor >= r.upperBound { break }
        }
        if cursor < r.upperBound { out.append(cursor..<r.upperBound) }
        return out
    }

    public func covers(_ r: Range<Int>) -> Bool { missing(in: r).isEmpty }
}

/// The HTTP `Content-Range` a ranged GET answers with (`bytes 0-1/12345`), and the `Range` header a request sends.
public enum HTTPContentRange {
    public static func parse(_ value: String?) -> (range: Range<Int>?, total: Int?)? {
        guard let value else { return nil }
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = v.dropFirst(6).split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard spec.count == 2 else { return nil }
        let total = spec[1] == "*" ? nil : Int(spec[1])
        if spec[1] != "*" && total == nil { return nil }
        if spec[0] == "*" { return (nil, total) }
        let ends = spec[0].split(separator: "-", maxSplits: 1).map(String.init)
        guard ends.count == 2, let a = Int(ends[0]), let b = Int(ends[1]), a >= 0, b >= a else { return nil }
        return (a..<(b + 1), total)
    }

    /// `bytes=<first>-<last>` for a half-open range.
    public static func requestValue(_ r: Range<Int>) -> String {
        "bytes=\(r.lowerBound)-\(r.upperBound - 1)"
    }
}

/// What AVFoundation on the iPhone can open, by file extension. Containers it cannot open at all never get a player:
/// the viewer says so and offers Google Drive (which plays most of them). Codec problems inside a supported container
/// only show when the player fails.
public enum VideoFormat {
    public enum Support: Sendable, Equatable {
        case native
        case unsupportedContainer
        case unknown
    }

    private static func ext(_ fileName: String) -> String {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return "" }
        return fileName[fileName.index(after: dot)...].lowercased()
    }

    private static let types = ["mov": "com.apple.quicktime-movie", "qt": "com.apple.quicktime-movie", "mp4": "public.mpeg-4",
                                "m4v": "com.apple.m4v-video", "3gp": "public.3gpp", "3gpp": "public.3gpp",
                                "3g2": "public.3gpp2", "3gp2": "public.3gpp2"]
    private static let unsupported: Set<String> = ["avi", "mkv", "wmv", "flv", "f4v", "mpg", "mpeg", "m2v", "webm", "mts", "m2ts",
                                                   "ts", "asf", "vob", "ogv", "ogg", "divx", "xvid", "rm", "rmvb", "swf", "dv"]

    public static func support(fileName: String) -> Support {
        let e = ext(fileName)
        if types[e] != nil { return .native }
        return unsupported.contains(e) ? .unsupportedContainer : .unknown
    }

    /// The uniform type the resource loader reports (AVFoundation picks its parser from it).
    public static func typeIdentifier(fileName: String) -> String {
        types[ext(fileName)] ?? "public.mpeg-4"
    }

    /// The disk-cache key of a video's original: the id plus the lowercased extension (AVFoundation reads the type
    /// from it when playing the file).
    public static func cacheKey(id: String, fileName: String) -> String {
        let e = ext(fileName)
        return e.isEmpty ? id : id + "." + e
    }
}

extension GoogleDriveClient {
    /// The file's page on drive.google.com (opens in the Drive app when installed; Drive plays formats the iPhone can't).
    public static func webViewURL(_ id: String) -> URL {
        URL(string: "https://drive.google.com/file/d/\(PathEncoding.encodeSegments(id))/view")!
    }
}

public enum VideoPartialError: Error, Equatable {
    case notDownloaded
}

/// A video being streamed: the bytes fetched so far, written where they belong in a sparse file (`partial-<key>`, which
/// keeps the video's extension so AVFoundation can open it), and which ranges are there (`partial-<key>.json`, with the
/// Drive path and length they belong to). Played again later, only the
/// gaps are fetched; once every byte is there it moves into the originals cache. Thread-safe.
public final class VideoPartialFile: @unchecked Sendable {
    private struct Meta: Codable {
        var path: String
        var total: Int?
        var ranges: ByteRanges
    }

    public let dataURL: URL
    public let metaURL: URL
    private let lock = NSLock()
    private var meta: Meta
    private var handle: FileHandle?
    /// Where the bytes are read from (the cache file after `promote`).
    private var readURL: URL
    private var unsaved = 0
    private var promoted = false
    /// Notes are written after this many new bytes (and on close).
    private static let saveEvery = 4 << 20

    /// Opens the partial download of `key`; what is there is kept only if it belongs to the same Drive `path`.
    public init(directory: URL, key: String, path: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dataURL = Self.dataURL(directory, key)
        metaURL = Self.metaURL(directory, key)
        readURL = dataURL
        let old = (try? Data(contentsOf: metaURL)).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
        if let old, old.path == path, FileManager.default.fileExists(atPath: dataURL.path) {
            meta = old
        } else {
            meta = Meta(path: path, total: nil, ranges: ByteRanges())
            try? FileManager.default.removeItem(at: dataURL)
            try? FileManager.default.removeItem(at: metaURL)
        }
        if !FileManager.default.fileExists(atPath: dataURL.path) {
            FileManager.default.createFile(atPath: dataURL.path, contents: nil)
        }
        let now = Date()
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: dataURL.path)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: metaURL.path)
    }

    /// The file's length on Drive (nil until a response said it).
    public var total: Int? { lock.withLock { meta.total } }

    /// Records the length Drive reports; another length than before means another file: the bytes are dropped.
    public func setTotal(_ total: Int) {
        lock.withLock {
            guard meta.total != total else { return }
            if meta.total != nil || meta.ranges.count > 0 {
                try? handle?.close()
                handle = nil
                try? FileManager.default.removeItem(at: dataURL)
                FileManager.default.createFile(atPath: dataURL.path, contents: nil)
                meta.ranges = ByteRanges()
            }
            meta.total = total
            saveLocked()
        }
    }

    public var isComplete: Bool {
        lock.withLock { meta.total.map { meta.ranges.covers(0..<$0) } ?? false }
    }

    public func available(from offset: Int) -> Int { lock.withLock { meta.ranges.contiguous(from: offset) } }

    public func nextStart(after offset: Int) -> Int? { lock.withLock { meta.ranges.nextStart(after: offset) } }

    private func openLocked() throws -> FileHandle {
        if let handle { return handle }
        let h = try FileHandle(forUpdating: readURL)
        handle = h
        return h
    }

    /// Writes bytes fetched from Drive at their place in the file.
    public func write(_ data: Data, at offset: Int) throws {
        guard !data.isEmpty else { return }
        try lock.withLock {
            guard !promoted else { return }
            let h = try openLocked()
            try h.seek(toOffset: UInt64(offset))
            try h.write(contentsOf: data)
            meta.ranges.insert(offset..<(offset + data.count))
            unsaved += data.count
            if unsaved >= Self.saveEvery { saveLocked() }
        }
    }

    /// Bytes already on the phone (throws when any of them is missing).
    public func read(offset: Int, length: Int) throws -> Data {
        try lock.withLock {
            guard meta.ranges.covers(offset..<(offset + length)) else { throw VideoPartialError.notDownloaded }
            let h = try openLocked()
            try h.seek(toOffset: UInt64(offset))
            return try h.read(upToCount: length) ?? Data()
        }
    }

    /// Writes the notes now.
    public func save() { lock.withLock { saveLocked() } }

    private func saveLocked() {
        unsaved = 0
        guard !promoted, let d = try? JSONEncoder().encode(meta) else { return }
        try? d.write(to: metaURL, options: .atomic)
    }

    /// Moves a complete download into the originals cache under `key` (nil: not complete, or larger than the cache's cap,
    /// which would evict it at once; it then stays a partial). Reads keep working from the new place.
    @discardableResult
    public func promote(into cache: LRUDiskCache, key: String) throws -> URL? {
        try lock.withLock {
            if promoted { return readURL }
            guard let total = meta.total, meta.ranges.covers(0..<total) else { return nil }
            guard cache.capBytes == LRUDiskCache.unlimited || total <= cache.capBytes else { return nil }
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil
            guard let u = try cache.adopt(dataURL, key: key) else { return nil }
            promoted = true
            readURL = u
            try? FileManager.default.removeItem(at: metaURL)
            return u
        }
    }

    /// Saves the notes and closes the file.
    public func close() {
        lock.withLock {
            saveLocked()
            try? handle?.close()
            handle = nil
        }
    }

    private static func dataURL(_ directory: URL, _ key: String) -> URL {
        directory.appendingPathComponent("partial-" + LRUDiskCache.name(for: key))
    }

    private static func metaURL(_ directory: URL, _ key: String) -> URL {
        directory.appendingPathComponent("partial-" + LRUDiskCache.name(for: key) + ".json")
    }

    /// Keeps the `keep` most recently used partial downloads in `directory`, deleting the rest.
    public static func prune(directory: URL, keep: Int) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        let parts = files.filter { $0.lastPathComponent.hasPrefix("partial-") && $0.pathExtension != "json" }.map { f -> (URL, Date) in
            (f, (try? f.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (f, _) in parts.dropFirst(keep) {
            try? FileManager.default.removeItem(at: f)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: f.path + ".json"))
        }
        // Notes whose bytes are gone.
        for f in files where f.pathExtension == "json" {
            if !FileManager.default.fileExists(atPath: f.deletingPathExtension().path) {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    /// Bytes of partial downloads in `directory`.
    public static func totalBytes(directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Stores a whole downloaded original as a complete partial (a video larger than the originals cache's cap, which
    /// the cache would evict at once). Returns the file.
    @discardableResult
    public static func adoptWhole(_ file: URL, directory: URL, key: String, path: String) throws -> URL {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
        let p = try VideoPartialFile(directory: directory, key: key, path: path)
        try? FileManager.default.removeItem(at: p.dataURL)
        try FileManager.default.moveItem(at: file, to: p.dataURL)
        p.lock.withLock {
            p.meta = Meta(path: path, total: size, ranges: ByteRanges([0..<size]))
            p.saveLocked()
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: p.dataURL.path)
        return p.dataURL
    }

    /// The file of a complete partial download of `key` for `path` (nil when it is not all there).
    public static func completeURL(directory: URL, key: String, path: String) -> URL? {
        let data = dataURL(directory, key)
        guard let d = try? Data(contentsOf: metaURL(directory, key)),
              let m = try? JSONDecoder().decode(Meta.self, from: d), m.path == path, let total = m.total,
              m.ranges.covers(0..<total), FileManager.default.fileExists(atPath: data.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: data.path)
        return data
    }

    /// Drops the partial download of `key` (the PC changed the original).
    public static func discard(directory: URL, key: String) {
        try? FileManager.default.removeItem(at: dataURL(directory, key))
        try? FileManager.default.removeItem(at: metaURL(directory, key))
    }
}
