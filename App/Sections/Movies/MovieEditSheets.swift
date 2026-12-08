import SwiftUI
import NowfrogCore

/// A 0–10 score in half points, or none (the web app took free text; nowfrog sends a clean number).
struct MovieRatingPicker: View {
    @Binding var rated: Bool
    @Binding var value: Double

    var body: some View {
        Toggle("Rated", isOn: $rated.animation())
        if rated {
            HStack(spacing: 14) {
                MovieRatingBadge(rating: MovieRating.text(value), large: true)
                    .frame(minWidth: 56)
                Slider(value: $value, in: 0...10, step: 0.5) { Text("Rating") }
            }
            .padding(.vertical, 4)
        }
    }
}

/// The year list for a watch on `date`: `seen_in_2026`.
private func seenSlug(for date: Date) -> String {
    "seen_in_\(Calendar.autoupdatingCurrent.component(.year, from: date))"
}

/// "Watched it": from the watchlist it moves the film (one step on the server); from another list it adds a watch
/// to a "seen" list. A missing year list (e.g. Seen In 2027) is created on the way.
struct MovieWatchedSheet: View {
    let movie: Movie
    let from: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var rated = false
    @State private var value = 7.0
    @State private var date = Date()

    private var model: MoviesModel { env.movies }
    private var isMove: Bool { model.catalog.list(from)?.kind == .watchlist }

    var body: some View {
        let catalog = model.catalog
        let yearSlug = seenSlug(for: date)
        let targets = targetLists(catalog)
        NavigationStack {
            Form {
                Section {
                    Picker("List", selection: $target) {
                        if catalog.list(yearSlug) == nil {
                            Text("\(MovieList.humanize(yearSlug)) (new)").tag(yearSlug)
                        }
                        ForEach(targets.filter { $0.slug != from }) { l in
                            Text(l.displayName).tag(l.slug)
                        }
                    }
                    DatePicker("Watched on", selection: $date, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text(isMove ? "It leaves the watchlist in the same step, so it can't get lost on the way."
                                : "It stays in \(catalog.list(from)?.displayName ?? "this list") too.")
                }
                Section("My Score") {
                    MovieRatingPicker(rated: $rated, value: $value)
                }
            }
            .navigationTitle(movie.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(catalog) }.disabled(target.isEmpty)
                }
            }
            .onAppear {
                if let r = MovieRating.value(movie.rating) {
                    rated = true
                    value = r
                }
                target = yearSlug != from ? yearSlug : (targets.first { $0.slug != from }?.slug ?? "")
            }
            .onChange(of: date) { old, new in
                // Follow the year when the user had the year list selected.
                if target == seenSlug(for: old) { target = seenSlug(for: new) }
            }
        }
    }

    /// Newest year first, then the collections, then the favourites.
    private func targetLists(_ catalog: MovieCatalog) -> [MovieList] {
        var lists: [MovieList] = Array(catalog.watchedLists.reversed())
        lists += catalog.collections
        if let f = catalog.favourites { lists.append(f) }
        return lists
    }

    private func save(_ catalog: MovieCatalog) {
        if catalog.list(target) == nil {
            let year = String(target.suffix(4))
            let color = MovieStats.yearColor(year) == MovieList.defaultColor
                ? MovieList.palette[(Int(year) ?? 0) % MovieList.palette.count] : MovieStats.yearColor(year)
            guard model.createList(name: MovieList.humanize(target), color: color,
                                   description: "The \(year) film diary.") != nil else { return }
        }
        let rating = rated ? MovieRating.text(value) : nil
        let day = MovieDates.string(date, calendar: .autoupdatingCurrent)
        if isMove {
            model.markWatched(movie, from: from, to: target, rating: rating, date: day)
        } else {
            model.add(movie, to: target, rating: rating, date: day)
        }
        dismiss()
    }
}

