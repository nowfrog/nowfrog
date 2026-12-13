import Foundation

/// Things handed over by the share extension and the "Send to nowfrog" Shortcuts action, waiting for the app.
/// One folder per item: `<id>/<file>` (files only) plus `<id>/item.json`, written last, so a folder without it is
/// unfinished and ignored. Plain files in the shared App Group container: the extension never talks to the app.
public struct ShareInbox: Sendable {
    public enum Origin: String, Codable, Sendable {
        case shareSheet, shortcuts
    }

    public struct Meta: Codable, Equatable, Sendable {
        public var kind: ShareItemKind
        public var destination: ShareDestination
        /// The file's name inside the item folder (files only).
        public var filename: String?
        public var text: String?
        public var url: String?
        /// The page title the sharing app gave with a link.
        public var title: String?
        public var origin: Origin
        /// SmileAI only: AI Photos (`ai`) or Shorts (`tiky`). nil (older entries, Shortcuts): AI Photos.
        public var smileFolder: SmileFolder? = nil
        /// Games, Notes, Wardrobe, Shop, Books, Movies, TV: the item the file goes into, picked in the share sheet
        /// (nil: none picked; the app asks, or makes a new one where the destination allows).
        public var target: ShareTarget? = nil
        public var addedAt: Date
        public var attempts: Int
        public var lastProblem: String?
    }

    public struct Entry: Equatable, Sendable {
        public let id: String
        public let folder: URL
        public let meta: Meta

        public var file: URL? { meta.filename.map { folder.appendingPathComponent($0) } }

        /// The router's view of the entry.
        public var item: ShareItem {
            if let u = meta.url, let url = URL(string: u) { return .link(url, title: meta.title) }
            if let t = meta.text { return .text(t) }
            return .file(kind: meta.kind, filename: meta.filename ?? "")
        }
    }

    static let metaName = "item.json"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Adding

    /// Copies (or moves) a file into a new entry.
    public func addFile(at source: URL, move: Bool, filename: String, kind: ShareItemKind, destination: ShareDestination,
                        origin: Origin, smileFolder: SmileFolder? = nil, target: ShareTarget? = nil,
                        at date: Date = Date()) throws {
        let ext = (source.lastPathComponent as NSString).pathExtension
        let name = Self.safeName(filename.isEmpty ? source.lastPathComponent : filename, fallbackExt: ext.isEmpty ? "dat" : ext)
        let folder = try newFolder()
        let copy = folder.appendingPathComponent(name)
        do {
            if move {
                try FileManager.default.moveItem(at: source, to: copy)
            } else {
                try FileManager.default.copyItem(at: source, to: copy)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        try finish(folder, Meta(kind: kind, destination: destination, filename: name, text: nil, url: nil, title: nil,
                                origin: origin, smileFolder: smileFolder, target: target, addedAt: date, attempts: 0, lastProblem: nil))
    }

    /// Writes bytes as a new entry (Shortcuts hands data, not always a file).
    public func addData(_ data: Data, filename: String, kind: ShareItemKind, destination: ShareDestination,
                        origin: Origin, smileFolder: SmileFolder? = nil, target: ShareTarget? = nil,
                        at date: Date = Date()) throws {
        let ext = (filename as NSString).pathExtension
        let name = Self.safeName(filename, fallbackExt: ext.isEmpty ? "dat" : ext)
        let folder = try newFolder()
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        try finish(folder, Meta(kind: kind, destination: destination, filename: name, text: nil, url: nil, title: nil,
                                origin: origin, smileFolder: smileFolder, target: target, addedAt: date, attempts: 0, lastProblem: nil))
    }

    public func addText(_ text: String, destination: ShareDestination, origin: Origin, at date: Date = Date()) throws {
        let folder = try newFolder()
        try finish(folder, Meta(kind: .text, destination: destination, filename: nil, text: text, url: nil, title: nil,
                                origin: origin, addedAt: date, attempts: 0, lastProblem: nil))
    }

    public func addLink(_ url: URL, title: String?, destination: ShareDestination, origin: Origin, at date: Date = Date()) throws {
        let folder = try newFolder()
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        try finish(folder, Meta(kind: .url, destination: destination, filename: nil, text: nil, url: url.absoluteString,
                                title: cleanTitle?.isEmpty == false ? cleanTitle : nil,
                                origin: origin, addedAt: date, attempts: 0, lastProblem: nil))
    }

    // MARK: Reading

    /// Finished entries, oldest first.
    public func entries() -> [Entry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var out: [Entry] = []
        for name in names where Self.isSafeId(name) {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.metaName)),
                  let meta = try? JSONFileStore.makeDecoder().decode(Meta.self, from: data) else { continue }
            if let f = meta.filename {
                guard Self.safeName(f, fallbackExt: "dat") == f, fm.fileExists(atPath: folder.appendingPathComponent(f).path) else { continue }
            }
            out.append(Entry(id: name, folder: folder, meta: meta))
        }
        return out.sorted { $0.meta.addedAt != $1.meta.addedAt ? $0.meta.addedAt < $1.meta.addedAt : $0.id < $1.id }
    }

    // MARK: Changing

    public func remove(_ entry: Entry) {
        guard Self.isSafeId(entry.id) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.id, isDirectory: true))
    }

    /// Counts a failed try (kept for the next one), with what went wrong.
    public func recordAttempt(_ entry: Entry, note: String?) throws {
        var meta = entry.meta
        meta.attempts += 1
        meta.lastProblem = note
        try write(meta, in: entry.folder)
    }

    public func setDestination(_ entry: Entry, _ destination: ShareDestination) throws {
        var meta = entry.meta
        meta.destination = destination
        try write(meta, in: entry.folder)
    }

    /// The item picked later in the app (none was picked in the share sheet, or it is gone).
    public func setTarget(_ entry: Entry, _ target: ShareTarget?) throws {
        var meta = entry.meta
        meta.target = target
        meta.lastProblem = nil
        try write(meta, in: entry.folder)
    }

    /// Removes folders a crashed extension left without `item.json`, last touched before `date`.
    @discardableResult
    public func sweepUnfinished(olderThan date: Date) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        for name in names where Self.isSafeId(name) {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard !fm.fileExists(atPath: folder.appendingPathComponent(Self.metaName).path) else { continue }
            let modified = (try? fm.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date) ?? .distantPast
            if modified < date, (try? fm.removeItem(at: folder)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: Helpers

    private func newFolder() throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func finish(_ folder: URL, _ meta: Meta) throws {
        do {
            try write(meta, in: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func write(_ meta: Meta, in folder: URL) throws {
        try JSONFileStore.makeEncoder().encode(meta).write(to: folder.appendingPathComponent(Self.metaName), options: .atomic)
    }

    static func isSafeId(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
    }

    /// The last path component, without characters Files or the servers dislike, never hidden, never empty,
    /// at most 120 characters, keeping its extension.
    public static func safeName(_ raw: String, fallbackExt: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let banned: Set<Character> = [":", "?", "*", "\"", "<", ">", "|", "\u{0}"]
        var name = String(last.map { banned.contains($0) || $0.isNewline ? "_" : $0 })
        while name.hasPrefix(".") || name.hasPrefix(" ") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        let cleanFallback = fallbackExt.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if name.isEmpty || stem.isEmpty {
            return "file." + (cleanFallback.isEmpty ? "dat" : cleanFallback)
        }
        if name.count > 120 {
            let keep = ext.isEmpty ? "" : "." + ext
            name = String(stem.prefix(120 - keep.count)) + keep
        }
        return name
    }
}
