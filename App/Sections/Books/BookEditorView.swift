import SwiftUI
import PhotosUI
import UIKit
import NowfrogCore

/// Add / Edit, built around the web app's main path: scan barcode → ISBN lookup → pick the edition.
/// Every field of the record is editable here, including the ones the web form could not touch (favorite,
/// wishlist, category, tags, reading page, the BookBuddy fields), and saving never drops a field.
struct BookEditorView: View {
    let target: BookEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var book: Book
    @State private var lists: Set<String>
    @State private var coverJPEG: Data?
    @State private var coverPreview: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var showScanner = false
    @State private var showCamera = false
    @State private var showCoverFinder = false
    @State private var editions: [BookDraft] = []
    @State private var showEditions = false
    @State private var busy: String?
    @State private var message: String?
    @State private var confirmDiscard = false
    @State private var showMore = false

    init(target: BookEditorTarget) {
        self.target = target
        _book = State(initialValue: target.book)
        _lists = State(initialValue: target.isNew ? target.lists : [])
    }

    var body: some View {
        NavigationStack {
            Form {
                lookupSection
                coverSection
                detailsSection
                readingSection
                listsSection
                classificationSection
                textSection
                moreSection
            }
            .navigationTitle(target.isNew ? "Add Book" : "Edit Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(book.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let text = busy ?? message {
                    HStack(spacing: 8) {
                        if busy != nil { ProgressView().controlSize(.small) }
                        Text(text).font(.subheadline)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 8)
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
            }
            .sheet(isPresented: $showScanner) {
                BookScannerSheet { code in
                    showScanner = false
                    book.isbn = code
                    Task { await lookupISBN() }
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                BookCameraPicker { image in
                    showCamera = false
                    if let image { useImage(image) }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showEditions) {
                BookEditionPicker(drafts: editions) { draft in
                    showEditions = false
                    apply(draft)
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showCoverFinder) {
                BookCoverFinder(isbn: book.isbn, title: book.title, author: book.firstAuthor) { url in
                    showCoverFinder = false
                    useCoverURL(url.absoluteString)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        useImage(image)
                    }
                    photoItem = nil
                }
            }
            .task {
                if target.isNew {
                    let original = target.book
                    if original.title.isEmpty, target.scan { showScanner = true }
                }
                if !target.isNew {
                    lists = Set(env.books.library.lists(containing: target.book.id).map(\.id))
                }
            }
            .interactiveDismissDisabled(hasChanges)
        }
    }

    private var hasChanges: Bool {
        book != target.book || coverJPEG != nil
    }

    // MARK: Sections

    private var lookupSection: some View {
        Section {
            Button {
                showScanner = true
            } label: {
                Label("Scan Barcode", systemImage: "barcode.viewfinder")
            }
            HStack {
                TextField("ISBN", text: $book.isbn)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await lookupISBN() } }
                Button("Look Up") { Task { await lookupISBN() } }
                    .buttonStyle(.bordered)
                    .disabled(ISBN.normalize(book.isbn).isEmpty || busy != nil)
            }
        } header: {
            Text("Find")
        } footer: {
            Text("Google Books first, then Open Library. Several editions open a picker.")
        }
    }

