import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NowfrogCore

/// The game sheet of the web app as a page: cover, status, rating, save, actions, details, times, summary,
/// notes, lists, screenshots and the game's activity.
struct GameDetailView: View {
    let gameId: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editing: GameEditorTarget?
    @State private var confirmDelete = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    /// One file importer for both (two `.fileImporter`s on one view conflict).
    @State private var importing = false
    @State private var importMode: GameImport = .images
    @State private var confirmRemoveSave = false
    @State private var logSession = false
    @State private var lightbox: GameLightboxTarget?
    @State private var shareFile: GameSharedFile?
    @State private var downloading = false
    @State private var rating: Double = 0
    @State private var events: [ActivityEvent] = []
    @State private var eventsLoaded = false

    var body: some View {
        if let game = env.games.game(gameId) {
            page(game)
        } else {
            ContentUnavailableView("Game not found", systemImage: "gamecontroller", description: Text("It was deleted."))
        }
    }

    private static let activityRows = 30

    private func page(_ game: GameRecord) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                GameDetailHeader(game: game)
                GameStatusSwitcher(status: game.status) { env.games.setStatus(game.id, $0) }
                GameRatingPicker(rating: $rating, size: 28)
                    .padding(.horizontal, 24)
                actions(game)
                saveSection(game)
                if eventsLoaded {
                    GamePlayTimeCard(gameId: game.id, events: events) { logSession = true }
                }
                GameDetailInfo(game: game)
                screenshotsSection(game)
                activitySection
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(game.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    env.games.setFavorite(game.id, !game.favorite)
                } label: {
                    Image(systemName: game.favorite ? "heart.fill" : "heart")
                        .foregroundStyle(game.favorite ? Color.red : Color.primary)
                }
                .accessibilityLabel(game.favorite ? "Remove from favourites" : "Add to favourites")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = .edit(game) }
            }
        }
        .task(id: game.id) { rating = game.rating }
        .task(id: GameActivityKey(ts: game.ts, revision: env.games.activityRevision)) {
            events = await env.games.activity(for: game.id)
            eventsLoaded = true
        }
        .task(id: rating) {
            // Commit a moment after the finger stops sliding.
            guard rating != (env.games.game(gameId)?.rating ?? 0) else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            env.games.setRating(gameId, rating)
        }
        .sheet(item: $editing) { GameEditorView(target: $0) }
        .sheet(isPresented: $logSession) { LogSessionSheet(title: game.title, gameId: game.id) }
        .fullScreenCover(item: $lightbox) { target in
            GameScreenshotLightbox(shots: target.shots, start: target.index)
        }
        .confirmationDialog("Delete this game permanently?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                env.games.delete(game.id)
                dismiss()
            }
        } message: {
            Text("Its cover, screenshots and save are deleted from HalfFrog too.")
        }
        .confirmationDialog("Remove the save file?", isPresented: $confirmRemoveSave, titleVisibility: .visible) {
            Button("Remove Save", role: .destructive) { env.games.removeSave(game.id) }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 30, matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var datas: [Data] = []
                for item in items {
                    if let d = try? await item.loadTransferable(type: Data.self) { datas.append(d) }
                }
                await env.games.addScreenshots(datas, to: game.id)
            }
        }
        .fileImporter(isPresented: $importing,
                      // A save is any file: emulators write .sav, .srm, .state…; GamesModel zips what is not a ZIP.
                      allowedContentTypes: importMode == .save ? [.item] : [.image],
                      allowsMultipleSelection: importMode == .images) { result in
            let mode = importMode
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task {
                if mode == .save {
                    await env.games.attachSave(from: urls[0], to: game.id)
                    return
                }
                var datas: [Data] = []
                for url in urls {
                    let ok = url.startAccessingSecurityScopedResource()
                    if let d = try? Data(contentsOf: url) { datas.append(d) }
                    if ok { url.stopAccessingSecurityScopedResource() }
                }
                await env.games.addScreenshots(datas, to: game.id)
            }
        }
        .sheet(item: $shareFile) { file in
            GameShareSheet(items: [file.url])
        }
    }

    private func actions(_ game: GameRecord) -> some View {
        HStack(spacing: 10) {
            GameDetailAction(title: "Log Session", symbol: "timer") { logSession = true }
            Menu {
                Button {
                    pickingPhotos = true
                } label: {
                    Label("From Photos", systemImage: "photo.on.rectangle")
                }
                Button {
                    importMode = .images; importing = true
                } label: {
                    Label("From Files", systemImage: "folder")
                }
            } label: {
                GameDetailActionLabel(title: "Screenshot", symbol: "camera.viewfinder")
            }
            .buttonStyle(.plain)
            GameDetailAction(title: game.hidden ? "Unhide" : "Hide", symbol: game.hidden ? "eye" : "eye.slash") {
                env.games.setHidden(game.id, !game.hidden)
            }
            GameDetailAction(title: "Delete", symbol: "trash", role: .destructive) { confirmDelete = true }
        }
    }

    @ViewBuilder private func saveSection(_ game: GameRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Save File", systemImage: "externaldrive").font(.headline)
            if !game.saveFile.isEmpty {
                Text(game.saveFile).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    Button {
                        Task {
                            downloading = true
                            shareFile = await env.games.downloadSave(game).map(GameSharedFile.init)
                            downloading = false
                        }
                    } label: {
                        if downloading { ProgressView() } else { Label("Download", systemImage: "arrow.down.circle") }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GamesPalette.accent)
                    Button {
                        importMode = .save; importing = true
                    } label: {
                        Label("Replace", systemImage: "arrow.up.circle")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button(role: .destructive) {
                        confirmRemoveSave = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Remove save")
                }
            } else {
                Button {
                    importMode = .save; importing = true
                } label: {
                    Label("Upload Save", systemImage: "arrow.up.circle")
                }
                .buttonStyle(.bordered)
            }
        }
        .card()
    }

    @ViewBuilder private func screenshotsSection(_ game: GameRecord) -> some View {
        let shots = env.games.screenshots(for: game.id)
        if !shots.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Screenshots (\(shots.count))").font(.headline)
                MediaGrid(.count(3), spacing: 6) {
                    ForEach(Array(shots.enumerated()), id: \.element.filename) { i, shot in
                        Button {
                            lightbox = GameLightboxTarget(shots: shots, index: i)
                        } label: {
                            ScreenshotThumbView(shot: shot, px: 300)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                env.games.deleteScreenshot(shot.filename)
                            } label: {
                                Label("Delete Screenshot", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .card()
        }
    }

    @ViewBuilder private var activitySection: some View {
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Activity").font(.headline)
                    Spacer()
                    if events.count > Self.activityRows {
                        NavigationLink("See All") { GameActivityView(gameId: gameId) }
                            .font(.subheadline).tint(GamesPalette.accent)
                    }
                }
                ForEach(events.prefix(Self.activityRows)) { GameActivityRow(event: $0) }
            }
            .card()
        }
    }
}

