import Foundation

/// What the Voice Memos screens show, sent after every change.
public struct VoiceMemoSnapshot: Equatable, Sendable {
    /// Not deleted, newest first.
    public var memos: [VoiceMemo]
    /// Recently Deleted, most recently deleted first.
    public var deleted: [VoiceMemo]
    public var folders: [String]
    public var transcripts: [UUID: String]

    public init(memos: [VoiceMemo] = [], deleted: [VoiceMemo] = [], folders: [String] = [], transcripts: [UUID: String] = [:]) {
        self.memos = memos
        self.deleted = deleted
        self.folders = folders
        self.transcripts = transcripts
    }
}

/// The Voice Memos section: files in `Documents/Voice Memos/` are the truth (and go into the R2 backup).
///
/// - `[<folder>/]<name>.m4a` + `<name>.json` (metadata) + `<name>.txt` (transcript, once made). Folders are real
///   folders, one level deep. Audio added from the Files app is adopted (a sidecar is written for it).
/// - `.recording/`: the recording being made (hidden: never backed up, swept at launch).
/// - `.deleted/<id>/`: Recently Deleted (hidden: off the backup; restorable on the phone until purged).
/// - `activity.jsonl` (recorded, edited, deleted) and `settings.json`.
public actor VoiceMemoStore {
    public static let scratchFolder = ".recording"
    public static let deletedFolder = ".deleted"
    public static let settingsName = "settings"
    static let audioExtension = "m4a"

    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let fileDate: @Sendable (URL) -> Date?

    /// Every memo, Recently Deleted included.
    private var memos: [UUID: VoiceMemo] = [:]
    private var transcripts: [UUID: String] = [:]
    /// For deleted memos: the folder they were in (nil = top level).
    private var deletedFrom: [UUID: String] = [:]
    private var folderNames: [String] = []
    private var loaded = false
    private var cachedSettings: VoiceMemoSettings?
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<VoiceMemoSnapshot>()

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() },
                fileDate: @escaping @Sendable (URL) -> Date? = VoiceMemoStore.modificationDate) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.fileDate = fileDate
    }

    public static let modificationDate: @Sendable (URL) -> Date? = { url in
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        memos = [:]
        transcripts = [:]
        deletedFrom = [:]
        var skipped: [SkippedFile] = []
        var count = 0

        folderNames = Self.visibleNames(in: directory).filter { Self.isDirectory(directory.appendingPathComponent($0)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let containers: [(String?, URL)] = [(nil, directory)] + folderNames.map { ($0, directory.appendingPathComponent($0, isDirectory: true)) }
        for (folder, url) in containers {
            for name in Self.visibleNames(in: url) where Self.isAudio(name) {
                let base = String(name.dropLast(Self.audioExtension.count + 1))
                if let memo = readMemo(base: base, in: url, folder: folder, deleted: false, skipped: &skipped) {
                    count += 1
                    memos[memo.id] = memo
                }
            }
        }
        let trash = directory.appendingPathComponent(Self.deletedFolder, isDirectory: true)
        for entry in (try? fm.contentsOfDirectory(atPath: trash.path)) ?? [] where !entry.hasPrefix(".") {
            let url = trash.appendingPathComponent(entry, isDirectory: true)
            guard Self.isDirectory(url), let audio = Self.visibleNames(in: url).first(where: Self.isAudio) else { continue }
            let base = String(audio.dropLast(Self.audioExtension.count + 1))
            if let memo = readMemo(base: base, in: url, folder: nil, deleted: true, skipped: &skipped) {
                memos[memo.id] = memo
            }
        }
        loaded = true
        lastReport = LoadReport(loaded: count, skipped: skipped)
        broadcast()
        return lastReport
    }

    /// One memo from its files; adopts audio without a sidecar and gives copies (same id) a new one.
    private func readMemo(base: String, in container: URL, folder: String?, deleted: Bool,
                          skipped: inout [SkippedFile]) -> VoiceMemo? {
        let fm = FileManager.default
        let audio = container.appendingPathComponent("\(base).\(Self.audioExtension)")
        let jsonURL = container.appendingPathComponent("\(base).json")
        let txtURL = container.appendingPathComponent("\(base).txt")
        let text = fm.fileExists(atPath: txtURL.path) ? (try? String(contentsOf: txtURL, encoding: .utf8)) : nil
        var memo: VoiceMemo
        var writable = true
        var origin: String?
        if fm.fileExists(atPath: jsonURL.path) {
            do {
                let sidecar = try JSONFileStore.makeDecoder().decode(VoiceMemoSidecar.self, from: Data(contentsOf: jsonURL))
                memo = sidecar.memo(folder: folder, fileBase: base, hasTranscript: text != nil)
                origin = sidecar.deletedFrom
            } catch {
                let shown = (deleted ? nil : folder).map { "\($0)/" } ?? ""
                skipped.append(SkippedFile(name: "\(shown)\(base).json", reason: SectionFiles.describe(error)))
                writable = false
                memo = adopted(base: base, audio: audio, folder: folder, hasTranscript: text != nil)
            }
        } else {
            memo = adopted(base: base, audio: audio, folder: folder, hasTranscript: text != nil)
        }
        var needsWrite = writable && !fm.fileExists(atPath: jsonURL.path)
        if memos[memo.id] != nil {
            memo.id = UUID()
            needsWrite = writable
        }
        if deleted {
            memo.folder = nil
            if memo.deletedAt == nil {
                memo.deletedAt = now()
                needsWrite = writable
            }
            if let origin { deletedFrom[memo.id] = origin }
        } else if memo.deletedAt != nil {
            // A deleted memo's files put back by hand: it is live again.
            memo.deletedAt = nil
            needsWrite = writable
        }
        if let text { transcripts[memo.id] = text }
        if needsWrite {
            try? SectionFiles.write(VoiceMemoSidecar(memo, deletedFrom: deleted ? origin : nil), to: jsonURL)
        }
        return memo
    }

    private func adopted(base: String, audio: URL, folder: String?, hasTranscript: Bool) -> VoiceMemo {
        VoiceMemo(title: base, recordedAt: fileDate(audio) ?? now(), duration: 0, folder: folder,
                  hasTranscript: hasTranscript, fileBase: base)
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    public func snapshot() -> VoiceMemoSnapshot {
        ensureLoaded()
        let live = memos.values.filter { $0.deletedAt == nil }
            .sorted { ($0.recordedAt, $0.id.uuidString) > ($1.recordedAt, $1.id.uuidString) }
        let gone = memos.values.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast, $0.id.uuidString) > ($1.deletedAt ?? .distantPast, $1.id.uuidString) }
        return VoiceMemoSnapshot(memos: live, deleted: gone, folders: folderNames, transcripts: transcripts)
    }

    public func all() -> [VoiceMemo] { snapshot().memos }
    public func recentlyDeleted() -> [VoiceMemo] { snapshot().deleted }

    public func folders() -> [String] {
        ensureLoaded()
        return folderNames
    }

    public func memo(_ id: UUID) -> VoiceMemo? {
        ensureLoaded()
        return memos[id]
    }

    public func transcript(_ id: UUID) -> String? {
        ensureLoaded()
        return transcripts[id]
    }

    public func audioURL(_ id: UUID) -> URL? {
        ensureLoaded()
        guard let m = memos[id] else { return nil }
        return container(of: m).appendingPathComponent("\(m.fileBase).\(Self.audioExtension)")
    }

    public func changes() -> AsyncStream<VoiceMemoSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: snapshot())
    }

    /// What global search indexes: live memos with their transcripts (Voice Memos is a Life section, not the Diary).
    public func searchItems() -> [SearchItem] {
        snapshot().memos.map { m in
            let parts = [m.folder, m.duration > 0 ? VoiceMemoFormat.duration(m.duration) : nil].compactMap { $0 }
            return SearchItem(id: "\(AppSection.voiceMemos.rawValue):\(m.id.uuidString)", section: .voiceMemos, title: m.title,
                              subtitle: parts.joined(separator: " · "), body: transcripts[m.id] ?? "", date: m.recordedAt)
        }
    }

    // MARK: Recording

    /// A fresh file in `.recording/` for the recorder to write into.
    public func newRecordingURL() throws -> URL {
        let folder = directory.appendingPathComponent(Self.scratchFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(UUID().uuidString).\(Self.audioExtension)")
    }

    /// Deletes what a crash or a kill left in `.recording/`. Returns how many files went.
    @discardableResult
    public func sweepRecordings() -> Int {
        let fm = FileManager.default
        let folder = directory.appendingPathComponent(Self.scratchFolder, isDirectory: true)
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if (try? fm.removeItem(at: folder.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }

    /// Files a finished recording (moved out of `url`) as a new memo.
    public func addRecording(from url: URL, recordedAt: Date, duration: TimeInterval, levels: [Float],
                             folder: String?, title: String? = nil) throws -> VoiceMemo {
        ensureLoaded()
        let folder = try existingFolder(folder)
        let chosen = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (chosen?.isEmpty == false ? chosen : nil)
            ?? VoiceMemoNaming.defaultTitle(existing: memos.values.filter { $0.deletedAt == nil }.map(\.title))
        let target = folderURL(folder)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let base = VoiceMemoNaming.uniqueBase(VoiceMemoNaming.sanitize(name), taken: Self.bases(in: target))
        try FileManager.default.moveItem(at: url, to: target.appendingPathComponent("\(base).\(Self.audioExtension)"))
        let memo = VoiceMemo(title: name, recordedAt: recordedAt, duration: max(0, duration), folder: folder,
                             waveform: Self.stored(levels), fileBase: base)
        try writeSidecar(memo)
        memos[memo.id] = memo
        log(.recorded, memo, value: Self.minutes(duration))
        broadcast()
        return memo
    }

    // MARK: Editing

    @discardableResult
    public func rename(_ id: UUID, to title: String) throws -> VoiceMemo {
        var m = try live(id)
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw LifeStoreError.invalid("Enter a name.") }
        let dir = container(of: m)
        let wanted = VoiceMemoNaming.sanitize(clean)
        if wanted != m.fileBase {
            var taken = Self.bases(in: dir)
            taken.remove(m.fileBase.lowercased())
            let base = VoiceMemoNaming.uniqueBase(wanted, taken: taken)
            try moveFiles(base: m.fileBase, from: dir, to: base, in: dir)
            m.fileBase = base
        }
        m.title = clean
        try writeSidecar(m)
        memos[id] = m
        log(.edited, m)
        broadcast()
        return m
    }

    public func setFavorite(_ id: UUID, _ on: Bool) throws {
        var m = try live(id)
        guard m.favorite != on else { return }
        m.favorite = on
        try writeSidecar(m)
        memos[id] = m
        broadcast()
    }

    /// Measured length (and waveform) of audio that came without them.
    public func setDuration(_ id: UUID, _ seconds: TimeInterval, levels: [Float]?) throws {
        var m = try existing(id)
        m.duration = max(0, seconds)
        if let levels { m.waveform = Self.stored(levels) }
        try writeSidecar(m)
        memos[id] = m
        broadcast()
    }

    /// Saves the transcript as `<name>.txt`. An empty one leaves no file (nothing was said).
    public func setTranscript(_ id: UUID, text: String, language: String?) throws {
        var m = try live(id)
        let url = container(of: m).appendingPathComponent("\(m.fileBase).txt")
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            try? FileManager.default.removeItem(at: url)
            transcripts[id] = nil
        } else {
            try Data(clean.utf8).write(to: url, options: .atomic)
            transcripts[id] = clean
        }
        m.hasTranscript = !clean.isEmpty
        m.transcriptLanguage = language
        m.transcribedAt = now()
        try writeSidecar(m)
        memos[id] = m
        broadcast()
    }

    public func removeTranscript(_ id: UUID) throws {
        var m = try live(id)
        try? FileManager.default.removeItem(at: container(of: m).appendingPathComponent("\(m.fileBase).txt"))
        transcripts[id] = nil
        m.hasTranscript = false
        m.transcribedAt = nil
        m.transcriptLanguage = nil
        try writeSidecar(m)
        memos[id] = m
        broadcast()
    }

    /// Puts edited audio (a trim) in place of the memo's; the old transcript no longer matches and goes.
    @discardableResult
    public func replaceAudio(_ id: UUID, with url: URL, duration: TimeInterval, levels: [Float]) throws -> VoiceMemo {
        var m = try live(id)
        let fm = FileManager.default
        let dir = container(of: m)
        let audio = dir.appendingPathComponent("\(m.fileBase).\(Self.audioExtension)")
        try? fm.removeItem(at: audio)
        try fm.moveItem(at: url, to: audio)
        try? fm.removeItem(at: dir.appendingPathComponent("\(m.fileBase).txt"))
        transcripts[id] = nil
        m.hasTranscript = false
        m.transcribedAt = nil
        m.transcriptLanguage = nil
        m.duration = max(0, duration)
        m.waveform = Self.stored(levels)
        m.editedAt = now()
        try writeSidecar(m)
        memos[id] = m
        log(.edited, m, value: Self.minutes(duration))
        broadcast()
        return m
    }

    @discardableResult
    public func duplicate(_ id: UUID) throws -> VoiceMemo {
        let m = try live(id)
        let fm = FileManager.default
        let dir = container(of: m)
        let title = "\(m.title) copy"
        let base = VoiceMemoNaming.uniqueBase(VoiceMemoNaming.sanitize(title), taken: Self.bases(in: dir))
        try fm.copyItem(at: dir.appendingPathComponent("\(m.fileBase).\(Self.audioExtension)"),
                        to: dir.appendingPathComponent("\(base).\(Self.audioExtension)"))
        var copy = m
        copy.id = UUID()
        copy.title = title
        copy.fileBase = base
        copy.favorite = false
        if let text = transcripts[id] {
            try Data(text.utf8).write(to: dir.appendingPathComponent("\(base).txt"), options: .atomic)
            transcripts[copy.id] = text
        }
        try writeSidecar(copy)
        memos[copy.id] = copy
        log(.recorded, copy, value: Self.minutes(copy.duration))
        broadcast()
        return copy
    }

    // MARK: Folders

    @discardableResult
    public func createFolder(_ name: String) throws -> String {
        ensureLoaded()
        let clean = try folderName(name)
        try FileManager.default.createDirectory(at: folderURL(clean), withIntermediateDirectories: true)
        folderNames.append(clean)
        sortFolders()
        broadcast()
        return clean
    }

    public func renameFolder(_ old: String, to name: String) throws {
        ensureLoaded()
        guard folderNames.contains(old) else { throw LifeStoreError.notFound }
        let clean = VoiceMemoNaming.sanitize(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard clean != old else { return }
        if clean.lowercased() != old.lowercased() { _ = try folderName(clean) }
        try Self.move(folderURL(old), to: folderURL(clean))
        folderNames = folderNames.map { $0 == old ? clean : $0 }
        sortFolders()
        for (id, m) in memos where m.folder == old && m.deletedAt == nil { memos[id]?.folder = clean }
        for (id, f) in deletedFrom where f == old { deletedFrom[id] = clean }
        broadcast()
    }

    /// Its recordings go to Recently Deleted; the folder itself goes once nothing else is in it.
    public func deleteFolder(_ name: String) throws {
        ensureLoaded()
        guard folderNames.contains(name) else { throw LifeStoreError.notFound }
        for m in memos.values where m.folder == name && m.deletedAt == nil {
            try moveToDeleted(m)
        }
        let url = folderURL(name)
        if Self.visibleNames(in: url).isEmpty { try? FileManager.default.removeItem(at: url) }
        if !Self.isDirectory(url) { folderNames.removeAll { $0 == name } }
        broadcast()
    }

    public func move(_ id: UUID, toFolder folder: String?) throws {
        var m = try live(id)
        let target = try existingFolder(folder)
        guard target != m.folder else { return }
        let from = container(of: m)
        let to = folderURL(target)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let base = VoiceMemoNaming.uniqueBase(m.fileBase, taken: Self.bases(in: to))
        try moveFiles(base: m.fileBase, from: from, to: base, in: to)
        m.fileBase = base
        m.folder = target
        try writeSidecar(m)
        memos[id] = m
        broadcast()
    }

    // MARK: Recently Deleted

    public func delete(_ id: UUID) throws {
        let m = try live(id)
        try moveToDeleted(m)
        broadcast()
    }

    private func moveToDeleted(_ m: VoiceMemo) throws {
        let from = container(of: m)
        var gone = m
        gone.deletedAt = now()
        gone.folder = nil
        let to = container(of: gone)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        try moveFiles(base: m.fileBase, from: from, to: m.fileBase, in: to)
        if let f = m.folder { deletedFrom[m.id] = f } else { deletedFrom[m.id] = nil }
        try writeSidecar(gone)
        memos[m.id] = gone
        log(.deleted, m)
    }

    @discardableResult
    public func restore(_ id: UUID) throws -> VoiceMemo {
        ensureLoaded()
        guard var m = memos[id], m.deletedAt != nil else { throw LifeStoreError.notFound }
        let fm = FileManager.default
        let from = container(of: m)
        let folder = deletedFrom[id]
        if let folder, !folderNames.contains(folder) {
            try fm.createDirectory(at: folderURL(folder), withIntermediateDirectories: true)
            folderNames.append(folder)
            sortFolders()
        }
        let to = folderURL(folder)
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let base = VoiceMemoNaming.uniqueBase(m.fileBase, taken: Self.bases(in: to))
        try moveFiles(base: m.fileBase, from: from, to: base, in: to)
        try? fm.removeItem(at: from)
        m.fileBase = base
        m.folder = folder
        m.deletedAt = nil
        deletedFrom[id] = nil
        try writeSidecar(m)
        memos[id] = m
        broadcast()
        return m
    }

    /// Removes a Recently Deleted memo for good.
    public func erase(_ id: UUID) throws {
        ensureLoaded()
        guard let m = memos[id], m.deletedAt != nil else { throw LifeStoreError.notFound }
        try FileManager.default.removeItem(at: container(of: m))
        memos[id] = nil
        transcripts[id] = nil
        deletedFrom[id] = nil
        broadcast()
    }

    public func eraseAllDeleted() {
        for m in snapshot().deleted { try? erase(m.id) }
    }

    /// Erases what has been in Recently Deleted for `days` days or more (0 = keep until erased by hand).
    @discardableResult
    public func purgeExpired(after days: Int) -> Int {
        guard days > 0 else { return 0 }
        let limit = now().addingTimeInterval(-Double(days) * 86_400)
        var count = 0
        for m in snapshot().deleted where (m.deletedAt ?? .distantFuture) <= limit {
            if (try? erase(m.id)) != nil { count += 1 }
        }
        return count
    }

    // MARK: Settings

    public func settings() -> VoiceMemoSettings {
        if let cachedSettings { return cachedSettings }
        let read = (try? JSONFileStore(directory: directory).read(VoiceMemoSettings.self, name: Self.settingsName)) ?? nil
        let s = read ?? VoiceMemoSettings()
        cachedSettings = s
        return s
    }

    public func saveSettings(_ s: VoiceMemoSettings) throws {
        try JSONFileStore(directory: directory).write(s, name: Self.settingsName)
        cachedSettings = s
    }

    // MARK: Helpers

    private func existing(_ id: UUID) throws -> VoiceMemo {
        ensureLoaded()
        guard let m = memos[id] else { throw LifeStoreError.notFound }
        return m
    }

    private func live(_ id: UUID) throws -> VoiceMemo {
        let m = try existing(id)
        guard m.deletedAt == nil else { throw LifeStoreError.notFound }
        return m
    }

    private func existingFolder(_ folder: String?) throws -> String? {
        guard let folder else { return nil }
        guard folderNames.contains(folder) else { throw LifeStoreError.invalid("That folder no longer exists.") }
        return folder
    }

    private func folderName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LifeStoreError.invalid("Enter a folder name.") }
        let clean = VoiceMemoNaming.sanitize(trimmed)
        let lower = clean.lowercased()
        guard !folderNames.contains(where: { $0.lowercased() == lower }),
              !FileManager.default.fileExists(atPath: folderURL(clean).path) else {
            throw LifeStoreError.invalid("A folder named “\(clean)” already exists.")
        }
        return clean
    }

    private func sortFolders() {
        folderNames.sort { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func folderURL(_ folder: String?) -> URL {
        folder.map { directory.appendingPathComponent($0, isDirectory: true) } ?? directory
    }

    private func container(of m: VoiceMemo) -> URL {
        if m.deletedAt != nil {
            return directory.appendingPathComponent(Self.deletedFolder, isDirectory: true)
                .appendingPathComponent(m.id.uuidString, isDirectory: true)
        }
        return folderURL(m.folder)
    }

    private func writeSidecar(_ m: VoiceMemo) throws {
        let url = container(of: m).appendingPathComponent("\(m.fileBase).json")
        try SectionFiles.write(VoiceMemoSidecar(m, deletedFrom: m.deletedAt == nil ? nil : deletedFrom[m.id]), to: url)
    }

    /// Moves `<base>.m4a|json|txt` (those that exist). A change of case only goes through a temporary name.
    private func moveFiles(base: String, from: URL, to newBase: String, in dest: URL) throws {
        for ext in [Self.audioExtension, "json", "txt"] {
            let src = from.appendingPathComponent("\(base).\(ext)")
            guard FileManager.default.fileExists(atPath: src.path) else { continue }
            try Self.move(src, to: dest.appendingPathComponent("\(newBase).\(ext)"))
        }
    }

    private static func move(_ src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if src.path.lowercased() == dst.path.lowercased() {
            guard src.path != dst.path else { return }
            let temp = src.deletingLastPathComponent().appendingPathComponent(".rename-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: temp)
            try fm.moveItem(at: temp, to: dst)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }

    private func log(_ kind: ActivityKind, _ m: VoiceMemo, value: Decimal? = nil) {
        try? activity.append(ActivityEvent(section: .voiceMemos, kind: kind, itemId: m.id.uuidString, title: m.title,
                                           at: now(), value: value))
    }

    private func broadcast() {
        listeners.send(snapshot())
    }

    static func minutes(_ seconds: TimeInterval) -> Decimal {
        Decimal(Int((max(0, seconds) / 60 * 100).rounded())) / 100
    }

    static func stored(_ levels: [Float]) -> [UInt8] {
        let points = levels.count > VoiceMemoWaveform.maxStoredPoints
            ? VoiceMemoWaveform.resample(levels, to: VoiceMemoWaveform.maxStoredPoints) : levels
        return VoiceMemoWaveform.encode(points)
    }

    static func isAudio(_ name: String) -> Bool {
        !name.hasPrefix(".") && name.lowercased().hasSuffix(".\(audioExtension)") && name.count > audioExtension.count + 1
    }

    static func visibleNames(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// File names (without extension, lowercased) already used in a folder, folders included.
    static func bases(in dir: URL) -> Set<String> {
        Set(visibleNames(in: dir).map { name -> String in
            let url = URL(fileURLWithPath: name)
            return (url.pathExtension.isEmpty ? name : url.deletingPathExtension().lastPathComponent).lowercased()
        })
    }
}