    private var coverSection: some View {
        Section("Cover") {
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if let coverPreview {
                        Image(uiImage: coverPreview).resizable().scaledToFill()
                    } else {
                        BookCoverView(book: book, maxPixel: 400)
                    }
                }
                .frame(width: 90, height: 135)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
                    }
                    Button { showCoverFinder = true } label: { Label("Find Cover", systemImage: "magnifyingglass") }
                        .disabled(book.title.isEmpty && ISBN.normalize(book.isbn).isEmpty)
                    if coverJPEG != nil || !book.coverUrl.isEmpty || !book.cover.isEmpty {
                        Button(role: .destructive) {
                            coverJPEG = nil
                            coverPreview = nil
                            book.coverUrl = ""
                            if !book.cover.isEmpty, !target.isNew { removeServerCover = true }
                        } label: { Label("Remove", systemImage: "trash") }
                    }
                }
                .buttonStyle(.borderless)
            }
            TextField("or paste image URL", text: Binding(get: { book.coverUrl }, set: { useCoverURL($0) }))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                openURL(OpenLibraryCovers.imageSearchURL(title: book.title, author: book.firstAuthor))
            } label: {
                Label("Search Google Images", systemImage: "safari")
            }
            .disabled(book.title.isEmpty)
        }
    }

    @State private var removeServerCover = false

    private var detailsSection: some View {
        Section("Book") {
            HStack {
                TextField("Title", text: $book.title, axis: .vertical)
                    .font(.headline)
                Button("Search") { Task { await lookupTitle() } }
                    .buttonStyle(.bordered)
                    .disabled(book.title.trimmingCharacters(in: .whitespaces).isEmpty || busy != nil)
            }
            TextField("Subtitle", text: $book.subtitle, axis: .vertical)
            TextField("Authors (comma-separated)", text: listBinding(\.authors))
            TextField("Publisher", text: $book.publisher)
            LabeledContent("Year") {
                TextField("Year", text: intBinding(\.publishYear)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            LabeledContent("Pages") {
                TextField("Pages", text: intBinding(\.pageCount)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            TextField("Language", text: $book.language)
        }
    }

    private var readingSection: some View {
        Section("Reading") {
            Picker("Status", selection: $book.status) {
                ForEach(ReadingStatus.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if book.status == .reading || book.lastReadingPage > 0 {
                LabeledContent("Current page") {
                    TextField("Page", text: intBinding(\.lastReadingPage)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
            }
            LabeledContent("Rating") {
                BookStarRating(rating: book.rating, size: 20) { book.rating = $0 }
            }
            Toggle("Favorite", isOn: $book.favorite)
            Toggle("Wishlist", isOn: $book.wishlist)
        }
    }

    @ViewBuilder private var listsSection: some View {
        let all = env.books.library.lists
        if !all.isEmpty {
            Section("Lists") {
                BookFlowLayout(spacing: 8) {
                    ForEach(all) { l in
                        let on = lists.contains(l.id)
                        Button {
                            if on { lists.remove(l.id) } else { lists.insert(l.id) }
                        } label: {
                            Text(l.name)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var classificationSection: some View {
        Section("Classification") {
            Picker("Format", selection: $book.format) {
                Text("—").tag("")
                ForEach(Book.formats.filter { !$0.isEmpty }, id: \.self) { Text($0).tag($0) }
                if !Book.formats.contains(book.format) { Text(book.format).tag(book.format) }
            }
            TextField("Genre", text: $book.genre)
            TextField("Category", text: $book.category)
            TextField("Tags (comma-separated)", text: listBinding(\.tags))
            TextField("Series", text: $book.series)
            LabeledContent("Volume") {
                TextField("Volume", text: volumeBinding).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
        }
    }

    private var textSection: some View {
        Group {
            Section("Synopsis") {
                TextField("Synopsis", text: $book.synopsis, axis: .vertical).lineLimit(4...14)
            }
            Section("Notes") {
                TextField("Private notes", text: $book.notes, axis: .vertical).lineLimit(3...12)
            }
        }
    }

    private var moreSection: some View {
        Section {
            DisclosureGroup("More Details", isExpanded: $showMore) {
                ForEach(Book.extraTextFields.indices, id: \.self) { i in
                    let key = Book.extraTextFields[i].key
                    TextField(Book.extraTextFields[i].label, text: Binding(get: { book.text(key) }, set: { book.setText(key, $0) }))
                }
            }
        } footer: {
            Text("BookBuddy fields: location, edition, loans, purchase…")
        }
    }

    // MARK: Bindings

    private func intBinding(_ kp: WritableKeyPath<Book, Int>) -> Binding<String> {
        Binding(get: { book[keyPath: kp] == 0 ? "" : String(book[keyPath: kp]) },
                set: { book[keyPath: kp] = Int($0.filter(\.isNumber)) ?? 0 })
    }

    private func listBinding(_ kp: WritableKeyPath<Book, [String]>) -> Binding<String> {
        Binding(get: { book[keyPath: kp].joined(separator: ", ") },
                set: { book[keyPath: kp] = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } })
    }

    private var volumeBinding: Binding<String> {
        Binding(get: {
            let v = book.seriesVolume
            return v == 0 ? "" : (v == v.rounded() ? String(Int(v)) : String(v))
        }, set: {
            book.seriesVolume = Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0
        })
    }

    // MARK: Lookup

    private func lookupISBN() async {
        let isbn = ISBN.normalize(book.isbn)
        guard !isbn.isEmpty else { return }
        busy = "Looking up…"
        defer { busy = nil }
        do {
            let found = try await env.books.lookup(isbn: isbn)
            if found.isEmpty {
                flash("Book not found")
            } else if found.count == 1 {
                apply(found[0])
                flash("Book found!")
            } else {
                editions = found
                showEditions = true
            }
        } catch {
            flash(AppEnvironment.describe(error))
        }
    }

    private func lookupTitle() async {
        let title = book.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        busy = "Searching…"
        defer { busy = nil }
        do {
            let found = try await env.books.lookup(title: title)
            if found.isEmpty {
                flash("No books found")
            } else {
                editions = found
                showEditions = true
            }
        } catch {
            flash(AppEnvironment.describe(error))
        }
    }

    private func apply(_ draft: BookDraft) {
        book.fill(from: draft)
        if draft.coverURL.isEmpty, coverJPEG == nil, book.cover.isEmpty {
            // The web app's fallback: an Open Library cover by ISBN or from another edition.
            let isbn = book.isbn, title = book.title, author = book.firstAuthor
            let model = env.books
            Task {
                if let first = await model.findCovers(isbn: isbn, title: title, author: author).first {
                    if book.coverUrl.isEmpty { useCoverURL(first.absoluteString) }
                }
            }
        }
    }

    private func flash(_ text: String) {
        message = text
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if message == text { message = nil }
        }
    }

    // MARK: Cover

    private func useImage(_ image: UIImage) {
        guard let jpeg = BookImageTools.jpeg(image) else { return }
        coverJPEG = jpeg
        coverPreview = UIImage(data: jpeg)
        book.coverUrl = ""
        removeServerCover = false
    }

    private func useCoverURL(_ text: String) {
        book.coverUrl = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !book.coverUrl.isEmpty {
            coverJPEG = nil
            coverPreview = nil
            // A link only shows when the book has no uploaded cover (the server's rule): drop the old file.
            if !book.cover.isEmpty, !target.isNew { removeServerCover = true }
        }
    }

    // MARK: Save

    private func save() {
        var final = book
        final.title = final.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = target.book
        if final.status != original.status {
            // Stamp the reading dates like the detail screen does. A new book entered as "Read" is a past read:
            // it gets no finish date (it would count as read today).
            var base = final
            base.status = original.status
            let stamped = BookActivity.withStatus(base, final.status, at: Date())
            if !(target.isNew && final.status == .read) {
                final.startedAt = stamped.startedAt
                final.finishedAt = stamped.finishedAt
                if final.lastReadingPage == original.lastReadingPage { final.lastReadingPage = stamped.lastReadingPage }
            }
        }
        let dropCover = removeServerCover && !target.isNew && !original.cover.isEmpty && coverJPEG == nil
        if dropCover { final.cover = "" }
        env.books.save(final, isNew: target.isNew, listIds: lists, coverJPEG: coverJPEG, removeServerCover: dropCover)
        dismiss()
    }
}

enum BookImageTools {
    /// JPEG at most 1200 px on the long side (covers in the web app are ≤ 160 KB).
    static func jpeg(_ image: UIImage, maxPixel: CGFloat = 1200) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, maxPixel / longest)
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.82)
    }
}

/// "Select Edition": the lookup results, one tap fills the form.
struct BookEditionPicker: View {
    let drafts: [BookDraft]
    let pick: (BookDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(drafts) { d in
                Button {
                    pick(d)
                } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: URL(string: d.coverURL)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                BookCoverPlaceholder(title: d.title)
                            }
                        }
                        .frame(width: 50, height: 75)
                        .clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(d.title).font(.headline).foregroundStyle(.primary)
                            if !d.authors.isEmpty {
                                Text(d.authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                            }
                            let meta = [d.publisher, d.year.map(String.init) ?? "", d.pages.map { "\($0) p." } ?? "", d.language]
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                            if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.tertiary) }
                        }
                    }
                }
            }
            .navigationTitle("Select Edition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// Covers from Open Library (by ISBN, then other editions), instead of the web app's "copy a Google Images link".
struct BookCoverFinder: View {
    let isbn: String
    let title: String
    let author: String
    let pick: (URL) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var urls: [URL] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                if loading {
                    ProgressView().padding(.top, 60)
                } else if urls.isEmpty {
                    ContentUnavailableView("No Covers Found", systemImage: "photo",
                                           description: Text("Try a photo, or paste an image link."))
                } else {
                    MediaGrid(.count(3), spacing: 12) {
                        ForEach(urls, id: \.self) { url in
                            Button { pick(url) } label: {
                                MediaFrame(aspect: MediaAspect.poster, cornerRadius: 8) {
                                    AsyncImage(url: url) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFill()
                                        } else if phase.error != nil {
                                            Color(.tertiarySystemFill)
                                        } else {
                                            ProgressView()
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Find Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task {
                urls = await env.books.findCovers(isbn: isbn, title: title, author: author)
                loading = false
            }
        }
    }
}

/// The camera, for a photo of the cover.
struct BookCameraPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void

        init(done: @escaping (UIImage?) -> Void) {
            self.done = done
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            done(nil)
        }
    }
}