struct MovieRatingSheet: View {
    let movie: Movie
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var rated = true
    @State private var value = 7.0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MovieRatingPicker(rated: $rated, value: $value)
                } footer: {
                    Text("The score is the same in every list holding the film.")
                }
            }
            .navigationTitle("Rate \(movie.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        env.movies.setRating(movie, rated ? MovieRating.text(value) : nil)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let r = MovieRating.value(movie.rating) { value = r } else { rated = false }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The date the film went into this list (in a "seen" list: the day it was watched).
struct MovieDateSheet: View {
    let movie: Movie
    let list: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Date", selection: $date, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                if movie.addedDate != nil {
                    Button("Remove Date", role: .destructive) {
                        env.movies.setDate(movie, in: list, nil)
                        dismiss()
                    }
                }
            }
            .navigationTitle(env.movies.catalog.list(list)?.kind == .watched ? "Watched On" : "Added On")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        env.movies.setDate(movie, in: list, date)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let d = movie.addedDate.flatMap(MovieDates.date) { date = d }
            }
        }
    }
}

/// New list or edit: name, colour (the web palette) and description.
struct MovieListEditor: View {
    let list: MovieList?
    let onCreated: (String) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = MovieList.palette[0]
    @State private var description = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    if list == nil && !name.isEmpty {
                        LabeledContent("File", value: "\(MovieList.slug(fromName: name)).json")
                            .font(.footnote)
                    }
                } footer: {
                    if let list, list.kind != .collection {
                        Text("The list's file stays \(list.slug).json; the name is only what you see.")
                    }
                }
                Section("Colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 12) {
                        ForEach(MovieList.palette + [MovieList.defaultColor], id: \.self) { hex in
                            Button { color = hex } label: {
                                Circle().fill(Color(movieHex: hex)).frame(width: 34, height: 34)
                                    .overlay {
                                        if hex.caseInsensitiveCompare(color) == .orderedSame {
                                            Circle().strokeBorder(Color.primary.opacity(0.35), lineWidth: 3).padding(-5)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hex)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section("Description") {
                    TextField("Shown under the lists", text: $description, axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            .navigationTitle(list == nil ? "New List" : "Edit \(list!.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(list == nil ? "Create" : "Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty && list == nil)
                }
            }
            .onAppear {
                if let list {
                    name = list.name ?? list.displayName
                    color = list.color
                    description = list.description
                } else {
                    color = MovieList.palette.randomElement() ?? color
                }
            }
        }
    }

    private func save() {
        if let list {
            let newName = name.trimmingCharacters(in: .whitespaces)
            // Keep "no custom name" when the user left the automatic one.
            env.movies.updateList(list, name: newName == MovieList.humanize(list.slug) ? "" : newName, color: color,
                                  description: description)
            dismiss()
        } else if let slug = env.movies.createList(name: name, color: color, description: description) {
            onCreated(slug)
            dismiss()
        }
    }
}

/// Reorder lists (the order of Collections and of the website).
struct MovieListsManager: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var order: [MovieList] = []
    @State private var deleting: MovieList?

    var body: some View {
        NavigationStack {
            List {
                ForEach(order) { l in
                    HStack {
                        Circle().fill(Color(movieHex: l.color)).frame(width: 12, height: 12)
                        Text(l.displayName)
                        Spacer()
                        Text("\(env.movies.catalog.count(in: l.slug))").foregroundStyle(.secondary).monospacedDigit()
                        if l.isProtected { Image(systemName: "lock.fill").foregroundStyle(.secondary).font(.caption) }
                    }
                    .deleteDisabled(!l.canDelete)
                }
                .onMove { order.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { idx in deleting = idx.map { order[$0] }.first }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let slugs = order.map(\.slug)
                        if slugs != env.movies.catalog.lists.map(\.slug) { env.movies.reorderLists(slugs) }
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Delete \(deleting?.displayName ?? "list")?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete List", role: .destructive) {
                    if let l = deleting {
                        env.movies.deleteList(l)
                        order.removeAll { $0.slug == l.slug }
                    }
                    deleting = nil
                }
            }
            .onAppear { order = env.movies.catalog.lists }
        }
    }
}
