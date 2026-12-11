import Foundation

/// The Saved archive on disk: `Documents/Saved/<id>/item.json` plus the item's files, so the Files app shows
/// every page and video and the full backup carries everything. Every change goes through this actor, so the
/// archiver and the list never overwrite each other's edits.
public actor SavedStore {
    public static let itemFile = "item.json"

    public nonisolated let directory: URL
    private var items: [String: SavedItem] = [:]
    private var loaded = false

    public init(directory: URL) {
        self.directory = directory
    }

    public nonisolated func folder(for id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    /// Reads every item from disk (again). A broken or unfinished item folder is skipped.
    @discardableResult
    public func load() throws -> [SavedItem] {
        let fm = FileManager.default
        var out: [String: SavedItem] = [:]
        if fm.fileExists(atPath: directory.path) {
            let decoder = JSONFileStore.makeDecoder()
            for name in try fm.contentsOfDirectory(atPath: directory.path) where SavedItem.isValidID(name) {
                let url = folder(for: name).appendingPathComponent(Self.itemFile)
                guard let data = try? Data(contentsOf: url), var item = try? decoder.decode(SavedItem.self, from: data) else { continue }
                item.id = name
                out[name] = item
            }
        }
        items = out
        loaded = true
        return all()
    }

    private func ensureLoaded() {
        if !loaded { _ = try? load() }
    }

    /// Newest first.
    public func all() -> [SavedItem] {
        ensureLoaded()
        return items.values.sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $0.id > $1.id }
    }

    public func item(_ id: String) -> SavedItem? {
        ensureLoaded()
        return items[id]
    }

    /// The item saved from this address (tracking parameters and fragments ignored).
    public func item(url: String) -> SavedItem? {
        ensureLoaded()
        let key = SavedItem.canonicalURL(url)
        return items.values.first { $0.url.map(SavedItem.canonicalURL) == key }
    }

    public func upsert(_ item: SavedItem) throws {
        guard SavedItem.isValidID(item.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        ensureLoaded()
        try persist(item)
        items[item.id] = item
    }

    /// Changes one item in place; nil when it is gone (deleted meanwhile).
    @discardableResult
    public func update(_ id: String, _ change: @Sendable (inout SavedItem) -> Void) throws -> SavedItem? {
        ensureLoaded()
        guard var item = items[id] else { return nil }
        change(&item)
        try persist(item)
        items[id] = item
        return item
    }

    public func delete(_ id: String) throws {
        guard SavedItem.isValidID(id) else { return }
        ensureLoaded()
        items[id] = nil
        let url = folder(for: id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Writes a file into the item's folder (`name` may contain a subfolder: `images/1.jpg`).
    @discardableResult
    public func write(_ data: Data, name: String, for id: String) throws -> URL {
        let url = folder(for: id).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Removes the item's files but not the item (a retry starts clean).
    public func clearFiles(of id: String) throws {
        let fm = FileManager.default
        let dir = folder(for: id)
        guard fm.fileExists(atPath: dir.path) else { return }
        for name in try fm.contentsOfDirectory(atPath: dir.path) where name != Self.itemFile {
            try fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Bytes on disk under Documents/Saved.
    public func bytesUsed() throws -> Int { FolderUsage.bytes(in: directory) }

    /// The item's plain text (`text.txt`), for search.
    public func text(of id: String, maxCharacters: Int = 60_000) -> String? {
        guard let file = items[id]?.file(.text) else { return nil }
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent(file.path)) else { return nil }
        let s = String(decoding: data.prefix(maxCharacters * 4), as: UTF8.self)
        return s.count > maxCharacters ? String(s.prefix(maxCharacters)) : s
    }

    private func persist(_ item: SavedItem) throws {
        let dir = folder(for: item.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONFileStore.makeEncoder().encode(item)
        try data.write(to: dir.appendingPathComponent(Self.itemFile), options: .atomic)
    }
}
