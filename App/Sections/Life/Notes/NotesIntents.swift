import AppIntents
import CoreSpotlight
import Foundation
import NowfrogCore

// Siri, Shortcuts and Spotlight see notes that are not locked: a locked note is never offered, read, searched or
// appended to from here. "Create Note" and "Append to Note" have no Siri phrase of their own (the app's ten App
// Shortcuts are taken): Siri and Apple Intelligence still run them by name, and they are in the Shortcuts app.

struct NoteEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Note", numericFormat: "\(placeholder: .int) notes")
    }
    static var defaultQuery: NoteEntityQuery { NoteEntityQuery() }

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Folder") var folder: String
    let preview: String

    init(_ note: Note) {
        id = note.id
        preview = note.preview
        title = note.displayTitle
        folder = note.folder ?? "Notes"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: preview.isEmpty ? intentText(folder) : intentText(preview),
                              image: .init(systemName: "note.text"))
    }
}

struct NoteEntityQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    /// Live notes, never the locked ones.
    @MainActor private func open() async -> [Note] {
        await env.readyForIntents()
        return await env.notes.store.snapshot().notes.filter { !$0.locked }
    }

    func entities(for identifiers: [NoteEntity.ID]) async throws -> [NoteEntity] {
        let all = await open()
        return identifiers.compactMap { id in all.first { $0.id == id }.map(NoteEntity.init) }
    }

    func entities(matching string: String) async throws -> [NoteEntity] {
        let notes = await open()
        return AssistantMatch.rank(string, notes, name: \.displayTitle).prefix(20).map(NoteEntity.init)
    }

    /// Pinned first, then the most recently edited.
    func suggestedEntities() async throws -> [NoteEntity] {
        let notes = await open()
        let pinned = notes.filter(\.pinned)
        let rest = notes.filter { !$0.pinned }
        return (pinned + rest).prefix(30).map(NoteEntity.init)
    }
}

/// "Create a note in nowfrog": a title and text (lists, checklists and other Markdown are understood).
struct CreateNoteIntent: AppIntent {
    static var title: LocalizedStringResource { "Create Note" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Creates a note in nowfrog's Notes.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Title", requestValueDialog: "What's the note called?")
    var noteTitle: String

    @Parameter(title: "Text")
    var text: String?

    @Parameter(title: "Folder")
    var folder: String?

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary {
        Summary("Create the note \(\.$noteTitle)") {
            \.$text
            \.$folder
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<NoteEntity> {
        let title = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !(text ?? "").isEmpty else { throw NowfrogIntentError("Say what the note should say.") }
        await env.readyForIntents()
        let note = try await env.notes.create(title: title, text: text ?? "", folder: folder)
        return .result(value: NoteEntity(note), dialog: "Created the note “\(note.displayTitle)”.")
    }
}

/// "Add to a note in nowfrog": text at the end of a note (not a locked one).
struct AppendToNoteIntent: AppIntent {
    static var title: LocalizedStringResource { "Append to Note" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Adds text at the end of one of your notes in nowfrog.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Note")
    var note: NoteEntity

    @Parameter(title: "Text", requestValueDialog: "What should I add?")
    var text: String

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to \(\.$note)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw NowfrogIntentError("Say what to add.") }
        await env.readyForIntents()
        do {
            let n = try await env.notes.append(note.id, text: clean)
            return .result(dialog: "Added to “\(n.displayTitle)”.")
        } catch {
            throw NowfrogIntentError("Couldn't add to that note: \(AppEnvironment.describe(error))")
        }
    }
}

/// Opening a note from Spotlight or Shortcuts.
struct OpenNoteIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Note" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Note") var target: NoteEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentRouter.shared.open(.note(target.id))
        return .result()
    }
}

@MainActor
enum NotesSpotlight {
    /// Unlocked notes (title, folder, first line) in Spotlight; locked ones are never indexed.
    static func refresh(_ env: AppEnvironment) async {
        let notes = await env.notes.store.snapshot().notes.filter { !$0.locked }.map(NoteEntity.init)
        let index = CSSearchableIndex.default()
        try? await index.deleteAppEntities(ofType: NoteEntity.self)
        try? await index.indexAppEntities(notes)
    }
}
