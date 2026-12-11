import SwiftUI
import NowfrogCore

enum JournalMode: String, CaseIterable, Identifiable {
    case timeline = "Entries", calendar = "Calendar", tags = "Tags", insights = "Insights"
    var id: String { rawValue }
}

enum JournalSheet: Identifiable {
    case new
    case read(UUID)
    case edit(JournalEntry)
    case settings

    var id: String {
        switch self {
        case .new: return "new"
        case .read(let id): return "read-\(id.uuidString)"
        case .edit(let e): return "edit-\(e.id.uuidString)"
        case .settings: return "settings"
        }
    }
}

/// The Journal section. Asks for Face ID / the passcode every time it appears and after the app was in the
/// background; covered by a blur whenever the app is not active (app switcher). Its pages open as sheets, never
/// pushed, so reading an entry is not "leaving" the Journal.
struct JournalView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let model = env.journal
        ZStack {
            if model.isUnlocked {
                JournalContent()
            } else {
                JournalLockedView()
            }
            if scenePhase != .active {
                JournalPrivacyCover()
            }
        }
        .onAppear { model.opened() }
        .onDisappear { model.closed() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.backgrounded() }
        }
    }
}

/// Covers a Journal screen (sheets included) whenever the app is not active, so the app switcher shows nothing.
struct JournalPrivate: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.overlay {
            if scenePhase != .active { JournalPrivacyCover() }
        }
    }
}

extension View {
    func journalPrivate() -> some View { modifier(JournalPrivate()) }
}

struct JournalPrivacyCover: View {
    var body: some View {
        Rectangle()
            .fill(.ultraThickMaterial)
            .overlay {
                Image(systemName: "lock.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
            }
            .ignoresSafeArea()
    }
}

struct JournalLockedView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let model = env.journal
        VStack(spacing: 16) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 48))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0x6fb6ff), Color(hex: 0x1b4f8a)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("Journal is locked")
                .font(.title2.bold())
            if let message = model.lockMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await model.unlock() }
            } label: {
                Label("Unlock", systemImage: "faceid")
            }
            .buttonStyle(.glassProminent)
            .disabled(model.authenticating)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            // Ask straight away when the Journal shows.
            if scenePhase == .active { await model.unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from the background: ask again. Not after a cancelled prompt (that is only "inactive").
            if phase == .active, model.promptWhenActive {
                model.promptWhenActive = false
                Task { await model.unlock() }
            }
        }
    }
}

struct JournalContent: View {
    @Environment(AppEnvironment.self) private var env
    @State private var mode: JournalMode = .timeline
    @State private var query = ""
    @State private var filter: JournalFilter = .all
    @State private var sheet: JournalSheet?
    @State private var deleting: JournalEntry?

