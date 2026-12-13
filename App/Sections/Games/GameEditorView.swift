import SwiftUI
import PhotosUI
import NowfrogCore

/// Add or edit a game (the web's modal): IGDB search fills the fields, everything stays editable.
struct GameEditorView: View {
    let target: GameEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var draft: GameRecord
    @State private var genresText = ""
    @State private var yearText = ""
    @State private var story = ""
    @State private var sides = ""
    @State private var full = ""
    @State private var rating: Double = 0
    @State private var hasCompletedDate = false
    @State private var completedDate = Date()
    @State private var hasStartedDate = false
    @State private var startedDate = Date()
    @State private var platformChoice = ""
    @State private var customPlatform = ""
    @State private var showIGDB = false
    @State private var coverPhoto: PhotosPickerItem?
    @State private var coverData: Data?
    @State private var coverURLText = ""
    @State private var duplicate: GameRecord?
    @State private var confirmDuplicate = false
    @State private var saving = false
    @State private var fieldsLoaded = false

    private static let other = "Other…"

    init(target: GameEditorTarget) {
        self.target = target
        let base: GameRecord
        switch target {
        case .new: base = GameRecord.new(id: "", title: "", nowMs: 0, today: "")
        case .edit(let g): base = g
        }
        _draft = State(initialValue: base)
    }

    private var isNew: Bool { if case .new = target { return true } else { return false } }

