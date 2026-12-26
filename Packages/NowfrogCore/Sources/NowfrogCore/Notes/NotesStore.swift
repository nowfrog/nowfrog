import Foundation

/// The Notes section: files in `Documents/Notes/` are the truth (and go into the R2 backup, which is also what the
/// Claude connector reads).
///
/// - `[<folder>/]<title>.md`: one note (front matter + nowfrog Markdown, `NoteMarkdown`). Folders are real folders,
///   one level deep. A `.md` put there from the Files app is adopted (front matter added, text left as it was).
/// - `_Attachments/<note id>/`: the note's pictures and files (never a notes folder).
/// - `.deleted/<id>.md`: Recently Deleted (hidden: off the backup; restorable on the phone until purged).
/// - `activity.jsonl` (created, edited, deleted; a locked note is logged as "Locked note") and `settings.json`.
public actor NotesStore {
    public static let deletedFolder = ".deleted"
    public static let attachmentsFolder = NoteMarkdown.attachmentsFolder
    public static let settingsName = "settings"
    static let fileExtension = "md"
    /// An edit is logged at most this often per note (the editor saves as you type).
    static let editLogInterval: TimeInterval = 3600

    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let fileDate: @Sendable (URL) -> Date?

    /// Every note, Recently Deleted included.
    private var notes: [UUID: Note] = [:]
    private var documents: [UUID: NoteDocument] = [:]
    /// For deleted notes: the folder they were in (nil = no folder).
    private var deletedFrom: [UUID: String] = [:]
    private var folderNames: [String] = []
    private var lastEditLogged: [UUID: Date] = [:]
    private var loaded = false
    private var cachedSettings: NotesSettings?
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<NotesSnapshot>()

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() },
                fileDate: @escaping @Sendable (URL) -> Date? = VoiceMemoStore.modificationDate) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.fileDate = fileDate
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        notes = [:]
        documents = [:]
        deletedFrom = [:]
        var skipped: [SkippedFile] = []
        var count = 0
        folderNames = VoiceMemoStore.visibleNames(in: directory)
            .filter { VoiceMemoStore.isDirectory(directory.appendingPathComponent($0)) && !Self.isReserved($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let containers: [(String?, URL)] = [(nil, directory)] + folderNames.map { ($0, directory.appendingPathComponent($0, isDirectory: true)) }
        for (folder, url) in containers {
            for name in VoiceMemoStore.visibleNames(in: url) where Self.isNoteFile(name) {
                let base = String(name.dropLast(Self.fileExtension.count + 1))
                if readNote(base: base, in: url, folder: folder, deleted: false, skipped: &skipped) { count += 1 }
            }
        }
        let trash = directory.appendingPathComponent(Self.deletedFolder, isDirectory: true)
        for name in VoiceMemoStore.visibleNames(in: trash) where Self.isNoteFile(name) {
            let base = String(name.dropLast(Self.fileExtension.count + 1))
            _ = readNote(base: base, in: trash, folder: nil, deleted: true, skipped: &skipped)
        }
        loaded = true
        lastReport = LoadReport(loaded: count, skipped: skipped)
        broadcast()
        return lastReport
    }

    private func readNote(base: String, in container: URL, folder: String?, deleted: Bool, skipped: inout [SkippedFile]) -> Bool {
        let url = container.appendingPathComponent("\(base).\(Self.fileExtension)")
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            let shown = (deleted ? nil : folder).map { "\($0)/" } ?? ""
            skipped.append(SkippedFile(name: "\(shown)\(base).\(Self.fileExtension)", reason: "Not a UTF-8 text file"))
            return false
        }
        let read = NoteFileFormat.read(text)
        let document = NoteMarkdown.parse(read.body)
        var meta = read.meta
        var needsWrite = false
        var keepBody = true
        var id: UUID
        switch read.frontMatter {
        case .unclosed:
            // Fail closed: shown as locked, never rewritten until the owner unlocks and edits it.
            let rel = [deleted ? Self.deletedFolder : folder, url.lastPathComponent].compactMap { $0 }.joined(separator: "/")
            id = Self.stableID(relativePath: rel)
        case .none:
            id = UUID()
            needsWrite = true
        case .closed:
            id = meta.id ?? UUID()
            needsWrite = meta.id == nil
        }
        if notes[id] != nil {
            // A copy made in the Files app: its own note.
            id = UUID()
            needsWrite = read.frontMatter != .unclosed
            keepBody = false
        }
        let stamp = fileDate(url).map(NoteDates.wholeSeconds) ?? stampNow()
        var note = Note(id: id, title: "", preview: "", folder: deleted ? nil : folder, createdAt: meta.created ?? stamp,
                        modifiedAt: meta.modified ?? stamp, pinned: meta.pinned, locked: meta.locked, deletedAt: nil,
                        fileBase: base, attachmentCount: 0, hasChecklist: false)
        if deleted {
            note.deletedAt = meta.deletedAt ?? stampNow()
            if meta.deletedAt == nil, read.frontMatter != .unclosed { needsWrite = true }
            if let f = meta.deletedFrom { deletedFrom[id] = f }
        } else if meta.deletedAt != nil {
            // A deleted note's file put back by hand: it is live again.
            meta.deletedAt = nil
            needsWrite = true
        }
        Self.derive(&note, document)
        notes[id] = note
        documents[id] = document
        if needsWrite {
            if keepBody {
                let m = NoteMeta(id: id, created: note.createdAt, modified: note.modifiedAt, pinned: note.pinned, locked: note.locked,
                                 deletedAt: note.deletedAt, deletedFrom: note.deletedAt == nil ? nil : deletedFrom[id])
                try? Data(NoteFileFormat.write(meta: m, body: read.body).utf8).write(to: url, options: .atomic)
            } else {
                try? write(note)
            }
        }
        return true
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    public func snapshot() -> NotesSnapshot {
        ensureLoaded()
        let live = NotesQueries.sorted(notes.values.filter { $0.deletedAt == nil }, by: .modified)
        let gone = notes.values.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast, $0.id.uuidString) > ($1.deletedAt ?? .distantPast, $1.id.uuidString) }
        var texts: [UUID: String] = [:]
        for n in notes.values where !n.locked { texts[n.id] = documents[n.id]?.searchText ?? "" }
        return NotesSnapshot(notes: live, deleted: gone, folders: folderNames, texts: texts)
    }

    public func note(_ id: UUID) -> Note? {
        ensureLoaded()
        return notes[id]
    }

    /// The note's content (locked notes too: the app shows it only after Face ID).
    public func document(_ id: UUID) -> NoteDocument? {
        ensureLoaded()
        return documents[id]
    }

    public func folders() -> [String] {
        ensureLoaded()
        return folderNames
    }

    public func changes() -> AsyncStream<NotesSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: snapshot())
    }

    /// Global search: live notes; a locked one as "Locked note" with none of its text.
    public func searchItems() -> [SearchItem] {
        NotesSearch.items(snapshot().notes, documents: documents)
    }

    /// The note's file (for "Share as Markdown").
    public func fileURL(_ id: UUID) -> URL? {
        ensureLoaded()
        return notes[id].map(fileURL)
    }

    // MARK: Writing

    @discardableResult
    public func create(_ document: NoteDocument, folder: String?, id: UUID? = nil) throws -> Note {
        ensureLoaded()
        let folder = try existingFolder(folder)
        let id = id ?? UUID()
        guard notes[id] == nil else { throw LifeStoreError.invalid("That note already exists.") }
        let doc = document.normalized()
        let target = folderURL(folder)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let stamp = stampNow()
        var note = Note(id: id, title: "", preview: "", folder: folder, createdAt: stamp, modifiedAt: stamp, pinned: false,
                        locked: false, deletedAt: nil, fileBase: "", attachmentCount: 0, hasChecklist: false)
        Self.derive(&note, doc)
        note.fileBase = VoiceMemoNaming.uniqueBase(Self.baseName(note.title), taken: VoiceMemoStore.bases(in: target))
        documents[id] = doc
        notes[id] = note
        try write(note)
        log(.created, note)
        // The first hour of typing belongs to "created".
        lastEditLogged[id] = now()
        broadcast()
        return note
    }

    /// Saves the editor's content; renames the file when the title changed. Nothing happens if nothing changed.
    @discardableResult
    public func save(_ id: UUID, document: NoteDocument) throws -> Note {
        var n = try live(id)
        let doc = document.normalized()
        guard doc != documents[id] else { return n }
        documents[id] = doc
        Self.derive(&n, doc)
        n.modifiedAt = stampNow()
        try rename(&n)
        notes[id] = n
        try write(n)
        logEdit(n)
        broadcast()
        return n
    }

    /// Adds lines at the end (Siri, Claude).
    @discardableResult
    public func append(_ id: UUID, _ addition: NoteDocument) throws -> Note {
        _ = try live(id)
        var doc = documents[id] ?? NoteDocument()
        doc.append(addition)
        return try save(id, document: doc)
    }

    public func setPinned(_ id: UUID, _ on: Bool) throws {
        var n = try live(id)
        guard n.pinned != on else { return }
        n.pinned = on
        notes[id] = n
        try write(n)
        broadcast()
    }

    /// Locking and unlocking are asked for by the app after Face ID.
    public func setLocked(_ id: UUID, _ on: Bool) throws {
        var n = try live(id)
        guard n.locked != on else { return }
        n.locked = on
        notes[id] = n
        try write(n)
        broadcast()
    }

    public func move(_ id: UUID, toFolder folder: String?) throws {
        var n = try live(id)
        let target = try existingFolder(folder)
        guard target != n.folder else { return }
        let old = fileURL(n)
        let to = folderURL(target)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        n.folder = target
        n.fileBase = VoiceMemoNaming.uniqueBase(n.fileBase, taken: VoiceMemoStore.bases(in: to))
        try write(n)
        if old != fileURL(n) { try? FileManager.default.removeItem(at: old) }
        notes[id] = n
        broadcast()
    }

    // MARK: Attachments

    public func attachmentsDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent(Self.attachmentsFolder, isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// The file of an attachment, only if `name` is a plain file name that stays inside the note's folder.
    public func attachmentURL(_ id: UUID, name: String) -> URL? {
        Self.safeAttachmentURL(directory: directory, id: id, name: name)
    }

    /// `<directory>/_Attachments/<id>/<name>` once `name` passes `NoteMarkdown.safeAttachmentName` and the resolved
    /// path (symlinks followed, `..` folded) is still inside the note's attachments folder; nil otherwise.
    public static func safeAttachmentURL(directory: URL, id: UUID, name: String) -> URL? {
        guard let safe = NoteMarkdown.safeAttachmentName(name) else { return nil }
        let folder = directory.appendingPathComponent(attachmentsFolder, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(URL(fileURLWithPath: safe).lastPathComponent)
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = file.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard resolved.hasPrefix(prefix), !resolved.dropFirst(prefix.count).contains("/") else { return nil }
        return file
    }

    /// Stores a picture or file for the note; returns the name to put in the document (made unique).
    public func addAttachment(to id: UUID, data: Data, name: String) throws -> String {
        let dir = attachmentsDirectory(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let unique = Self.uniqueFileName(name, in: dir)
        try data.write(to: dir.appendingPathComponent(unique), options: .atomic)
        return unique
    }

    /// Copies a file (Files, the share sheet) in as an attachment.
    public func addAttachment(to id: UUID, copying url: URL, name: String? = nil) throws -> String {
        let dir = attachmentsDirectory(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let unique = Self.uniqueFileName(name ?? url.lastPathComponent, in: dir)
        try FileManager.default.copyItem(at: url, to: dir.appendingPathComponent(unique))
        return unique
    }

    /// The name a picture gets in the note's attachments folder (made unique per note), as the editor stores it.
    public static let imageFileName = "Image.jpg"

    /// A picture (already the editor's JPEG) on a line at the end of the note, as the share sheet adds one.
    /// A locked or deleted note takes nothing.
    @discardableResult
    public func appendImage(_ id: UUID, jpeg: Data) throws -> Note {
        let n = try live(id)
        guard !n.locked else { throw LifeStoreError.invalid("That note is locked.") }
        let stored = try addAttachment(to: id, data: jpeg, name: Self.imageFileName)
        do {
            return try append(id, NoteDocument(blocks: [NoteBlock(kind: .image, attachment: stored)]))
        } catch {
            try? FileManager.default.removeItem(at: attachmentsDirectory(id).appendingPathComponent(stored))
            throw error
        }
    }

    /// A file from the share sheet, attached at the end of note `id` (pictures inline, anything else as a file line,
    /// as the editor does), or of a new note titled `newTitle` (the file's name without extension when nil).
    /// A locked or deleted note takes nothing.
    @discardableResult
    public func attachShared(_ url: URL, name: String, to id: UUID?, newTitle: String?) throws -> Note {
        ensureLoaded()
        let fileName = name.isEmpty ? url.lastPathComponent : name
        let isImage = ShareItemKind.classify(typeIdentifiers: [], filename: fileName) == .image
        if let id {
            let n = try live(id)
            guard !n.locked else { throw LifeStoreError.invalid("That note is locked.") }
            let stored = try addAttachment(to: id, copying: url, name: fileName)
            return try append(id, NoteDocument(blocks: [NoteBlock(kind: isImage ? .image : .attachment, attachment: stored)]))
        }
        let newId = UUID()
        let raw = (newTitle ?? (fileName as NSString).deletingPathExtension).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = raw.isEmpty ? "Attachment" : String(raw.prefix(200))
        let stored = try addAttachment(to: newId, copying: url, name: fileName)
        let doc = NoteDocument(blocks: [NoteBlock(kind: .title, runs: [NoteRun(title)]),
                                        NoteBlock(kind: isImage ? .image : .attachment, attachment: stored)])
        do {
            return try create(doc, folder: nil, id: newId)
        } catch {
            try? FileManager.default.removeItem(at: attachmentsDirectory(newId))
            throw error
        }
    }

    /// Removes the attachment files the note no longer shows (called when its editor closes).
    public func pruneAttachments(_ id: UUID) {
        guard let doc = documents[id] else { return }
        let keep = Set(doc.attachments)
        let dir = attachmentsDirectory(id)
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        if ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty { try? fm.removeItem(at: dir) }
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
        guard !Self.isReserved(clean) else { throw LifeStoreError.invalid("That name is reserved.") }
        try Self.move(folderURL(old), to: folderURL(clean))
        folderNames = folderNames.map { $0 == old ? clean : $0 }
        sortFolders()
        for (id, n) in notes where n.folder == old && n.deletedAt == nil { notes[id]?.folder = clean }
        for (id, f) in deletedFrom where f == old { deletedFrom[id] = clean }
        broadcast()
    }

    /// Its notes go to Recently Deleted; the folder itself goes once nothing else is in it.
    public func deleteFolder(_ name: String) throws {
        ensureLoaded()
        guard folderNames.contains(name) else { throw LifeStoreError.notFound }
        for n in notes.values where n.folder == name && n.deletedAt == nil {
            try moveToDeleted(n)
        }
        let url = folderURL(name)
        if VoiceMemoStore.visibleNames(in: url).isEmpty { try? FileManager.default.removeItem(at: url) }
        if !VoiceMemoStore.isDirectory(url) { folderNames.removeAll { $0 == name } }
        broadcast()
    }

    // MARK: Recently Deleted

    public func delete(_ id: UUID) throws {
        let n = try live(id)
        try moveToDeleted(n)
        broadcast()
    }

    private func moveToDeleted(_ n: Note) throws {
        let old = fileURL(n)
        var gone = n
        gone.deletedAt = stampNow()
        gone.folder = nil
        gone.fileBase = n.id.uuidString
        let trash = directory.appendingPathComponent(Self.deletedFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        if let f = n.folder { deletedFrom[n.id] = f } else { deletedFrom[n.id] = nil }
        notes[n.id] = gone
        try write(gone)
        try? FileManager.default.removeItem(at: old)
        log(.deleted, n)
    }

    @discardableResult
    public func restore(_ id: UUID) throws -> Note {
        ensureLoaded()
        guard var n = notes[id], n.deletedAt != nil else { throw LifeStoreError.notFound }
        let fm = FileManager.default
        let old = fileURL(n)
        let folder = deletedFrom[id].flatMap { Self.isReserved($0) ? nil : $0 }
        if let folder, !folderNames.contains(folder) {
            try fm.createDirectory(at: folderURL(folder), withIntermediateDirectories: true)
            folderNames.append(folder)
            sortFolders()
        }
        let to = folderURL(folder)
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        n.folder = folder
        n.deletedAt = nil
        n.fileBase = VoiceMemoNaming.uniqueBase(Self.baseName(n.title), taken: VoiceMemoStore.bases(in: to))
        deletedFrom[id] = nil
        notes[id] = n
        try write(n)
        try? fm.removeItem(at: old)
        broadcast()
        return n
    }

    /// Removes a Recently Deleted note for good, with its attachments.
    public func erase(_ id: UUID) throws {
        ensureLoaded()
        guard let n = notes[id], n.deletedAt != nil else { throw LifeStoreError.notFound }
        try? FileManager.default.removeItem(at: fileURL(n))
        try? FileManager.default.removeItem(at: attachmentsDirectory(id))
        notes[id] = nil
        documents[id] = nil
        deletedFrom[id] = nil
        broadcast()
    }

    public func eraseAllDeleted() {
        for n in snapshot().deleted { try? erase(n.id) }
    }

    /// Erases what has been in Recently Deleted for `days` days or more (0 = keep until erased by hand).
    @discardableResult
    public func purgeExpired(after days: Int) -> Int {
        guard days > 0 else { return 0 }
        let limit = now().addingTimeInterval(-Double(days) * 86_400)
        var count = 0
        for n in snapshot().deleted where (n.deletedAt ?? .distantFuture) <= limit {
            if (try? erase(n.id)) != nil { count += 1 }
        }
        return count
    }

    // MARK: Claude's inbox

    /// Applies what Claude created or appended; returns the ids to acknowledge (all of them: one that cannot be
    /// applied as asked is still applied somehow, never retried forever). A note that is locked, deleted or gone gets
    /// a new note with the text instead: nothing from outside ever changes a locked note.
    @discardableResult
    public func applyInbox(_ ops: [NotesInboxOp]) -> [String] {
        ensureLoaded()
        var done: [String] = []
        for op in ops {
            defer { done.append(op.id) }
            let text = String((op.text ?? "").prefix(50_000))
            switch op.op {
            case "create":
                _ = try? createFromOutside(title: op.title, text: text, folder: op.folder)
            case "append":
                if let n = target(of: op), n.deletedAt == nil, !n.locked {
                    _ = try? append(n.id, NoteMarkdown.parse(text))
                } else {
                    _ = try? createFromOutside(title: op.title, text: text, folder: nil)
                }
            default:
                continue
            }
        }
        return done
    }

    /// Fetches Claude's waiting notes from the nowfrog Worker, applies them, acknowledges them. Returns how many.
    @discardableResult
    public func pullInbox(_ api: APIClient) async throws -> Int {
        struct Ack: Encodable { let ids: [String] }
        struct Answer: Decodable {}
        let inbox: NotesInbox = try await api.get("notes/inbox")
        guard !inbox.ops.isEmpty else { return 0 }
        let done = applyInbox(inbox.ops)
        let _: Answer = try await api.send("POST", "notes/inbox/ack", body: Ack(ids: done))
        return done.count
    }

    /// A new note left empty when its editor closed: gone without a trace (no Recently Deleted, no activity).
    @discardableResult
    public func discardIfEmpty(_ id: UUID) -> Bool {
        ensureLoaded()
        guard let n = notes[id], n.deletedAt == nil, documents[id]?.isEmpty ?? true else { return false }
        try? FileManager.default.removeItem(at: fileURL(n))
        try? FileManager.default.removeItem(at: attachmentsDirectory(id))
        notes[id] = nil
        documents[id] = nil
        broadcast()
        return true
    }

    /// A note Claude's commands point at: by id (the front matter's), else by its path relative to Documents/Notes
    /// ("Folder/Title.md"). Recently Deleted notes are not found.
    public func find(noteId: String?, path: String?) -> Note? {
        ensureLoaded()
        if let raw = noteId, let id = UUID(uuidString: raw), let n = notes[id], n.deletedAt == nil { return n }
        guard let path, path.lowercased().hasSuffix(".\(Self.fileExtension)") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let base = String(parts.last!.dropLast(Self.fileExtension.count + 1))
        let folder = parts.count == 2 ? parts[0] : nil
        return notes.values.first { $0.deletedAt == nil && $0.folder == folder && $0.fileBase == base }
    }

    /// The note an append points at: its id, else its file.
    private func target(of op: NotesInboxOp) -> Note? {
        if let raw = op.noteId, let id = UUID(uuidString: raw) { return notes[id] }
        guard let path = op.path, path.lowercased().hasSuffix(".\(Self.fileExtension)") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let base = String(parts.last!.dropLast(Self.fileExtension.count + 1))
        let folder = parts.count == 2 ? parts[0] : nil
        return notes.values.first { $0.deletedAt == nil && $0.folder == folder && $0.fileBase == base }
    }

    /// A note made by Siri or Claude: the title line, then the text (Markdown). A folder that does not exist is made.
    @discardableResult
    public func createFromOutside(title: String?, text: String, folder: String?) throws -> Note {
        ensureLoaded()
        var target: String?
        if let raw = folder?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let clean = VoiceMemoNaming.sanitize(raw)
            if let existing = folderNames.first(where: { $0.lowercased() == clean.lowercased() }) {
                target = existing
            } else if !Self.isReserved(clean) {
                target = try? createFolder(clean)
            }
        }
        var doc = NoteDocument()
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { doc.blocks.append(NoteBlock(kind: .title, runs: [NoteRun(String(t.prefix(200)))])) }
        doc.append(NoteMarkdown.parse(text))
        if doc.isEmpty { doc = NoteDocument(blocks: [NoteBlock(kind: .title, runs: [NoteRun("Note")])]) }
        return try create(doc, folder: target)
    }

    // MARK: Settings

    public func settings() -> NotesSettings {
        if let cachedSettings { return cachedSettings }
        let read = (try? JSONFileStore(directory: directory).read(NotesSettings.self, name: Self.settingsName)) ?? nil
        let s = read ?? NotesSettings()
        cachedSettings = s
        return s
    }

    public func saveSettings(_ s: NotesSettings) throws {
        try JSONFileStore(directory: directory).write(s, name: Self.settingsName)
        cachedSettings = s
    }

    // MARK: Helpers

    private func stampNow() -> Date { NoteDates.wholeSeconds(now()) }

    private func live(_ id: UUID) throws -> Note {
        ensureLoaded()
        guard let n = notes[id], n.deletedAt == nil else { throw LifeStoreError.notFound }
        return n
    }

    private func existingFolder(_ folder: String?) throws -> String? {
        guard let folder, !folder.isEmpty else { return nil }
        guard folderNames.contains(folder) else { throw LifeStoreError.invalid("That folder no longer exists.") }
        return folder
    }

    private func folderName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LifeStoreError.invalid("Enter a folder name.") }
        let clean = VoiceMemoNaming.sanitize(trimmed)
        guard !Self.isReserved(clean) else { throw LifeStoreError.invalid("That name is reserved.") }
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

    private func fileURL(_ n: Note) -> URL {
        let dir = n.deletedAt != nil ? directory.appendingPathComponent(Self.deletedFolder, isDirectory: true) : folderURL(n.folder)
        return dir.appendingPathComponent("\(n.fileBase).\(Self.fileExtension)")
    }

    /// The note's attachments folder as seen from its file.
    private func attachmentsPath(_ n: Note) -> String {
        let up = (n.deletedAt != nil || n.folder != nil) ? "../" : ""
        return up + Self.attachmentsFolder + "/" + n.id.uuidString
    }

    private func write(_ n: Note) throws {
        let meta = NoteMeta(id: n.id, created: n.createdAt, modified: n.modifiedAt, pinned: n.pinned, locked: n.locked,
                            deletedAt: n.deletedAt, deletedFrom: n.deletedAt == nil ? nil : deletedFrom[n.id])
        let body = NoteMarkdown.render(documents[n.id] ?? NoteDocument(), attachmentsPath: attachmentsPath(n))
        let url = fileURL(n)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(NoteFileFormat.write(meta: meta, body: body).utf8).write(to: url, options: .atomic)
    }

    /// Moves the file to the name its title asks for (unique in its folder).
    private func rename(_ n: inout Note) throws {
        let dir = folderURL(n.folder)
        var taken = VoiceMemoStore.bases(in: dir)
        taken.remove(n.fileBase.lowercased())
        let wanted = VoiceMemoNaming.uniqueBase(Self.baseName(n.title), taken: taken)
        guard wanted != n.fileBase else { return }
        let old = fileURL(n)
        n.fileBase = wanted
        let new = fileURL(n)
        if FileManager.default.fileExists(atPath: old.path) { try Self.move(old, to: new) }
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

    static func derive(_ n: inout Note, _ doc: NoteDocument) {
        n.title = doc.title
        n.preview = doc.preview
        n.attachmentCount = doc.attachments.count
        n.hasChecklist = doc.hasChecklist
    }

    static func baseName(_ title: String) -> String {
        title.isEmpty ? Note.untitled : VoiceMemoNaming.sanitize(title)
    }

    static func isReserved(_ name: String) -> Bool {
        name.lowercased() == attachmentsFolder.lowercased()
    }

    static func isNoteFile(_ name: String) -> Bool {
        !name.hasPrefix(".") && name.lowercased().hasSuffix(".\(fileExtension)") && name.count > fileExtension.count + 1
    }

    /// A unique, safe file name in `dir` ("photo.jpg", "photo 2.jpg").
    static func uniqueFileName(_ name: String, in dir: URL) -> String {
        // Only the last component of whatever was given, with a plain extension: never a path.
        let flat = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let url = URL(fileURLWithPath: flat.isEmpty ? "Attachment" : flat)
        let ext = String(url.pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(10))
        let raw = url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let stem = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).isEmpty
            ? "Attachment" : VoiceMemoNaming.sanitize(raw)
        let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).map { $0.lowercased() })
        func make(_ s: String) -> String { ext.isEmpty ? s : "\(s).\(ext)" }
        var candidate = make(stem)
        var n = 2
        while existing.contains(candidate.lowercased()) {
            candidate = make("\(stem) \(n)")
            n += 1
        }
        return NoteMarkdown.safeAttachmentName(candidate) ?? "Attachment \(UUID().uuidString.prefix(8))"
    }

    /// An id for a file that cannot carry one (front matter that never closes), the same at every launch.
    static func stableID(relativePath: String) -> UUID {
        var bytes = SHA256.digest(Data(("nowfrog-note|" + relativePath).utf8))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private func logEdit(_ n: Note) {
        let t = now()
        if let last = lastEditLogged[n.id], t.timeIntervalSince(last) < Self.editLogInterval { return }
        lastEditLogged[n.id] = t
        log(.edited, n)
    }

    private func log(_ kind: ActivityKind, _ n: Note) {
        try? activity.append(ActivityEvent(section: .notes, kind: kind, itemId: n.id.uuidString, title: n.publicTitle,
                                           at: now(), value: nil))
    }

    private func broadcast() {
        listeners.send(snapshot())
    }
}
