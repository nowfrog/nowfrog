import SwiftUI
import NowfrogCore

struct BookListRoute: Hashable {
    let id: String
}

/// The Lists page: name, count and four mini covers per list; create, rename, delete and reorder (the web app
/// could only create and delete). Reads come from the local copy, so it works offline.
struct BookListsView: View {
    let open: (Book) -> Void
    let addNew: (String) -> Void
    var pagePicker: Binding<BooksTab>?
    @Environment(AppEnvironment.self) private var env
    @State private var askName = false
    @State private var name = ""
    @State private var renaming: BookList?
    @State private var deleting: BookList?

    var body: some View {
        let model = env.books
        let query = model.searchText
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let lists = model.library.lists.filter { searchMatches($0.name, query) }
        List {
            PageSearchSection(grouped: true)
            if let pagePicker {
                Section {
                    SectionPagePicker(title: "View", selection: pagePicker)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if model.library.lists.isEmpty {
                ContentUnavailableView {
                    Label("No Lists Yet", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Group books: Physical, eBook, a series…")
                } actions: {
                    Button("New List") { askName = true }.buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            }
            if searching && lists.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
            ForEach(lists) { l in
                NavigationLink(value: BookListRoute(id: l.id)) {
                    BookListRow(list: l, books: model.library.books(in: l))
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { deleting = l } label: { Label("Delete", systemImage: "trash") }
                    Button { renaming = l; name = l.name } label: { Label("Rename", systemImage: "pencil") }
                        .tint(.orange)
                }
                .contextMenu {
                    Button { renaming = l; name = l.name } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) { deleting = l } label: { Label("Delete", systemImage: "trash") }
                }
            }
            // Reordering a filtered list would move the wrong rows: only without a search.
            .onMove(perform: searching ? nil : { from, to in model.moveLists(from: from, to: to) })
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(lists.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if !model.library.lists.isEmpty { EditButton() }
            }
            ToolbarItem(placement: .bottomBar) {
                Button { askName = true } label: { Label("New List", systemImage: "plus") }
            }
        }
        .navigationDestination(for: BookListRoute.self) { route in
            BookListDetailView(listId: route.id, open: open, addNew: addNew)
        }
        .alert("New List", isPresented: $askName) {
            TextField("Name", text: $name)
            Button("Create") {
                model.createList(name)
                name = ""
            }
            Button("Cancel", role: .cancel) { name = "" }
        }
        .alert("Rename List", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") {
                if let l = renaming { model.renameList(l, name) }
                renaming = nil
                name = ""
            }
            Button("Cancel", role: .cancel) { renaming = nil; name = "" }
        }
        .confirmationDialog("Delete this list?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { l in
            Button("Delete “\(l.name)”", role: .destructive) { model.deleteList(l) }
        } message: { _ in
            Text("The books stay in the library.")
        }
    }
}

struct BookListRow: View {
    let list: BookList
    let books: [Book]

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(list.name).font(.headline)
                Text("\(books.count) book\(books.count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: -10) {
                ForEach(books.prefix(4)) { b in
                    BookCoverView(book: b, maxPixel: 120, cornerRadius: 4)
                        .frame(width: 36, height: 54)
                        .shadow(color: .black.opacity(0.2), radius: 2, x: -1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// A list's books in list order; add books, remove them and change their order.
struct BookListDetailView: View {
    let listId: String
    let open: (Book) -> Void
    let addNew: (String) -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var showAdd = false
    @State private var arranging = false

    var body: some View {
        let model = env.books
        Group {
            if let list = model.library.lists.first(where: { $0.id == listId }) {
                let books = model.library.books(in: list)
                Group {
                    if arranging {
                        List {
                            ForEach(books) { b in
                                HStack(spacing: 12) {
                                    BookCoverView(book: b, maxPixel: 120, cornerRadius: 4).frame(width: 34, height: 51)
                                    VStack(alignment: .leading) {
                                        Text(b.title).font(.subheadline.weight(.semibold))
                                        Text(b.firstAuthor).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .onMove { from, to in model.moveBooks(in: list, from: from, to: to) }
                            .onDelete { offsets in model.remove(offsets.map { books[$0].id }, from: list) }
                        }
                        .environment(\.editMode, .constant(.active))
                    } else if books.isEmpty {
                        ContentUnavailableView {
                            Label("Empty List", systemImage: "books.vertical")
                        } actions: {
                            Button("Add Books") { showAdd = true }.buttonStyle(.borderedProminent)
                        }
                    } else {
                        ScrollView {
                            MediaGrid(.count(model.columns), rowSpacing: model.showLabels ? 18 : nil) {
                                ForEach(books) { b in
                                    Button { open(b) } label: {
                                        BookCard(book: b, showLabels: model.showLabels, columns: model.columns)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) { model.remove([b.id], from: list) } label: {
                                            Label("Remove from List", systemImage: "minus.circle")
                                        }
                                    }
                                }
                            }
                            .padding(MediaLayout.margin)
                        }
                        .background(Color(.systemGroupedBackground))
                    }
                }
                .navigationTitle(list.name)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { showAdd = true } label: { Label("Add Books from Library", systemImage: "plus") }
                            Button { addNew(list.id) } label: { Label("New Book in This List", systemImage: "square.and.pencil") }
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if !books.isEmpty {
                            Button(arranging ? "Done" : "Arrange") { arranging.toggle() }
                        }
                    }
                }
                .sheet(isPresented: $showAdd) {
                    BookPickerSheet(list: list)
                }
            } else {
                ContentUnavailableView("List Deleted", systemImage: "list.bullet")
            }
        }
    }
}

/// "+ Add": a checkbox per book not yet in the list, then "Add Selected".
struct BookPickerSheet: View {
    let list: BookList
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String] = []
    @State private var query = ""

    var body: some View {
        let model = env.books
        let candidates = BookQuery.sort(BookQuery.search(model.library.books.filter { !list.bookIds.contains($0.id) }, query), .title)
        NavigationStack {
            List {
                PageSearchSection(grouped: true)
                ForEach(candidates) { b in
                    Button {
                        if let i = selected.firstIndex(of: b.id) { selected.remove(at: i) } else { selected.append(b.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected.contains(b.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(b.id) ? Color.accentColor : Color.secondary)
                                .font(.title3)
                            BookCoverView(book: b, maxPixel: 120, cornerRadius: 4).frame(width: 34, height: 51)
                            VStack(alignment: .leading) {
                                Text(b.title).foregroundStyle(.primary)
                                Text(b.firstAuthor).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "Every Book Is in This List" : "No Results", systemImage: "books.vertical")
                        .allowsHitTesting(false) // the field is under it, in the list
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .contentSearchable(text: $query, prompt: "Search")
            .navigationTitle("Add to \(list.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "Add" : "Add \(selected.count)") {
                        model.add(selected, to: list)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
    }
}
