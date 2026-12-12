import Foundation

/// Files in one folder under a size cap; the least recently used go first. "Use" is the file's modification date,
/// touched on every read, so the order survives relaunches without an index file.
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

    public let directory: URL
    public var capBytes: Int
    private let lock = NSLock()

    public init(directory: URL, capBytes: Int) {
        self.directory = directory
        self.capBytes = capBytes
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

    /// The cached file, touched as used; nil when absent.
    public func url(for key: String) -> URL? {
        let u = directory.appendingPathComponent(Self.fileName(key))
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)
        return u
    }

    @discardableResult
    public func store(_ data: Data, key: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let u = directory.appendingPathComponent(Self.fileName(key))
        try data.write(to: u, options: .atomic)
        trim()
        return u
    }

    /// Moves a downloaded file in (a video), then trims.
    @discardableResult
    public func adopt(_ file: URL, key: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let u = directory.appendingPathComponent(Self.fileName(key))
        try? FileManager.default.removeItem(at: u)
        try FileManager.default.moveItem(at: file, to: u)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)
        trim()
        return u
    }

    public func entries() -> [Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files.compactMap { f in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return Entry(name: f.lastPathComponent, size: v.fileSize ?? 0, lastUse: v.contentModificationDate ?? .distantPast)
        }
    }

    public func totalBytes() -> Int { entries().reduce(0) { $0 + $1.size } }

    public func trim() {
        lock.withLock {
            for name in Self.evictionPlan(entries(), cap: capBytes) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    public func removeAll() {
        lock.withLock {
            for e in entries() { try? FileManager.default.removeItem(at: directory.appendingPathComponent(e.name)) }
        }
    }
}
