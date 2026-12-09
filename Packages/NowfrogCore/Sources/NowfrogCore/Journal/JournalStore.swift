import Foundation

/// Puts a Journal file or folder under complete data protection: unreadable while the phone is locked.
public struct JournalProtection: Sendable {
    public let apply: @Sendable (URL) throws -> Void

    public init(apply: @escaping @Sendable (URL) throws -> Void) {
        self.apply = apply
    }

    /// `FileProtectionType.complete` on iOS (folders too, so files created inside inherit it); nothing elsewhere.
    public static let complete = JournalProtection { url in
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        #endif
    }

    /// Options for writing a Journal file.
    static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtection]
        #else
        return [.atomic]
        #endif
    }
}

public struct JournalImportReport: Equatable, Sendable {
    public var imported = 0
    public var alreadyThere = 0
    public var skipped: [SkippedFile] = []
    /// Photos or recordings the export pointed to but did not contain.
    public var missingMedia = 0
    /// Media references pointing outside the export folder (absolute paths, `..` escapes, links): never read.
    public var refusedMedia = 0
    /// Entries from an earlier import brought up to date: hashtags added as tags and, when never edited here,
    /// their text read again (lists included).
    public var refreshed = 0

    public init() {}
}

/// The Journal: Markdown files in `Documents/Journal/YYYY/MM/`, attachments in a folder named like the entry.
/// The files are the truth. Everything this actor holds in memory is dropped by `close()` (the Journal locked).
public actor JournalStore {
    public static let settingsFileName = "settings.json"

    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let protection: JournalProtection

    private var entries: [UUID: JournalEntry] = [:]
    private var files: [UUID: URL] = [:]
    public private(set) var isLoaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current,
                protection: JournalProtection = .complete) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
        self.protection = protection
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        protect(directory)
        var found: [UUID: JournalEntry] = [:]
        var foundFiles: [UUID: URL] = [:]
        var skipped: [SkippedFile] = []
        for (url, relative) in Self.markdownFiles(in: directory) {
            // Files restored from the backup or dropped in through Files get the same protection.
            protect(url)
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let e = try JournalFile.parse(text, fileName: url.lastPathComponent, calendar: calendar)
                if let other = foundFiles[e.id] {
                    skipped.append(SkippedFile(name: relative, reason: "Same id as \(other.lastPathComponent)"))
                    continue
                }
                found[e.id] = e
                foundFiles[e.id] = url
            } catch {
                skipped.append(SkippedFile(name: relative, reason: (error as? LocalizedError)?.errorDescription ?? String(describing: error)))
            }
        }
        entries = found
        files = foundFiles
        isLoaded = true
        lastReport = LoadReport(loaded: found.count, skipped: skipped)
        return lastReport
    }

    /// Forgets every entry held in memory (the Journal locked). The next read loads the files again.
    public func close() {
        entries = [:]
        files = [:]
        isLoaded = false
    }

    /// Entries held in memory right now (0 after `close()`).
    public var cachedCount: Int { entries.count }

    private func ensureLoaded() {
        if !isLoaded { load() }
    }

    /// Newest first.
    public func all() -> [JournalEntry] {
        ensureLoaded()
        return JournalQuery.sorted(Array(entries.values))
    }

    public func entry(_ id: UUID) -> JournalEntry? {
        ensureLoaded()
        return entries[id]
    }

    // MARK: Changing

    public func create(_ draft: JournalDraft) throws -> JournalEntry {
        ensureLoaded()
        let at = Self.second(now())
        var e = JournalEntry(id: UUID(), date: Self.second(draft.date), createdAt: at, updatedAt: at, title: draft.title,
                             text: draft.text, mood: draft.mood, feelings: draft.feelings, tags: draft.tags,
                             bookmarked: draft.bookmarked, location: draft.location, weather: draft.weather,
                             prompt: draft.prompt)
        e = try Self.cleaned(e)
        try write(e)
        log(.created, e)
        return e
    }

    /// Saves an edited entry; a new date moves its file and attachments to the right folder.
    @discardableResult
    public func update(_ edited: JournalEntry) throws -> JournalEntry {
        guard let old = entryOrNil(edited.id) else { throw LifeStoreError.notFound }
        var e = edited
        e.createdAt = old.createdAt
        e.date = Self.second(e.date)
        e.updatedAt = Self.second(now())
        e = try Self.cleaned(e)
        try write(e)
        log(.edited, e)
        return e
    }

    @discardableResult
    public func setBookmarked(_ id: UUID, _ on: Bool) throws -> JournalEntry {
        guard var e = entryOrNil(id) else { throw LifeStoreError.notFound }
        e.bookmarked = on
        try write(e)
        return e
    }

    /// Moves the entry's file and its attachments folder to `Journal/.trash/` (kept out of the backup).
    public func delete(_ id: UUID) throws {
        guard let e = entryOrNil(id) else { throw LifeStoreError.notFound }
        let url = files[id] ?? fileURL(e)
        let folder = attachmentsFolder(for: url)
        try SectionFiles.moveToTrash(url, directory: directory)
        if FileManager.default.fileExists(atPath: folder.path) {
            try SectionFiles.moveToTrash(folder, directory: directory)
        }
        entries[id] = nil
        files[id] = nil
        log(.deleted, e, countWords: false)
    }

    // MARK: Attachments

    /// Stores `data` as the next `photo-N` / `video-N` / `audio-N` file of the entry.
    public func addAttachment(_ data: Data, kind: JournalAttachmentKind, fileExtension: String,
                              to id: UUID) throws -> JournalAttachment {
        guard var e = entryOrNil(id), let url = files[id] else { throw LifeStoreError.notFound }
        let folder = attachmentsFolder(for: url)
        try makeFolder(folder)
        let ext = fileExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        // One past the highest number in the list or the folder, so a file left behind is never overwritten.
        let inFolder = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("\(kind.rawValue)-") }
        let used = (e.attachments(kind).map(\.fileName) + inFolder).compactMap(Self.number(in:))
        let n = (used.max() ?? 0) + 1
        let name = "\(kind.rawValue)-\(n)" + (ext.isEmpty ? "" : ".\(ext)")
        let target = folder.appendingPathComponent(name)
        try data.write(to: target, options: JournalProtection.writeOptions)
        protect(target)
        let attachment = JournalAttachment(kind: kind, fileName: name)
        e.attachments.append(attachment)
        e.updatedAt = Self.second(now())
        try write(e)
        return attachment
    }

    public func removeAttachment(_ attachment: JournalAttachment, from id: UUID) throws {
        guard var e = entryOrNil(id), let url = files[id] else { throw LifeStoreError.notFound }
        let file = attachmentsFolder(for: url).appendingPathComponent(attachment.fileName)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        e.attachments.removeAll { $0 == attachment }
        e.updatedAt = Self.second(now())
        try write(e)
    }

    public func attachmentURL(_ attachment: JournalAttachment, of id: UUID) -> URL? {
        ensureLoaded()
        guard let url = files[id] else { return nil }
        return attachmentsFolder(for: url).appendingPathComponent(attachment.fileName)
    }

    // MARK: Settings

    public func settings() -> JournalSettings {
        let url = directory.appendingPathComponent(Self.settingsFileName)
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONFileStore.makeDecoder().decode(JournalSettings.self, from: data) else { return JournalSettings() }
        return s
    }

    public func saveSettings(_ s: JournalSettings) throws {
        try makeFolder(directory)
        let url = directory.appendingPathComponent(Self.settingsFileName)
        try JSONFileStore.makeEncoder().encode(s).write(to: url, options: JournalProtection.writeOptions)
        protect(url)
    }

    // MARK: Apple Journal

    /// Imports an unzipped Apple Journal export (`AppleJournalEntries/Entries/*.html` + `Resources/`).
    /// Importing the same export again adds nothing: each page gets an id derived from its name and contents.
    public func importAppleJournal(from folder: URL) throws -> JournalImportReport {
        ensureLoaded()
        var report = JournalImportReport()
        let pages = Self.files(in: folder, extensions: ["html", "htm"]).filter { $0.url.lastPathComponent.lowercased() != "index.html" }
        for (url, relative) in pages {
            // A linked page or folder could point anywhere: only pages really inside the export are read.
            guard AppleJournalImport.isInside(url, folder),
                  (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType != .typeSymbolicLink
            else {
                report.skipped.append(SkippedFile(name: relative, reason: "Outside the export folder"))
                continue
            }
            guard let data = try? Data(contentsOf: url), let html = String(data: data, encoding: .utf8) else {
                report.skipped.append(SkippedFile(name: relative, reason: "Not readable as text"))
                continue
            }
            let id = JournalFile.nameID("apple:\(url.lastPathComponent):\(SHA256.hex(data))")
            let page = AppleJournalImport.parse(html: html, fileName: url.lastPathComponent, calendar: calendar)
            var text = page.text
            if !page.extras.isEmpty {
                text += (text.isEmpty ? "" : "\n\n") + page.extras.joined(separator: "\n")
            }
            let tags = [Self.appleJournalTag] + page.tags
            if let existing = entries[id] {
                report.alreadyThere += 1
                if try refresh(existing, title: page.title, text: text, tags: tags) { report.refreshed += 1 }
                continue
            }
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            let date = Self.second(page.date ?? modified ?? now())
            if page.title.isEmpty && text.isEmpty && page.assets.isEmpty {
                report.skipped.append(SkippedFile(name: relative, reason: "Empty page"))
                continue
            }
            var e = JournalEntry(id: id, date: date, createdAt: Self.second(now()), updatedAt: Self.second(now()),
                                 title: page.title, text: text, feelings: page.feelings, tags: tags,
                                 location: page.place.map { JournalLocation(name: $0) }, prompt: page.prompt)
            e = try Self.cleaned(e, allowEmpty: true)
            try write(e)
            for asset in page.assets {
                guard let source = AppleJournalImport.resolve(asset.path, from: url.deletingLastPathComponent(), within: folder)
                else {
                    report.refusedMedia += 1
                    continue
                }
                guard let bytes = try? Data(contentsOf: source) else {
                    report.missingMedia += 1
                    continue
                }
                _ = try addAttachment(bytes, kind: asset.kind, fileExtension: source.pathExtension, to: id)
            }
            log(.created, entries[id] ?? e)
            report.imported += 1
        }
        return report
    }

    public static let appleJournalTag = "Apple Journal"

    /// An imported entry counts as untouched while its last change is this close to its import (copying its
    /// media is part of the import).
    static let untouchedWindow: TimeInterval = 600

    /// Brings an entry from an earlier import up to date with what the importer reads now. Title and text are
    /// replaced only when the entry was never edited after the import; tags are only ever added. The entry's
    /// `updatedAt` is kept, so it still counts as untouched. Returns whether anything changed.
    private func refresh(_ existing: JournalEntry, title: String, text: String, tags: [String]) throws -> Bool {
        var e = existing
        if e.updatedAt.timeIntervalSince(e.createdAt) <= Self.untouchedWindow {
            e.title = title
            e.text = text
        }
        let known = Set(e.tags.map { $0.lowercased() })
        e.tags += tags.filter { !known.contains($0.lowercased()) }
        e = try Self.cleaned(e, allowEmpty: true)
        guard e != existing else { return false }
        try write(e)
        return true
    }

    /// Writes `e` exactly as given (tests use it to stand in for a file written by an older version).
    func writeAsIs(_ e: JournalEntry) throws {
        ensureLoaded()
        try write(e)
    }

    // MARK: Files

    private func entryOrNil(_ id: UUID) -> JournalEntry? {
        ensureLoaded()
        return entries[id]
    }

    private func fileURL(_ e: JournalEntry) -> URL {
        let p = calendar.dateComponents([.year, .month], from: e.date)
        return directory.appendingPathComponent(String(format: "%04d", p.year ?? 0), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", p.month ?? 0), isDirectory: true)
            .appendingPathComponent(JournalFile.baseName(e, calendar: calendar) + ".md")
    }

    private func attachmentsFolder(for file: URL) -> URL {
        file.deletingPathExtension()
    }

    /// Writes the entry where its date says; when that changed, moves the old file's attachments along.
    private func write(_ e: JournalEntry) throws {
        let target = fileURL(e)
        let fm = FileManager.default
        try makeFolder(target.deletingLastPathComponent())
        try Data(JournalFile.render(e).utf8).write(to: target, options: JournalProtection.writeOptions)
        protect(target)
        if let old = files[e.id], old.standardizedFileURL.path != target.standardizedFileURL.path {
            let oldFolder = attachmentsFolder(for: old)
            let newFolder = attachmentsFolder(for: target)
            if fm.fileExists(atPath: oldFolder.path) {
                if fm.fileExists(atPath: newFolder.path) { try fm.removeItem(at: newFolder) }
                try fm.moveItem(at: oldFolder, to: newFolder)
                protect(newFolder)
            }
            if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
        }
        entries[e.id] = e
        files[e.id] = target
    }

    /// Creates the folder (and its parents up to the Journal folder), each one protected.
    private func makeFolder(_ folder: URL) throws {
        let fm = FileManager.default
        var chain: [URL] = []
        var current = folder.standardizedFileURL
        let root = directory.standardizedFileURL.path
        while current.path.count >= root.count {
            chain.append(current)
            if current.path == root { break }
            current = current.deletingLastPathComponent()
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in chain.reversed() { protect(url) }
    }

    private func protect(_ url: URL) {
        try? protection.apply(url)
    }

    private func log(_ kind: ActivityKind, _ e: JournalEntry, countWords: Bool = true) {
        // Counts only: the title stays empty so no word of the Journal leaves it through the activity log.
        try? activity.append(ActivityEvent(section: .journal, kind: kind, itemId: e.id.uuidString, title: "",
                                           at: Self.second(now()), value: countWords ? Decimal(e.wordCount) : nil))
        protect(activity.url)
    }

    // MARK: Helpers

    static func second(_ d: Date) -> Date {
        Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down))
    }

    static func number(in fileName: String) -> Int? {
        let stem = fileName.split(separator: ".").first ?? ""
        return stem.split(separator: "-").last.flatMap { Int($0) }
    }

    static func cleaned(_ entry: JournalEntry, allowEmpty: Bool = false) throws -> JournalEntry {
        var e = entry
        e.title = JournalFile.oneLine(e.title)
        // A `#word` in the title or text is one of the entry's tags.
        e.tags = JournalFile.cleanList(JournalHashtags.merge(JournalFile.cleanList(e.tags), from: e.title + "\n" + e.text))
        e.feelings = JournalFile.cleanList(e.feelings)
        if let loc = e.location, JournalFile.oneLine(loc.name).isEmpty { e.location = nil }
        if let p = e.prompt, JournalFile.oneLine(p).isEmpty { e.prompt = nil }
        let empty = e.title.isEmpty && e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && e.attachments.isEmpty
        if empty && !allowEmpty { throw LifeStoreError.invalid("Write something first.") }
        return e
    }

    static func markdownFiles(in root: URL) -> [(url: URL, relative: String)] {
        files(in: root, extensions: ["md"])
    }

    /// Most entries (files and folders) one walk looks at: a hostile or huge folder cannot keep the app busy.
    static let walkLimit = 10_000

    /// Files with one of `extensions` anywhere below `root`, skipping hidden files and folders (`.trash`).
    /// Symbolic links are never followed or returned; each real folder is visited once; at most `limit`
    /// entries are looked at.
    static func files(in root: URL, extensions: Set<String>, limit: Int = walkLimit) -> [(url: URL, relative: String)] {
        let fm = FileManager.default
        var out: [(URL, String)] = []
        var visited = Set<String>()
        var seen = 0
        func isLink(_ url: URL) -> Bool {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return true }
            // attributesOfItem does not follow links (lstat), also where resource values are thin.
            return (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
        }
        func walk(_ dir: URL, _ prefix: String, _ depth: Int) {
            guard depth < 12, seen < limit else { return }
            guard visited.insert(dir.standardizedFileURL.resolvingSymlinksInPath().path).inserted else { return }
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                guard seen < limit else { return }
                seen += 1
                let url = dir.appendingPathComponent(name)
                guard !isLink(url) else { continue }
                let rel = prefix.isEmpty ? name : "\(prefix)/\(name)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    walk(url, rel, depth + 1)
                } else if extensions.contains(url.pathExtension.lowercased()) {
                    out.append((url, rel))
                }
            }
        }
        walk(root, "", 0)
        return out
    }
}
