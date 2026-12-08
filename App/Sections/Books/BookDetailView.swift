import SwiftUI
import NowfrogCore

/// The web app's bottom sheet: big cover, title, authors, rating, actions, details, synopsis, tags; plus what it
/// lacked: reading progress, start/finish dates, notes, favorite/wishlist and the book's history.
struct BookDetailView: View {
    let bookId: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var showLists = false
    @State private var confirmDelete = false
    @State private var pageText = ""
    @State private var history: [ActivityEvent] = []
    @State private var editing: BookEditorTarget?

    var body: some View {
        let model = env.books
        NavigationStack {
            Group {
                if let book = model.book(bookId) {
                    content(book)
                } else {
                    ContentUnavailableView("Book Deleted", systemImage: "books.vertical")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(item: $editing) { target in
            BookEditorView(target: target)
        }
        .sheet(isPresented: $showLists) {
            if let book = model.book(bookId) {
                BookListsPicker(book: book)
                    .presentationDetents([.medium, .large])
            }
        }
        .task(id: historyKey(model.book(bookId))) {
            history = await model.recentActivity(limit: 500).filter { $0.itemId == bookId }.prefix(12).map { $0 }
        }
    }

    private func historyKey(_ b: Book?) -> String {
        guard let b else { return "" }
        return "\(b.status.rawValue)|\(b.lastReadingPage)|\(b.raw.count)"
    }

    @ViewBuilder private func content(_ book: Book) -> some View {
        let model = env.books
        List {
            Section {
                header(book)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            Section {
                actions(book)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            Section("Reading") {
                reading(book)
            }

            let rows = detailRows(book)
            if !rows.isEmpty {
                Section("Details") {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.label) {
                            Text(row.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                        }
                    }
                }
            }

            if !book.synopsis.isEmpty {
                Section("Synopsis") {
                    Text(book.synopsis).font(.callout).textSelection(.enabled)
                }
            }

            if !book.notes.isEmpty {
                Section("Notes") {
                    Text(book.notes).font(.callout).textSelection(.enabled)
                }
            }

            let tags = book.tags + (book.favorite ? ["Favorite"] : []) + (book.wishlist ? ["Wishlist"] : [])
            if !tags.isEmpty {
                Section("Tags") {
                    BookChips(items: tags)
                }
            }

            let lists = model.library.lists(containing: book.id)
            Section("Lists") {
                if lists.isEmpty {
                    Text("In no list").foregroundStyle(.secondary)
                } else {
                    BookChips(items: lists.map(\.name))
                }
                Button("Change Lists…") { showLists = true }
            }

            if !history.isEmpty {
                Section("History") {
                    ForEach(history) { e in
                        BookActivityRow(event: e, showTitle: false)
                    }
                }
            }

            Section {
                Button("Delete Book", role: .destructive) { confirmDelete = true }
            }
        }
        .listStyle(.insetGrouped)
        .confirmationDialog("Delete this book permanently?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.delete(book)
                dismiss()
            }
        } message: {
            Text("It also leaves every list.")
        }
    }

    private func header(_ book: Book) -> some View {
        let model = env.books
        return VStack(spacing: 10) {
            BookCoverView(book: book, maxPixel: 900, cornerRadius: 12)
                .frame(height: 260)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            Text(book.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if !book.subtitle.isEmpty {
                Text(book.subtitle).font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if !book.authors.isEmpty {
                Text(book.authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            BookStarRating(rating: book.rating) { model.setRating(book, $0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func actions(_ book: Book) -> some View {
        let model = env.books
        return HStack(spacing: 10) {
            actionButton("Edit", "pencil") { editing = BookEditorTarget(book: book, isNew: false) }
            actionButton("Lists", "list.bullet") { showLists = true }
            actionButton("Favorite", book.favorite ? "heart.fill" : "heart", tint: book.favorite ? .red : nil) {
                model.toggleFavorite(book)
            }
            actionButton("Wishlist", book.wishlist ? "star.fill" : "star", tint: book.wishlist ? .yellow : nil) {
                model.toggleWishlist(book)
            }
        }
    }

    private func actionButton(_ title: String, _ symbol: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3).foregroundStyle(tint ?? Color.accentColor)
                Text(title).font(.caption).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func reading(_ book: Book) -> some View {
        let model = env.books
        Picker("Status", selection: Binding(get: { book.status }, set: { model.setStatus(book, $0) })) {
            ForEach(ReadingStatus.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)

        if book.status == .reading || book.lastReadingPage > 0 {
            VStack(alignment: .leading, spacing: 8) {
                if let p = book.progress {
                    ProgressView(value: p).tint(book.status.color)
                    Text("Page \(book.lastReadingPage) of \(book.pageCount) · \(Int((p * 100).rounded()))%")
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text("Page \(book.lastReadingPage)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(spacing: 8) {
                    pageStep(book, -10)
                    pageStep(book, -1)
                    TextField("Page", text: $pageText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 90)
                        .onSubmit { commitPage(book) }
                    pageStep(book, 1)
                    pageStep(book, 10)
                }
                .buttonStyle(.bordered)
                if pageText != "" && Int(pageText) != book.lastReadingPage {
                    Button("Save Page \(pageText)") { commitPage(book) }
                }
            }
            .onAppear { pageText = String(book.lastReadingPage) }
            .onChange(of: book.lastReadingPage) { _, new in pageText = String(new) }
        }
        if book.status != .read {
            Button {
                model.setStatus(book, .read)
            } label: {
                Label("Mark as Finished", systemImage: "checkmark.circle")
            }
        }
        if book.status == .notStarted {
            Button {
                model.setStatus(book, .reading)
            } label: {
                Label("Start Reading", systemImage: "book")
            }
        }
        if let s = book.startedAt {
            LabeledContent("Started", value: s.formatted(date: .abbreviated, time: .omitted))
        }
        if let f = book.finishedAt {
            LabeledContent("Finished", value: f.formatted(date: .abbreviated, time: .omitted))
        }
        if let a = book.added {
            LabeledContent("Added", value: a.formatted(date: .abbreviated, time: .omitted))
        }
    }

    private func pageStep(_ book: Book, _ delta: Int) -> some View {
        Button(delta > 0 ? "+\(delta)" : "\(delta)") {
            env.books.setProgress(book, page: max(0, book.lastReadingPage + delta))
        }
        .font(.subheadline.monospacedDigit())
    }

    private func commitPage(_ book: Book) {
        guard let p = Int(pageText.trimmingCharacters(in: .whitespaces)), p != book.lastReadingPage else { return }
        env.books.setProgress(book, page: p)
    }

    /// The web app's rows (shown only when filled) plus the BookBuddy fields it never showed.
    private func detailRows(_ b: Book) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        func add(_ label: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { rows.append((label: label, value: v)) }
        }
        add("ISBN", b.isbn)
        add("Publisher", b.publisher)
        add("Year", b.publishYear > 0 ? String(b.publishYear) : "")
        add("Pages", b.pageCount > 0 ? String(b.pageCount) : "")
        add("Format", b.format)
        add("Language", b.language)
        add("Genre", b.genre)
        add("Category", b.category)
        if !b.series.isEmpty {
            let vol = b.seriesVolume
            let volText = vol == 0 ? "" : (vol == vol.rounded() ? " #\(Int(vol))" : " #\(vol)")
            add("Series", b.series + volText)
        }
        add("Status", b.status.label)
        for field in Book.extraTextFields { add(field.label, b.text(field.key)) }
        return rows
    }
}

/// Stars 1–5; tapping the current value clears it (the web app's behaviour).
struct BookStarRating: View {
    let rating: Int
    var size: CGFloat = 22
    let onSet: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...5, id: \.self) { i in
                Button {
                    onSet(i == rating ? 0 : i)
                } label: {
                    Image(systemName: i <= rating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(i <= rating ? Color.yellow : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rating")
        .accessibilityValue(rating == 0 ? "Not rated" : "\(rating) of 5")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSet(min(5, rating + 1))
            case .decrement: onSet(max(0, rating - 1))
            @unknown default: break
            }
        }
    }
}

/// Wrapping capsules (tags, lists).
struct BookChips: View {
    let items: [String]

    var body: some View {
        BookFlowLayout(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.tertiarySystemFill), in: .capsule)
            }
        }
    }
}

struct BookFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(width, maxX), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// The book's "Lists" sheet: a checkmark per list, applied on Done.
struct BookListsPicker: View {
    let book: Book
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var newName = ""
    @State private var askName = false

    var body: some View {
        let model = env.books
        NavigationStack {
            List {
                if model.library.lists.isEmpty {
                    Text("No lists yet").foregroundStyle(.secondary)
                }
                ForEach(model.library.lists) { l in
                    Button {
                        if selected.contains(l.id) { selected.remove(l.id) } else { selected.insert(l.id) }
                    } label: {
                        HStack {
                            Text(l.name).foregroundStyle(.primary)
                            Spacer()
                            if selected.contains(l.id) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
                Button {
                    askName = true
                } label: {
                    Label("New List", systemImage: "plus")
                }
            }
            .navigationTitle("Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.setLists(for: book, selected)
                        dismiss()
                    }
                }
            }
            .alert("New List", isPresented: $askName) {
                TextField("Name", text: $newName)
                Button("Create") {
                    model.createList(newName, adding: [book.id])
                    newName = ""
                    dismiss()
                }
                Button("Cancel", role: .cancel) { newName = "" }
            } message: {
                Text("The book is added to it.")
            }
        }
        .onAppear {
            selected = Set(model.library.lists(containing: book.id).map(\.id))
        }
    }
}

struct BookActivityRow: View {
    let event: ActivityEvent
    var showTitle = true

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.subheadline)
                Text(event.at.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var pages: Int { NSDecimalNumber(decimal: event.value ?? 0).intValue }

    private var text: String {
        let t = showTitle ? " “\(event.title)”" : ""
        switch event.kind {
        case .bookAdded: return "Added\(t)"
        case .bookStarted: return "Started\(t)"
        case .bookFinished: return "Finished\(t)"
        case .bookAbandoned: return "Abandoned\(t)"
        case .read: return "Read \(pages) page\(pages == 1 ? "" : "s")\(showTitle ? " of “\(event.title)”" : "")"
        default: return event.kind.rawValue.capitalized + t
        }
    }

    private var symbol: String {
        switch event.kind {
        case .bookAdded: return "plus.circle.fill"
        case .bookStarted: return "book.fill"
        case .bookFinished: return "checkmark.circle.fill"
        case .bookAbandoned: return "xmark.circle.fill"
        case .read: return "doc.text"
        default: return "circle"
        }
    }

    private var color: Color {
        switch event.kind {
        case .bookFinished: return .green
        case .bookStarted, .read: return .blue
        case .bookAbandoned: return .red
        default: return .orange
        }
    }
}
