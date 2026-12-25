import SwiftUI
import NowfrogCore

/// Where the list looks: everything, favourites, one folder, or Recently Deleted.
enum VoiceMemoListScope: Hashable {
    case all, favorites, deleted
    case folder(String)
}

/// Voice Memos: recordings newest first, searchable by title and transcript, filed in folders; the red button records.
struct VoiceMemosView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var scope: VoiceMemoListScope = .all
    @State private var query = ""
    @State private var open: UUID?
    @State private var renaming: VoiceMemo?
    @State private var renameText = ""
    @State private var showRename = false
    @State private var showNewFolder = false
    @State private var folderText = ""
    @State private var renamingFolder: String?
    @State private var showRenameFolder = false
    @State private var deletingFolder: String?
    @State private var showDeleteFolder = false
    @State private var showEraseAll = false
    @State private var showSettings = false

    var body: some View {
        @Bindable var model = env.voiceMemos
        List {
            PageSearchSection()
            // The scope strip is the list's first row, not a top inset: an inset sits between the large title and
            // the list, so the bar grew and shrank under it while scrolling and the rows jumped (see SectionPagePicker).
            scopeBar
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if scope == .deleted {
                deletedRows
            } else {
                ForEach(visible) { memo in memoRow(memo) }
            }
            // The empty message is a row under the strip, not an overlay: an overlay is centred on the whole list,
            // which grows and shrinks as the large title collapses, so the message slid up and down while scrolling.
            if isEmpty {
                emptyState
                    .padding(.top, 60)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .allowsHitTesting(false)
            }
        }
        .listStyle(.plain)
        // An empty list stays put like Apple's Voice Memos: it only bounces once the rows outgrow the screen.
        .scrollBounceBehavior(.basedOnSize)
        .pagedSearchable($query, prompt: "Titles and transcripts")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if scope != .deleted { recordButton }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { folderText = ""; showNewFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    if case .folder(let f) = scope {
                        Button { startRenameFolder(f) } label: { Label("Rename Folder", systemImage: "pencil") }
                        Button(role: .destructive) { deletingFolder = f; showDeleteFolder = true } label: {
                            Label("Delete Folder", systemImage: "trash")
                        }
                    }
                    if scope == .deleted && !model.snapshot.deleted.isEmpty {
                        Button { model.restoreAllDeleted() } label: { Label("Recover All", systemImage: "arrow.uturn.backward") }
                        Button(role: .destructive) { showEraseAll = true } label: { Label("Erase All", systemImage: "trash.slash") }
                    }
                    Divider()
                    Button { showSettings = true } label: { Label("Voice Memos Settings", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .navigationDestination(item: $open) { id in
            VoiceMemoDetailView(memoID: id)
        }
        .sheet(isPresented: $showSettings) { VoiceMemoSettingsView() }
        .alert("Rename", isPresented: $showRename) {
            TextField("Title", text: $renameText)
            Button("Save") { if let m = renaming { model.rename(m, to: renameText) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $folderText)
            Button("Create") { model.createFolder(folderText) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Folder", isPresented: $showRenameFolder) {
            TextField("Name", text: $folderText)
            Button("Save") {
                if let old = renamingFolder {
                    model.renameFolder(old, to: folderText)
                    scope = .folder(VoiceMemoNaming.sanitize(folderText))
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(deleteFolderTitle, isPresented: $showDeleteFolder, titleVisibility: .visible) {
            Button("Delete Folder", role: .destructive) {
                if let f = deletingFolder { model.deleteFolder(f) }
                scope = .all
            }
        } message: {
            Text("Its recordings move to Recently Deleted.")
        }
        .confirmationDialog("Erase every recently deleted recording?", isPresented: $showEraseAll, titleVisibility: .visible) {
            Button("Erase All", role: .destructive) { model.eraseAllDeleted() }
        } message: {
            Text("This can't be undone.")
        }
        .alert("Voice Memos", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: model.snapshot.folders) { _, folders in
            if case .folder(let f) = scope, !folders.contains(f) { scope = .all }
        }
    }

    /// Kept out of `body`: inline, this interpolation makes Xcode 26 give up type-checking the modifier chain.
    private var deleteFolderTitle: LocalizedStringKey {
        let name = deletingFolder ?? ""
        return "Delete “\(name)”?"
    }

    private var title: String {
        switch scope {
        case .all: return "Voice Memos"
        case .favorites: return "Favourites"
        case .deleted: return "Recently Deleted"
        case .folder(let f): return f
        }
    }

    private var visible: [VoiceMemo] {
        let model = env.voiceMemos
        let coreScope: VoiceMemoQuery.Scope
        switch scope {
        case .all, .deleted: coreScope = .all
        case .favorites: coreScope = .favorites
        case .folder(let f): coreScope = .folder(f)
        }
        return VoiceMemoQuery.filter(model.snapshot.memos, scope: coreScope, text: query, transcripts: model.snapshot.transcripts)
    }

    @ViewBuilder private var deletedRows: some View {
        let model = env.voiceMemos
        let days = model.settings.keepDeletedDays
        ForEach(model.snapshot.deleted) { memo in
            VStack(alignment: .leading, spacing: 3) {
                Text(memo.title).font(.headline).lineLimit(1)
                HStack {
                    Text(memo.recordedAt.formatted(date: .abbreviated, time: .omitted))
                    Spacer()
                    if days > 0, let at = memo.deletedAt {
                        let left = max(0, days - (Calendar.autoupdatingCurrent.dateComponents([.day], from: at, to: Date()).day ?? 0))
                        Text(left == 1 ? "1 day left" : "\(left) days left")
                    }
                    Text(VoiceMemoFormat.duration(memo.duration)).monospacedDigit()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { model.erase(memo) } label: { Label("Erase", systemImage: "trash.slash") }
            }
            .swipeActions(edge: .leading) {
                Button { model.restore(memo) } label: { Label("Recover", systemImage: "arrow.uturn.backward") }
                    .tint(.blue)
            }
            .contextMenu {
                Button { model.restore(memo) } label: { Label("Recover", systemImage: "arrow.uturn.backward") }
                Button(role: .destructive) { model.erase(memo) } label: { Label("Erase Now", systemImage: "trash.slash") }
            }
        }
    }

    // Split out of `body`: the whole list in one expression made the type checker time out on Xcode 26.
    @ViewBuilder
    private func memoRow(_ memo: VoiceMemo) -> some View {
        let favorite = memo.favorite
        let favoriteTitle = favorite ? "Unfavourite" : "Favourite"
        let favoriteIcon = favorite ? "star.slash" : "star"
        Button {
            open = memo.id
        } label: {
            VoiceMemoRow(memo: memo, showFolder: scope == .all,
                         transcribing: env.voiceMemos.transcribing.contains(memo.id))
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { env.voiceMemos.delete(memo) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { env.voiceMemos.setFavorite(memo, !favorite) } label: {
                Label(favoriteTitle, systemImage: favoriteIcon)
            }
            .tint(.yellow)
        }
        .contextMenu { VoiceMemoActions(memo: memo, rename: { startRename(memo) }) }
    }

    private var isEmpty: Bool {
        scope == .deleted ? env.voiceMemos.snapshot.deleted.isEmpty : visible.isEmpty
    }

    @ViewBuilder private var emptyState: some View {
        let model = env.voiceMemos
        if scope == .deleted && model.snapshot.deleted.isEmpty {
            ContentUnavailableView("No Recently Deleted", systemImage: "trash",
                                   description: Text(model.settings.keepDeletedDays > 0
                                                     ? "Deleted recordings stay here for \(model.settings.keepDeletedDays) days."
                                                     : "Deleted recordings stay here until you erase them."))
        } else if scope != .deleted && visible.isEmpty {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ContentUnavailableView("No Recordings", systemImage: "waveform",
                                       description: Text("Tap the red button to record. Recordings are saved in Files › nowfrog › Voice Memos."))
            }
        }
    }

    private var scopeBar: some View {
        let model = env.voiceMemos
        var scopes: [(VoiceMemoListScope, String)] = [(.all, "All"), (.favorites, "Favourites")]
        scopes += model.snapshot.folders.map { (.folder($0), $0) }
        let deletedCount = model.snapshot.deleted.count
        scopes.append((.deleted, deletedCount > 0 ? "Recently Deleted (\(deletedCount))" : "Recently Deleted"))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(scopes, id: \.0) { item in
                    Button(item.1) { scope = item.0 }
                        .buttonStyle(.borderedProminent)
                        .tint(scope == item.0 ? Color.primary : Color(.systemGray5))
                        .foregroundStyle(scope == item.0 ? Color(.systemBackground) : Color.primary)
                        .contextMenu {
                            if case .folder(let f) = item.0 {
                                Button { startRenameFolder(f) } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { deletingFolder = f; showDeleteFolder = true } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var recordButton: some View {
        Button {
            env.voiceMemos.requestRecording(folder: currentFolder)
        } label: {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 4).frame(width: 70, height: 70)
                Circle().fill(.red).frame(width: 56, height: 56)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record")
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var currentFolder: String? {
        if case .folder(let f) = scope { return f }
        return nil
    }

    private func startRename(_ m: VoiceMemo) {
        renaming = m
        renameText = m.title
        showRename = true
    }

    private func startRenameFolder(_ f: String) {
        renamingFolder = f
        folderText = f
        showRenameFolder = true
    }
}

/// A row: title, date, length; star, transcript and folder marks.
struct VoiceMemoRow: View {
    let memo: VoiceMemo
    var showFolder = true
    var transcribing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(memo.title).font(.headline).lineLimit(1)
                if memo.favorite {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).accessibilityLabel("Favourite")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text(memo.recordedAt.formatted(date: .abbreviated, time: .shortened))
                if showFolder, let f = memo.folder {
                    Label(f, systemImage: "folder").labelStyle(.titleAndIcon).lineLimit(1)
                }
                Spacer(minLength: 6)
                if transcribing {
                    ProgressView().controlSize(.mini)
                } else if memo.hasTranscript {
                    Image(systemName: "quote.bubble").accessibilityLabel("Transcribed")
                }
                Text(memo.duration > 0 ? VoiceMemoFormat.duration(memo.duration) : "–:––").monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The actions on a memo, for context menus and the detail's menu.
struct VoiceMemoActions: View {
    let memo: VoiceMemo
    let rename: () -> Void
    var trim: (() -> Void)? = nil
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.voiceMemos
        Button { model.setFavorite(memo, !memo.favorite) } label: {
            Label(memo.favorite ? "Remove from Favourites" : "Favourite", systemImage: memo.favorite ? "star.slash" : "star")
        }
        Button(action: rename) { Label("Rename", systemImage: "pencil") }
        Menu {
            Button { model.move(memo, to: nil) } label: {
                Label("No Folder", systemImage: memo.folder == nil ? "checkmark" : "tray")
            }
            ForEach(model.snapshot.folders, id: \.self) { f in
                Button { model.move(memo, to: f) } label: {
                    Label(f, systemImage: memo.folder == f ? "checkmark" : "folder")
                }
            }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
        if let trim {
            Button(action: trim) { Label("Trim or Cut", systemImage: "scissors") }
        }
        if model.transcribing.contains(memo.id) {
            Label("Transcribing…", systemImage: "hourglass")
        } else {
            Button { model.transcribe(memo.id) } label: {
                Label(memo.transcribedAt == nil ? "Transcribe" : "Transcribe Again", systemImage: "quote.bubble")
            }
        }
        Button { model.duplicate(memo) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        ShareLink(item: model.fileURL(memo)) { Label("Share Audio", systemImage: "square.and.arrow.up") }
        if let text = model.transcript(memo.id) {
            ShareLink(item: text) { Label("Share Transcript", systemImage: "text.quote") }
        }
        Divider()
        Button(role: .destructive) { model.delete(memo) } label: { Label("Delete", systemImage: "trash") }
    }
}