struct GameLightboxTarget: Identifiable {
    let shots: [GameScreenshot]
    let index: Int
    var id: String { "\(shots.first?.gameId ?? "")#\(index)" }
}

enum GameImport { case save, images }

/// A file to share (a downloaded save or screenshot, an export).
struct GameSharedFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct GameDetailAction: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            GameDetailActionLabel(title: title, symbol: symbol, destructive: role == .destructive)
        }
        .buttonStyle(.plain)
    }
}

struct GameDetailActionLabel: View {
    let title: String
    let symbol: String
    var destructive = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
            Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(destructive ? Color.red : GamesPalette.accent)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct GameDetailHeader: View {
    let game: GameRecord

    var body: some View {
        VStack(spacing: 10) {
            GameCoverView(game: game, px: 900, corner: 16)
                .frame(width: 190)
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            Text(game.title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            HStack(spacing: 6) {
                if !game.platform.isEmpty { Text(game.platform) }
                if !game.developer.isEmpty { Text("·"); Text(game.developer).foregroundStyle(GamesPalette.accent) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

/// Details, How Long To Beat, summary, notes and lists.
struct GameDetailInfo: View {
    let game: GameRecord
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        VStack(spacing: 14) {
            details
            hltb
            if !game.summary.isEmpty { textCard("Summary", game.summary) }
            // The web kept notes but never showed them.
            if !game.notes.isEmpty { textCard("Notes", game.notes) }
            tagsCard
        }
    }

    private var rows: [(String, String)] {
        var r: [(String, String)] = []
        if !game.publisher.isEmpty { r.append(("Publisher", game.publisher)) }
        if let d = date(game.releaseDate) { r.append(("Release", d)) } else if game.releaseYear > 0 { r.append(("Year", String(game.releaseYear))) }
        if !game.genres.isEmpty { r.append(("Genres", game.genres.joined(separator: ", "))) }
        if !game.format.isEmpty { r.append(("Format", game.format)) }
        if let d = date(game.addedDate) { r.append(("Added", d)) }
        if let d = date(game.startedDate) { r.append(("Started", d)) }
        if let d = date(game.completedDate) {
            r.append(("Completed", game.completedDateEstimated ? "≈ " + monthOnly(game.completedDate) : d))
        }
        return r
    }

    private func date(_ s: String) -> String? {
        GameFormat.parseDay(s, calendar: env.games.calendar).map { $0.formatted(.dateTime.day().month(.abbreviated).year()) }
    }

    private func monthOnly(_ s: String) -> String {
        GameFormat.parseDay(s, calendar: env.games.calendar).map { $0.formatted(.dateTime.month(.wide).year()) } ?? s
    }

    @ViewBuilder private var details: some View {
        let list = rows
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Details").font(.headline).padding(.bottom, 8)
                ForEach(list, id: \.0) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.0).foregroundStyle(.secondary)
                        Spacer(minLength: 16)
                        Text(row.1).multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 6)
                    if row.0 != list.last?.0 { Divider() }
                }
            }
            .card()
        }
    }

    @ViewBuilder private var hltb: some View {
        if let p = game.playtime {
            VStack(alignment: .leading, spacing: 10) {
                Text("How Long To Beat").font(.headline)
                HStack(spacing: 8) {
                    hltbTile("Story", p.story)
                    hltbTile("+ Sides", p.storySides)
                    hltbTile("100%", p.completionist)
                }
                Text("Expected hours (IGDB), not time played.").font(.caption).foregroundStyle(.secondary)
            }
            .card()
        }
    }

    private func hltbTile(_ title: String, _ hours: Int?) -> some View {
        VStack(spacing: 2) {
            Text((hours ?? 0) > 0 ? "\(hours!) h" : "–").font(.title3.weight(.bold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func textCard(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(text).font(.subheadline).textSelection(.enabled)
        }
        .card()
    }

    @ViewBuilder private var tagsCard: some View {
        let labels = game.tags.filter { !env.games.isTagHidden($0) }
        if !labels.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Lists").font(.headline)
                GameTagChips(labels: labels)
            }
            .card()
        }
    }
}

/// Wrapping chips.
struct GameTagChips: View {
    let labels: [String]

    var body: some View {
        GameChipLayout(spacing: 6) {
            ForEach(labels, id: \.self) { l in
                Text(l)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(GamesPalette.accent)
                    .background(GamesPalette.accent.opacity(0.14), in: Capsule())
            }
        }
    }
}

struct GameChipLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

enum GameActivityText {
    static func symbol(_ k: ActivityKind) -> String {
        switch k.rawValue {
        case "created": return "plus.circle"
        case "started": return "play.circle"
        case "completed": return "checkmark.seal"
        case "shelved": return "tray"
        case "rated": return "star"
        case "played": return "timer"
        case "deleted": return "trash"
        default: return "pencil"
        }
    }

    static func line(_ e: ActivityEvent) -> String {
        let v = e.value.map { NSDecimalNumber(decimal: $0).doubleValue } ?? 0
        switch e.kind.rawValue {
        case "created": return "Added"
        case "started": return "Started playing"
        case "completed": return "Completed"
        case "shelved": return "Back to the backlog"
        case "rated": return "Rated \(GameFormat.ratingText(v))"
        case "played": return "Played \(GameStats.durationText(Int(v)))"
        case "deleted": return "Deleted"
        default: return "Edited"
        }
    }
}

/// "Log session": minutes actually played (for the stats), today or another day. Also corrects a logged one.
struct LogSessionSheet: View {
    let title: String
    let gameId: String
    let editing: ActivityEvent?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var minutes: Int
    @State private var date: Date

    init(title: String, gameId: String, editing: ActivityEvent? = nil) {
        self.title = title
        self.gameId = gameId
        self.editing = editing
        _minutes = State(initialValue: editing.map(GameStats.minutes) ?? 60)
        _date = State(initialValue: editing?.at ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $minutes, in: 5...1440, step: 5) {
                        Text(GameStats.durationText(minutes)).font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { m in
                                Button(GameStats.durationText(m)) { minutes = m }
                                    .buttonStyle(.bordered)
                                    .tint(minutes == m ? GamesPalette.accent : .secondary)
                            }
                        }
                    }
                } header: {
                    Text("How long")
                }
                Section {
                    DatePicker("When", selection: $date, in: ...Date())
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "Log" : "Save") {
                        if let editing {
                            env.games.updateSession(editing.id, minutes: minutes, at: date)
                        } else {
                            env.games.logSession(gameId, minutes: minutes, at: date)
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// UIActivityViewController for a downloaded save or an export.
struct GameShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