    var body: some View {
        let model = env.journal
        // The page switcher is each page's first row, not a fixed row above it: a row pinned over a large-title
        // list made the content jump while the title collapsed (see `SectionPagePicker`).
        Group {
            switch mode {
            case .timeline:
                timeline(model)
            case .calendar:
                JournalCalendarView(open: { sheet = .read($0) }, onTag: showTag, pagePicker: $mode)
            case .tags:
                JournalTagsView(select: showTag, pagePicker: $mode)
            case .insights:
                JournalInsightsView(pagePicker: $mode)
            }
        }
        // One plain background everywhere, entries with or without media alike.
        .background(Color(.systemBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $filter) {
                        Label("All Entries", systemImage: "book").tag(JournalFilter.all)
                        Label("Bookmarked", systemImage: "bookmark").tag(JournalFilter.bookmarked)
                        Label("Photos", systemImage: "photo").tag(JournalFilter.photos)
                        Label("Recordings", systemImage: "waveform").tag(JournalFilter.audio)
                        Label("Places", systemImage: "mappin.and.ellipse").tag(JournalFilter.places)
                        let tags = JournalQuery.allTags(model.entries)
                        if !tags.isEmpty {
                            Section("Tags") {
                                ForEach(tags, id: \.self) { Label($0, systemImage: "number").tag(JournalFilter.tag($0)) }
                            }
                        }
                    }
                    Divider()
                    Button { sheet = .settings } label: { Label("Journal Settings", systemImage: "gearshape") }
                } label: {
                    Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter and settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { sheet = .new } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New Entry")
            }
        }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .new: JournalEditorView(entry: nil)
                case .edit(let e): JournalEditorView(entry: e)
                case .read(let id): JournalReaderView(id: id, onTag: showTag)
                case .settings: JournalSettingsView()
                }
            }
            .journalPrivate()
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { e in
            Button("Delete Entry", role: .destructive) { model.delete(e) }
        } message: { _ in
            Text("It moves to Journal/.trash in Files.")
        }
        .alert("Journal", isPresented: Binding(get: { model.hasError }, set: { model.hasError = $0 })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// Shows the entries carrying `tag` (from the Tags page, a tag chip or a hashtag in a text).
    private func showTag(_ tag: String) {
        sheet = nil
        query = ""
        filter = .tag(tag)
        mode = .timeline
    }

    @ViewBuilder
    private func timeline(_ model: JournalModel) -> some View {
        let shown = JournalQuery.search(JournalQuery.filter(model.entries, filter), query)
        let months = JournalQuery.byMonth(shown, calendar: model.calendar)
        List {
            ListPagePickerSection(title: "View", selection: $mode)
            Section {
                JournalSearchField(text: $query)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                if case .tag(let tag) = filter {
                    HStack(spacing: 8) {
                        Label(tag, systemImage: "number")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("\(shown.count) \(shown.count == 1 ? "entry" : "entries")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button { filter = .all } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Show all entries")
                    }
                    .listRowSeparator(.hidden)
                }
            }
            if model.entries.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("Start Your Journal", systemImage: "book.closed")
                    } description: {
                        Text("Write about your day, add photos, a recording, where you were and how you felt. Only you can open it.")
                    } actions: {
                        Button("New Entry") { sheet = .new }
                            .buttonStyle(.glassProminent)
                    }
                }
                .listRowBackground(Color.clear)
            } else if shown.isEmpty {
                Section {
                    ContentUnavailableView.search(text: query)
                }
                .listRowBackground(Color.clear)
            }
            ForEach(months) { month in
                Section(month.month.formatted(.dateTime.month(.wide).year())) {
                    ForEach(month.entries) { e in
                        JournalEntryCard(entry: e, onTag: showTag)
                            .onTapGesture { sheet = .read(e.id) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { sheet = .read(e.id) }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { deleting = e } label: { Label("Delete", systemImage: "trash") }
                                Button { sheet = .edit(e) } label: { Label("Edit", systemImage: "pencil") }
                                    .tint(.blue)
                            }
                            .swipeActions(edge: .leading) {
                                Button { model.setBookmarked(e, !e.bookmarked) } label: {
                                    Label(e.bookmarked ? "Remove Bookmark" : "Bookmark",
                                          systemImage: e.bookmarked ? "bookmark.slash" : "bookmark")
                                }
                                .tint(.orange)
                            }
                            .contextMenu {
                                Button { sheet = .edit(e) } label: { Label("Edit", systemImage: "pencil") }
                                Button { model.setBookmarked(e, !e.bookmarked) } label: {
                                    Label(e.bookmarked ? "Remove Bookmark" : "Bookmark", systemImage: "bookmark")
                                }
                                Button(role: .destructive) { deleting = e } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct JournalSearchField: View {
    @Binding var text: String
    var prompt = "Search your Journal"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.vertical, 4)
    }
}

/// One entry in the timeline: first photo, title, opening lines, date and the little badges.
struct JournalEntryCard: View {
    let entry: JournalEntry
    /// Tapping a tag chip shows that tag's entries; nil leaves the chips plain.
    var onTag: ((String) -> Void)?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let mood = entry.mood { Text(mood.emoji).font(.caption) }
                    if entry.bookmarked {
                        Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(.orange)
                    }
                }
                if !entry.title.isEmpty {
                    Text(entry.title).font(.headline).lineLimit(2)
                }
                if !entry.text.isEmpty {
                    Text(entry.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
                JournalBadges(entry: entry)
                JournalTagRow(tags: entry.allTags, action: onTag)
            }
            Spacer(minLength: 0)
            if let photo = entry.attachments.first(where: { $0.kind == .photo }) {
                JournalThumbnail(entryID: entry.id, attachment: photo)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct JournalBadges: View {
    let entry: JournalEntry

    var body: some View {
        let photos = entry.attachments(.photo).count + entry.attachments(.video).count
        let audio = entry.attachments(.audio).count
        if entry.location != nil || entry.weather != nil || photos > 0 || audio > 0 {
            HStack(spacing: 10) {
                if let place = entry.location?.name {
                    Label(place, systemImage: "mappin").lineLimit(1)
                }
                if let w = entry.weather {
                    Label(w.temperatureC.formatted(.number.precision(.fractionLength(0))) + "°", systemImage: w.symbol)
                }
                if photos > 0 { Label("\(photos)", systemImage: "photo") }
                if audio > 0 { Label("\(audio)", systemImage: "waveform") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
    }
}
