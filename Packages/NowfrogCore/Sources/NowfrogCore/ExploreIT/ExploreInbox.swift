import Foundation

/// Photos handed over by the Shortcuts action, waiting for the ExploreIT store to take them.
/// Each entry is `<uuid>.<ext>` plus `<uuid>.json`; the JSON is written last, so an entry without it is unfinished
/// and ignored. Plain files, so the intent never shares an actor (or the queue file) with the running app.
public struct ExploreInbox: Sendable {
    public struct Meta: Codable, Equatable, Sendable {
        public var ext: String
        public var hashtags: String
        public var rating: Int
        public var addedAt: Date
    }

    public struct Entry: Equatable, Sendable {
        public let id: String
        public let file: URL
        public let meta: Meta
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func add(data: Data, ext: String, hashtags: String, rating: Int, at date: Date = Date()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let clean = Self.cleanExt(ext)
        try data.write(to: directory.appendingPathComponent("\(id).\(clean)"), options: .atomic)
        let meta = Meta(ext: clean, hashtags: hashtags, rating: max(0, min(5, rating)), addedAt: date)
        try JSONFileStore.makeEncoder().encode(meta).write(to: directory.appendingPathComponent("\(id).json"), options: .atomic)
    }

    /// Finished entries, oldest first.
    public func entries() -> [Entry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var out: [Entry] = []
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard ExploreFilename.isSafe(id), let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let meta = try? JSONFileStore.makeDecoder().decode(Meta.self, from: data) else { continue }
            guard let file = ExploreFilename.path(in: directory, "\(id).\(Self.cleanExt(meta.ext))"),
                  fm.fileExists(atPath: file.path) else { continue }
            out.append(Entry(id: id, file: file, meta: meta))
        }
        return out.sorted { $0.meta.addedAt != $1.meta.addedAt ? $0.meta.addedAt < $1.meta.addedAt : $0.id < $1.id }
    }

    public func remove(_ entry: Entry) {
        let fm = FileManager.default
        if let json = ExploreFilename.path(in: directory, "\(entry.id).json") { try? fm.removeItem(at: json) }
        if let file = ExploreFilename.path(in: directory, entry.file.lastPathComponent) { try? fm.removeItem(at: file) }
    }

    static func cleanExt(_ ext: String) -> String {
        let e = ext.lowercased().filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
        return e.isEmpty ? "jpg" : String(e.prefix(5))
    }
}
