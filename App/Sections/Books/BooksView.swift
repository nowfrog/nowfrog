import SwiftUI
import UniformTypeIdentifiers
import NowfrogCore

enum BooksTab: String, CaseIterable, Identifiable {
    case library = "Library"
    case lists = "Lists"
    case stats = "Stats"

    var id: String { rawValue }

    var searchPrompt: String {
        switch self {
        case .library, .stats: return "Title, author, ISBN, publisher"
        case .lists: return "Search lists"
        }
    }
}

/// What the editor opens with.
struct BookEditorTarget: Identifiable {
    let id = UUID()
    var book: Book
    var isNew: Bool
    /// Start with the barcode scanner (the web app's main path: scan → lookup → edition).
    var scan = false
    /// Lists the new book goes into (adding from a list).
    var lists: Set<String> = []

    static func new(scan: Bool = false, lists: Set<String> = []) -> BookEditorTarget {
        var b = Book(id: UUID().uuidString.lowercased())
        b.status = .notStarted
        return BookEditorTarget(book: b, isNew: true, scan: scan, lists: lists)
    }
}

struct BookRef: Identifiable, Hashable {
    let id: String
}

struct BookShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// BookFrog: Library (cover grid, filters, stats bar), Lists and Stats.
struct BooksView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var tab: BooksTab = .library
    @State private var detail: BookRef?
    @State private var editor: BookEditorTarget?
    @State private var showLogin = false
    @State private var showImporter = false
    @State private var confirmClear = false
    @State private var confirmClearAgain = false
    @State private var share: BookShareItem?
    @State private var working: String?

    var body: some View {
        @Bindable var model = env.books
        content
            // One search for every page, attached here where it outlives the page switches; each page shows the
            // field as its first row (see `pagedSearchable`).
            .pagedSearchable($model.searchText, prompt: tab.searchPrompt)
            .onChange(of: model.searchText) { _, q in
                // Stats has nothing to filter: typing there shows the matching books.
                if tab == .stats, !q.trimmingCharacters(in: .whitespaces).isEmpty { tab = .library }
            }
            .toolbar { toolbar }
            .sheet(item: $detail) { ref in
                BookDetailView(bookId: ref.id)
                    .presentationDetents([.large]) // half height hid the whole book under the cover
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $editor) { target in
                BookEditorView(target: target)
            }
            .sheet(isPresented: $showLogin, onDismiss: {
                Task { await model.refreshLogin() }
            }) {
                LoginSheet(service: .bookfrog)
            }
            .sheet(item: $share) { item in
                BookShareSheet(items: [item.url])
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .zip]) { result in
                guard case .success(let url) = result else { return }
                runWork("Importing…") { try await model.importBackup(from: url) }
            }
            .confirmationDialog("Delete ALL books?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete All Books", role: .destructive) { confirmClearAgain = true }
            } message: {
                Text("Every book leaves BookFrog (the web app too). Lists stay, empty.")
            }
            .alert("Are you sure?", isPresented: $confirmClearAgain) {
                Button("Clear Library", role: .destructive) { model.clearLibrary() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All books will be lost. Export a ZIP backup first if unsure.")
            }
            .alert("Books", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .overlay(alignment: .bottom) { toastView }
            .task {
                model.start()
                await model.refreshLogin()
            }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .library:
            BookLibraryView(open: { detail = BookRef(id: $0.id) }, edit: { editor = BookEditorTarget(book: $0, isNew: false) },
                            add: { editor = .new() }, login: { showLogin = true }, pagePicker: $tab)
        case .lists:
            BookListsView(open: { detail = BookRef(id: $0.id) }, addNew: { listId in editor = .new(lists: [listId]) },
                          pagePicker: $tab)
        case .stats:
            BookStatsView(open: { detail = BookRef(id: $0.id) }, pagePicker: $tab)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = env.books
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section("View") {
                    Button {
                        model.columns = model.columns == 3 ? 2 : 3
                    } label: {
                        Label(model.columns == 3 ? "Two Columns" : "Three Columns", systemImage: "square.grid.2x2")
                    }
                    Toggle(isOn: Binding(get: { model.showLabels }, set: { model.showLabels = $0 })) {
                        Label("Show Titles", systemImage: "textformat")
                    }
                    Picker(selection: Binding(get: { model.sort }, set: { model.sort = $0 })) {
                        ForEach(BookSort.allCases, id: \.self) { Text($0.label).tag($0) }
                    } label: {
                        Label("Sort: \(model.sort.label)", systemImage: "arrow.up.arrow.down")
                    }
                    .pickerStyle(.menu)
                }
                Section("BookFrog") {
                    Button {
                        Task { await model.refresh() }
                    } label: { Label("Sync Now", systemImage: "arrow.triangle.2.circlepath") }
                    if !model.loggedIn {
                        Button { showLogin = true } label: { Label("Log In…", systemImage: "person.badge.key") }
                    }
                    Button {
                        runWork("Downloading covers…") {
                            let n = await model.cacheAllCovers()
                            return "\(n) covers kept offline"
                        }
                    } label: { Label("Keep All Covers Offline", systemImage: "arrow.down.circle") }
                }
                Section("Data") {
                    Button { showImporter = true } label: { Label("Import Backup…", systemImage: "square.and.arrow.down") }
                    Button {
                        runWork("Building ZIP…") {
                            let url = try await model.exportZIP()
                            share = BookShareItem(url: url)
                            return "ZIP exported"
                        }
                    } label: { Label("Export Backup (ZIP)", systemImage: "archivebox") }
                    Button {
                        do {
                            share = BookShareItem(url: try model.exportCSV())
                        } catch {
                            model.errorMessage = error.localizedDescription
                        }
                    } label: { Label("Export CSV", systemImage: "tablecells") }
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label("Clear Library…", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { editor = .new(scan: true) } label: { Label("Scan Barcode", systemImage: "barcode.viewfinder") }
                Button { editor = .new() } label: { Label("Add Book", systemImage: "square.and.pencil") }
            } label: {
                Image(systemName: "plus")
            } primaryAction: {
                editor = .new(scan: true)
            }
            .accessibilityLabel("Add Book")
        }
    }

    private func runWork(_ label: String, _ work: @escaping @MainActor () async throws -> String) {
        let model = env.books
        working = label
        model.show(label)
        Task {
            do {
                model.show(try await work())
            } catch {
                model.errorMessage = AppEnvironment.describe(error)
            }
            working = nil
        }
    }

    @ViewBuilder private var toastView: some View {
        if let message = env.books.toast {
            HStack(spacing: 8) {
                if working != nil { ProgressView().controlSize(.small) }
                Text(message).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.snappy, value: env.books.toast)
        }
    }
}

