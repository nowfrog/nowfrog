import Foundation

/// Files in one folder under a size cap; the least recently used go first. "Use" is the file's modification date,
/// touched on every read, so the order survives relaunches without an index file. The folder is listed once (the
/// first time its size or contents are asked); after that a running total is kept, so storing a file never lists the
/// folder again unless the cap is passed (the folder can hold a whole photo library).
public final class LRUDiskCache: @unchecked Sendable {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var size: Int
        public var lastUse: Date

        public init(name: String, size: Int, lastUse: Date) {
            self.name = name
            self.size = size
            self.lastUse = lastUse
        }
    }

    /// A cap that is never reached ("keep everything").
    public static let unlimited = Int.max

    public let directory: URL
    private let lock = NSLock()
    private var cap: Int
    /// File name → size, once the folder was listed.
    private var known: [String: Int]?
    private var total = 0

    public var capBytes: Int {
        get { lock.withLock { cap } }
        set { lock.withLock { cap = newValue } }
    }

    public init(directory: URL, capBytes: Int) {
        self.directory = directory
        self.cap = capBytes
    }

    /// The names to delete, oldest first, so what is left fits in `cap`.
    public static func evictionPlan(_ entries: [Entry], cap: Int) -> [String] {
        var total = entries.reduce(0) { $0 + $1.size }
        var out: [String] = []
        for e in entries.sorted(by: { $0.lastUse < $1.lastUse }) where total > cap {
            out.append(e.name)
            total -= e.size
        }
        return out
    }

    /// A file name safe for any key (keys are photo ids or paths).
    static func fileName(_ key: String) -> String {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "." ? String($0) : "_" }.joined()
        if safe.count <= 80 && safe == key { return safe }
        return String(SHA256.hex(Data(key.utf8)).prefix(32)) + "_" + String(safe.suffix(40))
    }

    /// The file name a key is stored under.
    public static func name(for key: String) -> String { fileName(key) }

    private func fileURL(_ key: String) -> URL { directory.appendingPathComponent(Self.fileName(key)) }

    /// Lists the folder once (call under the lock).
    private func loadKnown() -> [String: Int] {
        if let known { return known }
        var map: [String: Int] = [:]
        for e in entries() { map[e.name] = e.size }
        known = map
        total = map.values.reduce(0, +)
        return map
    }

    /// The cached file, touched as used; nil when absent.
    public func url(for key: String) -> URL? {
        let u = fileURL(key)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)
        return u
    }

    /// Whether `key` is cached (from the running index: no disk access after the first listing, not touched).
    public func contains(_ key: String) -> Bool {
        lock.withLock { loadKnown()[Self.fileName(key)] != nil }
    }

    /// The file names on disk (compare with `name(for:)` to tell which keys are cached without asking one by one).
    public func cachedNames() -> Set<String> {
        lock.withLock { Set(loadKnown().keys) }
    }

    @discardableResult
    public func store(_ data: Data, key: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let u = fileURL(key)
        try data.write(to: u, options: .atomic)
        record(u.lastPathComponent, size: data.count)
        trim()
        return u
    }

    /// Moves a downloaded file in, then trims. `lastUse` back-dates it (a prefetched original: its capture date, so it
    /// goes before anything that was opened). With `onlyIfFits`, a file that would pass the cap is deleted instead and
    /// nil returned: nothing already cached is evicted for it.
    @discardableResult
    public func adopt(_ file: URL, key: String, lastUse: Date? = nil, onlyIfFits: Bool = false) throws -> URL? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let u = fileURL(key)
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
        if onlyIfFits {
            let fits = lock.withLock { () -> Bool in
                let replaced = loadKnown()[u.lastPathComponent] ?? 0
                return cap == Self.unlimited || total - replaced + size <= cap
            }
            guard fits else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
        }
        try? FileManager.default.removeItem(at: u)
        try FileManager.default.moveItem(at: file, to: u)
        try? FileManager.default.setAttributes([.modificationDate: lastUse ?? Date()], ofItemAtPath: u.path)
        record(u.lastPathComponent, size: size)
        trim()
        return u
    }

    private func record(_ name: String, size: Int) {
        lock.withLock {
            var map = loadKnown()
            total += size - (map[name] ?? 0)
            map[name] = size
            known = map
        }
    }

    public func entries() -> [Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files.compactMap { f in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return Entry(name: f.lastPathComponent, size: v.fileSize ?? 0, lastUse: v.contentModificationDate ?? .distantPast)
        }
    }

    public func totalBytes() -> Int {
        lock.withLock {
            _ = loadKnown()
            return total
        }
    }

    /// Deletes the least recently used files until the rest fits the cap (lists the folder only when it is over).
    public func trim() {
        lock.withLock {
            _ = loadKnown()
            guard total > cap else { return }
            for name in Self.evictionPlan(entries(), cap: cap) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
            known = nil
            _ = loadKnown()
        }
    }

    /// Forgets one key (the PC changed the file: an applied edit rotated or re-dated the original).
    public func remove(_ key: String) {
        let u = fileURL(key)
        lock.withLock {
            try? FileManager.default.removeItem(at: u)
            if var map = known, let size = map.removeValue(forKey: u.lastPathComponent) {
                total -= size
                known = map
            }
        }
    }

    public func removeAll() {
        lock.withLock {
            for e in entries() { try? FileManager.default.removeItem(at: directory.appendingPathComponent(e.name)) }
            known = [:]
            total = 0
        }
    }
}