    var body: some View {
        NavigationStack {
            Form {
                if isNew {
                    Section {
                        Button {
                            showIGDB = true
                        } label: {
                            Label("Search IGDB", systemImage: "magnifyingglass")
                        }
                    } footer: {
                        Text("Fills title, cover, platform, developer, genres, release date, summary and play times.")
                    }
                }
                Section("Game") {
                    TextField("Title", text: $draft.title)
                    platformPicker
                    Picker("Status", selection: $draft.status) {
                        ForEach(GameStatus.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rating").font(.subheadline).foregroundStyle(.secondary)
                        GameRatingPicker(rating: $rating, size: 26)
                    }
                    .padding(.vertical, 4)
                    Toggle("Favourite", isOn: $draft.favorite)
                }
                coverSection
                Section("Dates") {
                    Toggle("Started", isOn: $hasStartedDate)
                    if hasStartedDate {
                        DatePicker("Started on", selection: $startedDate, displayedComponents: .date)
                    }
                    Toggle("Completed", isOn: $hasCompletedDate)
                    if hasCompletedDate {
                        DatePicker("Completed on", selection: $completedDate, displayedComponents: .date)
                        Toggle("Approximate date", isOn: $draft.completedDateEstimated)
                    }
                }
                Section("Details") {
                    TextField("Developer", text: $draft.developer)
                    TextField("Publisher", text: $draft.publisher)
                    TextField("Release year", text: $yearText).keyboardType(.numberPad)
                    TextField("Genres (comma separated)", text: $genresText)
                    Picker("Format", selection: $draft.format) {
                        Text("Not set").tag("")
                        Text("Digital").tag("Digital")
                        Text("Physical").tag("Physical")
                        if !["", "Digital", "Physical"].contains(draft.format) { Text(draft.format).tag(draft.format) }
                    }
                }
                Section {
                    HStack {
                        hoursField("Story", $story)
                        hoursField("+ Sides", $sides)
                        hoursField("100%", $full)
                    }
                } header: {
                    Text("How Long To Beat (hours)")
                }
                tagsSection
                Section("Summary") {
                    TextField("Summary", text: $draft.summary, axis: .vertical).lineLimit(3...10)
                }
                Section("Notes") {
                    TextField("Your notes", text: $draft.notes, axis: .vertical).lineLimit(3...10)
                }
            }
            .navigationTitle(isNew ? "Add Game" : "Edit Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { attemptSave() }
                        .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
            .sheet(isPresented: $showIGDB) {
                IGDBSearchView(initial: draft.title) { picked in apply(picked) }
            }
            .alert("Already in your collection", isPresented: $confirmDuplicate) {
                Button("Add Anyway") { Task { await save() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(duplicate?.title ?? "") (\(duplicate?.platform ?? "")) is already there.")
            }
            .onChange(of: coverPhoto) { _, item in
                guard let item else { return }
                Task { coverData = try? await item.loadTransferable(type: Data.self) }
            }
            .onAppear {
                guard !fieldsLoaded else { return }
                fieldsLoaded = true
                loadFields()
            }
        }
    }

    // MARK: Pieces

    private var platformOptions: [String] {
        var list = GameQuery.platformChoices(env.games.games)
        for p in GameQuery.webPlatforms where !list.contains(p) { list.append(p) }
        return list
    }

    @ViewBuilder private var platformPicker: some View {
        Picker("Platform", selection: $platformChoice) {
            ForEach(platformOptions, id: \.self) { Text($0).tag($0) }
            Text(Self.other).tag(Self.other)
        }
        if platformChoice == Self.other {
            TextField("Platform name", text: $customPlatform)
        }
    }

    private func hoursField(_ title: String, _ text: Binding<String>) -> some View {
        VStack(spacing: 2) {
            TextField("–", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title3.weight(.semibold))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var coverSection: some View {
        Section("Cover") {
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if let coverData, let img = UIImage(data: coverData) {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 84, height: 126)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        GameCoverView(game: previewRecord, px: 260, corner: 8).frame(width: 84)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    PhotosPicker(selection: $coverPhoto, matching: .images) {
                        Label("Choose Photo", systemImage: "photo")
                    }
                    if coverData != nil {
                        Button("Use the Online Cover", role: .destructive) { coverData = nil; coverPhoto = nil }
                    }
                }
                .padding(.top, 6)
            }
            TextField("Cover image URL (https)", text: $coverURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private var previewRecord: GameRecord {
        var g = draft
        g.coverUrl = coverURLText.trimmingCharacters(in: .whitespaces)
        return g
    }

    @ViewBuilder private var tagsSection: some View {
        let all = env.games.tags.sorted { $0.label.localizedLowercase < $1.label.localizedLowercase }
        Section {
            if all.isEmpty {
                Text("Create lists in Games Settings.").foregroundStyle(.secondary)
            }
            ForEach(all) { tag in
                Button {
                    toggleTag(tag.label)
                } label: {
                    HStack {
                        Text(tag.label).foregroundStyle(.primary)
                        if tag.hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
                        Spacer()
                        if draft.tags.contains(tag.label) {
                            Image(systemName: "checkmark").foregroundStyle(GamesPalette.accent)
                        }
                    }
                }
            }
        } header: {
            Text("Lists")
        }
    }

    private func toggleTag(_ label: String) {
        var t = draft.tags
        if let i = t.firstIndex(of: label) { t.remove(at: i) } else { t.append(label) }
        draft.tags = t
    }

    // MARK: Fields <-> record

    private func loadFields() {
        let cal = env.games.calendar
        genresText = draft.genres.joined(separator: ", ")
        yearText = draft.releaseYear > 0 ? String(draft.releaseYear) : ""
        let p = draft.playtime
        story = p?.story.map(String.init) ?? ""
        sides = p?.storySides.map(String.init) ?? ""
        full = p?.completionist.map(String.init) ?? ""
        rating = draft.rating
        if let d = GameFormat.parseDay(draft.completedDate, calendar: cal) { hasCompletedDate = true; completedDate = d }
        if let d = GameFormat.parseDay(draft.startedDate, calendar: cal) { hasStartedDate = true; startedDate = d }
        coverURLText = draft.coverUrl
        let options = platformOptions
        if draft.platform.isEmpty {
            platformChoice = options.first ?? "PC"
        } else if options.contains(draft.platform) {
            platformChoice = draft.platform
        } else {
            platformChoice = Self.other
            customPlatform = draft.platform
        }
    }

    private func apply(_ igdb: IGDBGame) {
        var g = draft
        igdb.apply(to: &g)
        igdb.applyTimeToBeat(to: &g)
        draft = g
        loadFields()
    }

    private func collect() -> GameRecord {
        let cal = env.games.calendar
        var g = draft
        g.title = g.title.trimmingCharacters(in: .whitespaces)
        g.platform = platformChoice == Self.other ? customPlatform.trimmingCharacters(in: .whitespaces) : platformChoice
        g.genres = genresText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        g.releaseYear = Int(yearText.trimmingCharacters(in: .whitespaces)) ?? 0
        g.rating = rating
        let p = GamePlaytime(story: Int(story), storySides: Int(sides), completionist: Int(full))
        g.playtime = p.isEmpty ? nil : p
        g.completedDate = hasCompletedDate ? GameFormat.day(completedDate, calendar: cal) : ""
        if !hasCompletedDate { g.completedDateEstimated = false }
        g.startedDate = hasStartedDate ? GameFormat.day(startedDate, calendar: cal) : ""
        let url = coverURLText.trimmingCharacters(in: .whitespaces)
        if url.isEmpty || url.lowercased().hasPrefix("https://") { g.coverUrl = url }
        return g
    }

    private func attemptSave() {
        let g = collect()
        if let d = GameQuery.duplicate(of: g.title, in: env.games.games, excluding: isNew ? nil : g.id) {
            duplicate = d
            confirmDuplicate = true
            return
        }
        Task { await save() }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let g = collect()
        let cover = coverData
        if isNew {
            guard let created = await env.games.create(g) else { return }
            if let cover { await env.games.setCover(cover, for: created.id) }
        } else {
            guard await env.games.update(g) else { return }
            if let cover { await env.games.setCover(cover, for: g.id) }
        }
        dismiss()
    }
}

/// IGDB search through HalfFrog's Worker (the Twitch keys stay on the server).
struct IGDBSearchView: View {
    let initial: String
    let onPick: (IGDBGame) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [IGDBGame] = []
    @State private var searching = false
    @State private var message: String?
    @State private var loadingDetails: Int?

    var body: some View {
        NavigationStack {
            List {
                PageSearchSection(grouped: true)
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
                ForEach(results) { r in
                    Button {
                        Task { await pick(r) }
                    } label: {
                        HStack(spacing: 12) {
                            GameIGDBThumb(url: r.smallCoverURL)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name ?? "Untitled").font(.headline).foregroundStyle(.primary)
                                Text([r.year.map(String.init), r.platformNames.prefix(3).joined(separator: ", ")]
                                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if loadingDetails == r.id { ProgressView() }
                        }
                    }
                    .disabled(loadingDetails != nil)
                }
            }
            .listStyle(.insetGrouped)
            .overlay { if searching { ProgressView() } }
            .contentSearchable(text: $query, prompt: "Game title") { Task { await search() } }
            .navigationTitle("Search IGDB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                if query.isEmpty, !initial.isEmpty {
                    query = initial
                    await search()
                }
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return }
        searching = true
        message = nil
        defer { searching = false }
        do {
            results = try await env.games.igdbSearch(q)
            if results.isEmpty { message = "No games found." }
        } catch {
            results = []
            // Dossier bug 6: a failed search is not "no results".
            message = "Search failed: \(AppEnvironment.describe(error))"
        }
    }

    private func pick(_ r: IGDBGame) async {
        loadingDetails = r.id
        let details = await env.games.igdbDetails(r.id)
        loadingDetails = nil
        onPick(details ?? r)
        dismiss()
    }
}

struct GameIGDBThumb: View {
    let url: URL?
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(Color(.tertiarySystemFill))
            .frame(width: 44, height: 60)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .task(id: url) {
                guard let url else { return }
                image = await env.games.images.image(.remote(url), px: 120)
            }
    }
}
