import SwiftUI
import NowfrogCore

/// A note to open: an existing one, or a new one for a folder.
struct NoteOpen: Hashable, Identifiable {
    let id: UUID
    var folder: String?
    var isNew = false
}

/// Notes (Apple Notes' way): folders with counts, All Notes and Recently Deleted; each opens its list.
struct NotesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var scope: NotesScope?
    @State private var open: NoteOpen?
    @State private var showNewFolder = false
    @State private var folderText = ""
    @State private var renamingFolder: String?
    @State private var showRenameFolder = false
    @State private var deletingFolder: String?
    @State private var showDeleteFolder = false
    @State private var query = ""

    var body: some View {
        let model = env.notes
        let counts = NotesQueries.counts(model.snapshot)
        List {
            PageSearchSection(grouped: true)
            if query.isEmpty {
                Section {
                    folderRow(.all, "All Notes", "tray.full", counts.all)
                    folderRow(.unfiled, "Notes", "folder", counts.unfiled)
                    ForEach(model.snapshot.folders, id: \.self) { f in
                        folderRow(.folder(f), f, "folder", counts.folders[f] ?? 0)
                            .contextMenu {
                                Button { renamingFolder = f; folderText = f; showRenameFolder = true } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { deletingFolder = f; showDeleteFolder = true } label: { Label("Delete Folder", systemImage: "trash") }
                            }
                            .swipeActions {
                                Button(role: .destructive) { deletingFolder = f; showDeleteFolder = true } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                    if counts.deleted > 0 {
                        folderRow(.deleted, "Recently Deleted", "trash", counts.deleted)
                    }
                }
            } else {
                NotesSearchResults(query: query, open: $open)
            }
        }
        .listStyle(.insetGrouped)
        .contentSearchable(text: $query, prompt: "Search all notes")
        .navigationTitle("Folders")
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { folderText = ""; showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                    .accessibilityLabel("New Folder")
                Spacer()
                Button { open = NoteOpen(id: UUID(), folder: nil, isNew: true) } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New Note")
            }
        }
        .navigationDestination(item: $scope) { s in NotesListView(scope: s) }
        .navigationDestination(item: $open) { o in NoteEditorView(noteID: o.id, folder: o.folder, isNew: o.isNew) }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $folderText)
            Button("Create") { model.createFolder(folderText) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Folder", isPresented: $showRenameFolder) {
            TextField("Name", text: $folderText)
            Button("Save") { if let old = renamingFolder { model.renameFolder(old, to: folderText) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete Folder?", isPresented: $showDeleteFolder, presenting: deletingFolder) { f in
            Button("Delete", role: .destructive) { model.deleteFolder(f) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its notes move to Recently Deleted.")
        }
        .alert("Notes", isPresented: Binding(get: { model.hasError }, set: { model.hasError = $0 })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func folderRow(_ s: NotesScope, _ title: String, _ symbol: String, _ count: Int) -> some View {
        Button { scope = s } label: {
            HStack {
                Label(title, systemImage: symbol)
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(count)").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Search across every folder (titles and text; locked notes by title only).
private struct NotesSearchResults: View {
    let query: String
    @Binding var open: NoteOpen?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let snap = env.notes.snapshot
        let hits = NotesQueries.sorted(NotesQueries.search(snap.notes, texts: snap.texts, query: query), by: .modified)
        if hits.isEmpty {
            Text("No Results").foregroundStyle(.secondary)
        }
        ForEach(hits) { n in
            Button { open = NoteOpen(id: n.id) } label: { NoteRow(note: n, showFolder: true) }
                .buttonStyle(.plain)
        }
    }
}

/// The notes of a folder (or all of them, or Recently Deleted): pinned first, then by date, with sort options.
struct NotesListView: View {
    let scope: NotesScope
    @Environment(AppEnvironment.self) private var env
    @State private var open: NoteOpen?
    @State private var query = ""
    @State private var moving: Note?
    @State private var showEraseAll = false

    private var folder: String? {
        if case .folder(let f) = scope { return f }
        return nil
    }

    private var title: String {
        switch scope {
        case .all: return "All Notes"
        case .unfiled: return "Notes"
        case .folder(let f): return f
        case .deleted: return "Recently Deleted"
        }
    }

    var body: some View {
        let model = env.notes
        let snap = model.snapshot
        let inScope = NotesQueries.notes(in: scope, snap)
        let shown = NotesQueries.search(inScope, texts: snap.texts, query: query)
        List {
            PageSearchSection(grouped: true)
            if scope == .deleted {
                Section {
                    ForEach(shown) { n in deletedRow(n) }
                } footer: {
                    Text("Notes are erased \(model.settings.keepDeletedDays) days after they were deleted.")
                }
            } else {
                let groups = NotesQueries.groups(shown, sort: model.settings.sort, groupByDate: model.settings.groupByDate,
                                                 now: Date(), calendar: .autoupdatingCurrent)
                ForEach(groups) { g in
                    Section(g.title) {
                        ForEach(g.notes) { n in row(n) }
                    }
                }
            }
            if inScope.isEmpty {
                ContentUnavailableView(scope == .deleted ? "No Deleted Notes" : "No Notes", systemImage: "note.text")
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(.basedOnSize)
        .contentSearchable(text: $query, prompt: "Search")
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu }
            if scope != .deleted {
                ToolbarItemGroup(placement: .bottomBar) {
                    Spacer()
                    Text(inScope.count == 1 ? "1 Note" : "\(inScope.count) Notes").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { open = NoteOpen(id: UUID(), folder: folder, isNew: true) } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New Note")
                }
            }
        }
        .navigationDestination(item: $open) { o in NoteEditorView(noteID: o.id, folder: o.folder, isNew: o.isNew) }
        .sheet(item: $moving) { n in NoteMoveSheet(note: n) }
        .alert("Erase All?", isPresented: $showEraseAll) {
            Button("Erase All", role: .destructive) { model.eraseAllDeleted() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("These notes and their attachments are erased for good.")
        }
    }

    private var menu: some View {
        let model = env.notes
        return Menu {
            if scope == .deleted {
                if !model.snapshot.deleted.isEmpty {
                    Button(role: .destructive) { showEraseAll = true } label: { Label("Erase All", systemImage: "trash.slash") }
                }
            } else {
                Picker("Sort By", selection: Binding(get: { model.settings.sort }, set: { v in model.update { $0.sort = v } })) {
                    ForEach(NotesSort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                Toggle("Group by Date", isOn: Binding(get: { model.settings.groupByDate }, set: { v in model.update { $0.groupByDate = v } }))
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private func row(_ n: Note) -> some View {
        let model = env.notes
        return Button { open = NoteOpen(id: n.id) } label: { NoteRow(note: n, showFolder: scope == .all) }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading) {
                Button { model.setPinned(n, !n.pinned) } label: { Label(n.pinned ? "Unpin" : "Pin", systemImage: n.pinned ? "pin.slash" : "pin") }
                    .tint(.orange)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { model.delete(n) } label: { Label("Delete", systemImage: "trash") }
                Button { moving = n } label: { Label("Move", systemImage: "folder") }.tint(.indigo)
                Button { Task { await model.setLocked(n, !n.locked) } } label: {
                    Label(n.locked ? "Unlock" : "Lock", systemImage: n.locked ? "lock.open" : "lock")
                }
                .tint(.gray)
            }
            .contextMenu {
                Button { model.setPinned(n, !n.pinned) } label: { Label(n.pinned ? "Unpin Note" : "Pin Note", systemImage: "pin") }
                Button { Task { await model.setLocked(n, !n.locked) } } label: {
                    Label(n.locked ? "Remove Lock" : "Lock Note", systemImage: "lock")
                }
                Button { moving = n } label: { Label("Move Note", systemImage: "folder") }
                Button(role: .destructive) { model.delete(n) } label: { Label("Delete", systemImage: "trash") }
            }
    }

    private func deletedRow(_ n: Note) -> some View {
        let model = env.notes
        return NoteRow(note: n, showFolder: false)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { model.erase(n) } label: { Label("Erase", systemImage: "trash.slash") }
                Button { model.restore(n) } label: { Label("Recover", systemImage: "arrow.uturn.backward") }.tint(.blue)
            }
            .contextMenu {
                Button { model.restore(n) } label: { Label("Recover", systemImage: "arrow.uturn.backward") }
                Button(role: .destructive) { model.erase(n) } label: { Label("Erase Now", systemImage: "trash.slash") }
            }
    }
}

/// Title, then date and first line; a locked note shows "Locked" instead of its text.
struct NoteRow: View {
    let note: Note
    var showFolder = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if note.pinned && note.deletedAt == nil {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange)
                }
                Text(note.displayTitle).font(.headline).lineLimit(1)
                if note.locked {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                Text(Self.date(note.modifiedAt)).foregroundStyle(.primary.opacity(0.8))
                Text(note.locked ? "Locked" : (note.preview.isEmpty ? (note.attachmentCount > 0 ? "\(note.attachmentCount) attachment\(note.attachmentCount == 1 ? "" : "s")" : "No additional text") : note.preview))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.subheadline)
            if showFolder {
                Label(note.folder ?? "Notes", systemImage: "folder").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }

    static func date(_ d: Date) -> String {
        let cal = Calendar.autoupdatingCurrent
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(date: .numeric, time: .omitted)
    }
}

/// Today: pinned notes and the latest edited (a locked note shows only "Locked note").
struct TodayNotesCard: View {
    let rows: [NotesToday.Row]
    let count: Int

    var body: some View {
        TodayCardFrame(card: .notes, summary: count == 1 ? "1 note" : "\(count) notes") {
            VStack(spacing: 8) {
                ForEach(rows) { r in
                    ItemLink(route: r.route) {
                        TodayRow(title: (r.pinned ? "📌 " : "") + r.title,
                                 detail: r.preview.isEmpty ? TodayFormat.day(r.modifiedAt, now: Date()) : r.preview,
                                 trailing: r.locked ? "🔒" : TodayFormat.time(r.modifiedAt))
                    }
                }
            }
        }
    }
}