// MARK: Library

struct BookLibraryView: View {
    let open: (Book) -> Void
    let edit: (Book) -> Void
    let add: () -> Void
    let login: () -> Void
    /// Library / Lists / Stats, as the first row (see `SectionPagePicker`).
    var pagePicker: Binding<BooksTab>?
    @Environment(AppEnvironment.self) private var env
    @State private var deleting: Book?

    var body: some View {
        @Bindable var model = env.books
        let books = model.visibleBooks
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "View", selection: pagePicker)
                }
                BookFilterPills(selection: $model.filter)
                BookStatsBar(stats: model.stats)
                if !model.loggedIn {
                    BookLoginBanner(action: login)
                }
                if books.isEmpty {
                    emptyState
                } else {
                    MediaGrid(.count(model.columns), rowSpacing: model.showLabels ? 18 : nil) {
                        ForEach(books) { b in
                            Button { open(b) } label: {
                                BookCard(book: b, showLabels: model.showLabels, columns: model.columns)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(b) }
                        }
                    }
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
        .scrollBounceBehavior(books.isEmpty ? .basedOnSize : .automatic)
        .background(Color(.systemGroupedBackground))
        .refreshable { await model.refresh() }
        .confirmationDialog("Delete this book permanently?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { b in
            Button("Delete “\(b.title)”", role: .destructive) { model.delete(b) }
        }
    }

    @ViewBuilder private var emptyState: some View {
        let model = env.books
        if model.library.books.isEmpty {
            ContentUnavailableView {
                Label("No Books Found", systemImage: "books.vertical")
            } description: {
                Text("Add books or import from BookBuddy.")
            } actions: {
                Button("Add Book", action: add).buttonStyle(.borderedProminent)
            }
            .padding(.top, 40)
        } else {
            ContentUnavailableView.search(text: model.searchText)
                .padding(.top, 40)
        }
    }

    @ViewBuilder private func menu(_ b: Book) -> some View {
        let model = env.books
        Picker("Status", selection: Binding(get: { b.status }, set: { model.setStatus(b, $0) })) {
            ForEach(ReadingStatus.allCases, id: \.self) { s in
                Label(s.label, systemImage: s.symbol).tag(s)
            }
        }
        Button { model.toggleFavorite(b) } label: {
            Label(b.favorite ? "Remove from Favorites" : "Favorite", systemImage: b.favorite ? "heart.slash" : "heart")
        }
        Button { edit(b) } label: { Label("Edit", systemImage: "pencil") }
        Button(role: .destructive) { deleting = b } label: { Label("Delete", systemImage: "trash") }
    }
}

/// One cover in the grid: heart badge, status dot, title and first author unless labels are off.
struct BookCard: View {
    let book: Book
    let showLabels: Bool
    let columns: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(book: book, maxPixel: columns == 3 ? 360 : 520)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                .overlay(alignment: .topLeading) {
                    if book.favorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.red, in: Circle())
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(book.status.color)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .padding(6)
                }
                .overlay(alignment: .bottom) {
                    if book.status == .reading, let p = book.progress, p > 0 {
                        GeometryReader { geo in
                            Capsule().fill(.blue).frame(width: max(4, geo.size.width * p), height: 3)
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)
                    }
                }
            if showLabels {
                MediaCaption(title: book.title, subtitle: book.firstAuthor, compact: columns == 3)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(book.title), \(book.firstAuthor), \(book.status.label)\(book.favorite ? ", favorite" : "")")
    }
}

struct BookFilterPills: View {
    @Binding var selection: BookFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BookFilter.allCases, id: \.self) { f in
                    Button {
                        selection = f
                    } label: {
                        Text(f.label)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(selection == f ? Color.white : Color.primary)
                            .background(selection == f ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == f ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// Total · Read · Reading · Pages, always on the whole library.
struct BookStatsBar: View {
    let stats: LibraryStats

    var body: some View {
        HStack(spacing: 8) {
            cell("\(stats.total)", "Total")
            cell("\(stats.read)", "Read")
            cell("\(stats.reading)", "Reading")
            cell(stats.pagesLabel, "Pages")
        }
    }

    private func cell(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct BookLoginBanner: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Log in to BookFrog").font(.subheadline.weight(.semibold))
                    Text("Reading works without it; your changes wait on the phone until you log in.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// The system share sheet (export files).
struct BookShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
