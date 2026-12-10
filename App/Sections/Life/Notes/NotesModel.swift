import SwiftUI
import LocalAuthentication
import CoreSpotlight
import NowfrogCore

/// Notes as the screens see them (Documents/Notes), the Face ID unlock of locked notes, and Claude's inbox.
@MainActor @Observable
final class NotesModel {
    private(set) var snapshot = NotesSnapshot()
    private(set) var settings = NotesSettings()
    /// Locked notes open without asking again until the app leaves the foreground (as in Apple Notes).
    var lockedNotesOpen = false
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    @ObservationIgnored let store: NotesStore
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private var started = false
    /// The nowfrog Worker (Claude's inbox), set by AppEnvironment.
    @ObservationIgnored var api: @MainActor () async -> APIClient? = { nil }
    @ObservationIgnored private var pulling = false

    /// Documents/Notes.
    let directory: URL

    init(directory: URL, search: SearchIndex) {
        self.directory = directory
        store = NotesStore(directory: directory)
        self.search = search
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let search = self.search
        Task { [weak self] in
            let s = await store.settings()
            self?.settings = s
            await store.load()
            await store.purgeExpired(after: s.keepDeletedDays)
            for await snap in await store.changes() {
                guard let self else { return }
                self.snapshot = snap
                await search.replace(section: .notes, items: await store.searchItems())
            }
        }
        Task { await pullInbox() }
    }

    /// What Claude created or appended since the last time (the Worker keeps it until acknowledged).
    func pullInbox() async {
        guard !pulling, let api = await api() else { return }
        pulling = true
        defer { pulling = false }
        _ = try? await store.pullInbox(api)
    }

    // MARK: Reading

    func note(_ id: UUID) -> Note? { snapshot.note(id) }

    func document(_ id: UUID) async -> NoteDocument? { await store.document(id) }

    func attachmentsDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent(NotesStore.attachmentsFolder, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// nil unless `name` is a plain file name that resolves inside the note's attachments folder.
    func attachmentURL(_ id: UUID, _ name: String) -> URL? {
        NotesStore.safeAttachmentURL(directory: directory, id: id, name: name)
    }

    /// The note's Markdown file as it is in Files.
    func fileURL(_ id: UUID) async -> URL? { await store.fileURL(id) }

    // MARK: Locking

    /// Face ID (or the passcode) for locked notes; true when they may be shown.
    func unlockLockedNotes(reason: String = "Unlock your locked notes.") async -> Bool {
        if lockedNotesOpen { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            errorMessage = "Set a passcode in Settings to lock notes."
            return false
        }
        do {
            lockedNotesOpen = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            lockedNotesOpen = false
        }
        return lockedNotesOpen
    }

    /// Locking asks for Face ID too, so the lock means something on a phone without a passcode.
    func setLocked(_ n: Note, _ on: Bool) async {
        guard await unlockLockedNotes(reason: on ? "Lock this note." : "Remove the lock from this note.") else { return }
        run { try await $0.setLocked(n.id, on) }
        // Out of Spotlight at once (the hourly refresh never indexes it again while it is locked).
        if on { try? await CSSearchableIndex.default().deleteAppEntities(identifiedBy: [n.id], ofType: NoteEntity.self) }
    }

    /// Leaving the app closes locked notes again.
    func relock() { lockedNotesOpen = false }

    // MARK: Writing

    /// Saves the editor's text: a new note is created on its first character, an emptied new note is never written.
    @discardableResult
    func save(_ id: UUID, document: NoteDocument, folder: String?) async -> Note? {
        do {
            if await store.note(id) == nil {
                guard !document.isEmpty else { return nil }
                return try await store.create(document, folder: folder, id: id)
            }
            return try await store.save(id, document: document)
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return nil
        }
    }

    /// The editor closed: an empty note goes away (Apple Notes does the same), unused attachments are removed.
    func editorClosed(_ id: UUID) async {
        guard let doc = await store.document(id) else {
            // Never written: whatever was attached meanwhile goes too.
            try? FileManager.default.removeItem(at: attachmentsDirectory(id))
            return
        }
        if doc.isEmpty {
            await store.discardIfEmpty(id)
        } else {
            await store.pruneAttachments(id)
        }
    }

    func addAttachment(_ id: UUID, data: Data, name: String) async -> String? {
        do { return try await store.addAttachment(to: id, data: data, name: name) } catch {
            errorMessage = AppEnvironment.describe(error)
            return nil
        }
    }

    func addAttachment(_ id: UUID, copying url: URL) async -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { return try await store.addAttachment(to: id, copying: url, name: url.lastPathComponent) } catch {
            errorMessage = AppEnvironment.describe(error)
            return nil
        }
    }

    func setPinned(_ n: Note, _ on: Bool) { run { try await $0.setPinned(n.id, on) } }
    func move(_ n: Note, to folder: String?) { run { try await $0.move(n.id, toFolder: folder) } }
    func delete(_ n: Note) { run { try await $0.delete(n.id) } }
    func restore(_ n: Note) { run { _ = try await $0.restore(n.id) } }
    func erase(_ n: Note) { run { try await $0.erase(n.id) } }
    func eraseAllDeleted() { run { await $0.eraseAllDeleted() } }

    func createFolder(_ name: String) { run { _ = try await $0.createFolder(name) } }
    func renameFolder(_ old: String, to name: String) { run { try await $0.renameFolder(old, to: name) } }
    func deleteFolder(_ name: String) { run { try await $0.deleteFolder(name) } }

    /// Siri and Shortcuts: a new note from plain text or Markdown.
    func create(title: String?, text: String, folder: String?) async throws -> Note {
        try await store.createFromOutside(title: title, text: text, folder: folder)
    }

    func append(_ id: UUID, text: String) async throws -> Note {
        guard let n = await store.note(id), n.deletedAt == nil else { throw LifeStoreError.notFound }
        guard !n.locked else { throw LifeStoreError.invalid("That note is locked.") }
        return try await store.append(id, NoteMarkdown.parse(text))
    }

    func update(_ change: (inout NotesSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        settings = s
        let store = self.store
        Task { try? await store.saveSettings(s) }
    }

    private func run(_ work: @escaping @Sendable (NotesStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do { try await work(store) } catch {
                self?.errorMessage = AppEnvironment.describe(error)
            }
        }
    }
}
