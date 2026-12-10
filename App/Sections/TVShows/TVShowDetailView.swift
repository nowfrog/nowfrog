import SwiftUI
import PhotosUI
import NowfrogCore

/// A show's page: details, follow, lists, share, cast, screenshots (shows in Seen), seasons and episodes.
struct TVShowDetailView: View {
    let id: ShowID
    /// An episode to open on (a search hit): its season is unfolded and scrolled to.
    var episode: EpisodeKey? = nil
    @State private var scrolledToEpisode = false
    @Environment(AppEnvironment.self) private var env
    @State private var fetched: ShowSnapshot?
    @State private var loadError: String?
    @State private var askPrevious: PreviousPrompt?
    @State private var openSeasons: Set<Int> = []
    @State private var showFullSummary = false
    @State private var ticks = 0

    struct PreviousPrompt: Identifiable {
        let episode: Episode
        let previous: [EpisodeKey]
        var id: String { episode.id }
    }

    var body: some View {
        let model = env.tvShows
        Group {
            if let show = model.show(id) ?? fetched {
                page(show, model)
            } else if let loadError {
                ContentUnavailableView {
                    Label("Can't Load the Show", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load(model) } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(model.show(id)?.name ?? fetched?.name ?? "")
        .sensoryFeedback(.success, trigger: ticks)
        .task(id: id) { await load(model) }
        .confirmationDialog("Mark all previous episodes as watched too?", isPresented: Binding(
            get: { askPrevious != nil }, set: { if !$0 { askPrevious = nil } }
        ), titleVisibility: .visible, presenting: askPrevious) { prompt in
            Button("Mark \(prompt.previous.count + 1) Episodes") { mark(prompt.episode, previous: prompt.previous, model) }
            Button("Only \(prompt.episode.key.code)") { mark(prompt.episode, previous: [], model) }
            Button("Cancel", role: .cancel) {}
        } message: { prompt in
            Text("\(prompt.previous.count) earlier episodes are not ticked. They are saved as watched without a date; only \(prompt.episode.key.code) gets today's date.")
        }
    }

    private func load(_ model: TVShowsModel) async {
        model.tick()
        loadError = nil
        if model.show(id) == nil && fetched == nil {
            do {
                fetched = try await model.fetchShow(id)
            } catch {
                loadError = AppEnvironment.describe(error)
                return
            }
        }
        if model.episodes[id.key] == nil || model.show(id) != nil {
            await model.loadEpisodes(id, force: false)
        }
        if openSeasons.isEmpty, let season = episode?.season ?? nextSeason(model) { openSeasons = [season] }
    }

    /// The season holding the next episode to watch (opened by default).
    private func nextSeason(_ model: TVShowsModel) -> Int? {
        let eps = model.episodes(for: id)
        if let e = TVSchedule.nextToWatch(eps, watched: model.watched(id), source: id.source, now: model.now, calendar: model.calendar) {
            return e.season
        }
        return eps.map(\.season).filter { $0 > 0 }.max()
    }

    private func mark(_ episode: Episode, previous: [EpisodeKey], _ model: TVShowsModel) {
        guard let show = model.show(id) ?? fetched else { return }
        ticks += 1
        model.markWatched(show, episode, previous: previous)
    }

    private func toggle(_ episode: Episode, _ model: TVShowsModel) {
        guard let show = model.show(id) ?? fetched else { return }
        if model.doc.isWatched(id, episode.key) {
            model.unwatch(show, episode)
            return
        }
        let before = TVSchedule.unwatchedBefore(episode.key, in: model.episodes(for: id), watched: model.watched(id))
        if before.isEmpty {
            mark(episode, previous: [], model)
        } else {
            askPrevious = PreviousPrompt(episode: episode, previous: before)
        }
    }

    // MARK: Page

    private func page(_ show: ShowSnapshot, _ model: TVShowsModel) -> some View {
        ScrollViewReader { proxy in
            scroller(show, model)
                .task(id: openSeasons) { await scrollToEpisode(proxy) }
        }
        .refreshable { await model.refreshShow(id) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.loadingShows.contains(id.key) {
                    ProgressView()
                } else {
                    Button {
                        Task { await model.refreshShow(id) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Show")
                }
            }
        }
    }

    private func scroller(_ show: ShowSnapshot, _ model: TVShowsModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(show, model)
                actions(show, model)
                if !show.plainSummary.isEmpty {
                    summary(show)
                }
                if !show.cast.isEmpty {
                    TVCastStrip(cast: show.cast)
                }
                if model.doc.lists(containing: id).contains("Seen") {
                    TVScreenshotsSection(id: id)
                }
                seasons(show, model)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
    }

    /// Once the episode's season is unfolded, brings its row to the middle of the screen (once).
    private func scrollToEpisode(_ proxy: ScrollViewProxy) async {
        guard let episode, !scrolledToEpisode, openSeasons.contains(episode.season) else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        scrolledToEpisode = true
        withAnimation { proxy.scrollTo(episode, anchor: .center) }
    }

    private func header(_ show: ShowSnapshot, _ model: TVShowsModel) -> some View {
        HStack(alignment: .top, spacing: 14) {
            TVPoster(url: show.image?.large, name: show.name, width: 110)
            VStack(alignment: .leading, spacing: 6) {
                Text(show.name).font(.title2.bold()).lineLimit(3)
                Text(show.metaLine).font(.subheadline).foregroundStyle(.secondary)
                let chips = show.genres + [show.status ?? "", show.country ?? ""].filter { !$0.isEmpty }
                if !chips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(chips, id: \.self) { TVChip(text: $0) } }
                    }
                }
                let eps = model.episodes(for: id)
                if let next = TVSchedule.nextLine(eps, source: id.source, now: model.now, calendar: model.calendar) {
                    Text(next).font(.caption.weight(.semibold)).foregroundStyle(Color(hex: 0x5856d6))
                }
                if let p = model.progress(id) {
                    ProgressView(value: p.fraction).tint(Color(hex: 0x34c759))
                    Text(p.label).font(.caption2).foregroundStyle(.secondary)
                }
                Text(id.source.displayName + (show.addedDate.map { " · added \($0)" } ?? ""))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.top, 8)
    }

    private func actions(_ show: ShowSnapshot, _ model: TVShowsModel) -> some View {
        let following = model.doc.isFollowed(id)
        let inLists = Set(model.doc.lists(containing: id))
        return HStack(spacing: 10) {
            Button {
                model.setFollowed(show, !following)
            } label: {
                Label(following ? "Following" : "Follow", systemImage: following ? "heart.fill" : "heart")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(following ? Color(hex: 0xaf52de) : Color(hex: 0x3d7bff))

            Menu {
                ForEach(model.doc.displayListNames, id: \.self) { list in
                    Button {
                        model.setInList(show, list, !inLists.contains(list))
                    } label: {
                        if inLists.contains(list) {
                            Label(list, systemImage: "checkmark")
                        } else {
                            Text(list)
                        }
                    }
                }
                if model.doc.lists["Seen"] == nil {
                    Button("Seen") { model.setInList(show, "Seen", true) }
                }
            } label: {
                Label(inLists.isEmpty ? "Add to List" : inLists.sorted().joined(separator: ", "), systemImage: "list.bullet")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            ShareLink(item: show.sourceURL ?? URL(string: "https://www.tvmaze.com")!,
                      subject: Text(show.name),
                      message: Text([show.name, show.year].compactMap { $0 }.joined(separator: " · "))) {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Share")
        }
    }

    private func summary(_ show: ShowSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(show.plainSummary)
                .font(.subheadline)
                .lineLimit(showFullSummary ? nil : 4)
                .onTapGesture { withAnimation { showFullSummary.toggle() } }
            if let link = show.sourceURL {
                Link("Open on \(id.source.displayName)", destination: link).font(.caption.weight(.semibold))
            }
        }
        .card()
    }

    // MARK: Seasons

    @ViewBuilder
    private func seasons(_ show: ShowSnapshot, _ model: TVShowsModel) -> some View {
        let eps = model.episodes(for: id)
        let watched = model.watched(id)
        if eps.isEmpty {
            HStack {
                if model.loadingShows.contains(id.key) {
                    ProgressView()
                    Text("Loading episodes…").foregroundStyle(.secondary)
                } else {
                    Text("No episode list. Pull down to try again.").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .card()
        }
        ForEach(TVSchedule.seasons(eps)) { season in
            let seen = season.episodes.filter { watched.contains($0.key) }.count
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button {
                        withAnimation {
                            if openSeasons.contains(season.season) { openSeasons.remove(season.season) } else { openSeasons.insert(season.season) }
                        }
                    } label: {
                        HStack {
                            Image(systemName: openSeasons.contains(season.season) ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 14)
                            Text(season.title).font(.headline)
                            Text("\(seen)/\(season.episodes.count)")
                                .font(.subheadline).foregroundStyle(seen == season.episodes.count ? Color(hex: 0x34c759) : .secondary)
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button {
                            model.markSeason(show, season, watched: true)
                        } label: {
                            Label("Mark Season Watched", systemImage: "checkmark.circle")
                        }
                        Button(role: .destructive) {
                            model.markSeason(show, season, watched: false)
                        } label: {
                            Label("Unmark Season", systemImage: "circle")
                        }
                        .disabled(seen == 0)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .accessibilityLabel("\(season.title) options")
                }
                if openSeasons.contains(season.season) {
                    ForEach(season.episodes) { e in
                        Divider().padding(.vertical, 6)
                        TVEpisodeRow(episode: e, mark: model.doc.marks(id)[e.key.key],
                                     aired: TVSchedule.isAired(e, source: id.source, now: model.now, calendar: model.calendar)) {
                            toggle(e, model)
                        }
                        .id(e.key)
                    }
                }
            }
            .card()
        }
    }
}

struct TVEpisodeRow: View {
    let episode: Episode
    let mark: WatchMark?
    let aired: Bool
    let onToggle: () -> Void
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: mark != nil ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(mark != nil ? Color(hex: 0x34c759) : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mark != nil ? "Mark \(episode.key.code) unwatched" : "Mark \(episode.key.code) watched")
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.rowTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(aired ? .primary : .secondary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if expanded, let s = episode.summary, !s.isEmpty {
                    Text(s).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { withAnimation { expanded.toggle() } }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let d = episode.airdate, !d.isEmpty { parts.append(aired ? d : "Airs \(d)") }
        if let r = episode.runtime { parts.append("\(r) min") }
        if let when = mark?.date {
            parts.append("Watched " + when.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Cast

struct TVCastStrip: View {
    let cast: [CastMember]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cast").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cast.prefix(30)) { c in
                        VStack(spacing: 4) {
                            TVRemoteImage(url: TVImageMemory.https(c.image))
                                .frame(width: 64, height: 64)
                                .clipShape(.circle)
                                .overlay {
                                    if c.image == nil {
                                        Text(String(c.name.prefix(1))).font(.title3.bold()).foregroundStyle(.secondary)
                                    }
                                }
                            Text(c.name).font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
                            if !c.character.isEmpty {
                                Text(c.character).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                            }
                        }
                        .frame(width: 80)
                    }
                }
            }
        }
        .card()
    }
}

// MARK: - Screenshots

struct TVScreenshotsSection: View {
    let id: ShowID
    @Environment(AppEnvironment.self) private var env
    @State private var remote: [URL] = []
    @State private var paths: [String] = []
    @State private var pending: [URL] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var viewing: Int?
    @State private var deleting: String?
    @State private var working = false

    var body: some View {
        let model = env.tvShows
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Screenshots").font(.headline)
                if working { ProgressView().controlSize(.small) }
                Spacer()
                PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                    Label("Add", systemImage: "plus")
                }
                .font(.subheadline.weight(.semibold))
            }
            if remote.isEmpty && pending.isEmpty {
                Text("Memorable moments of the show. Added screenshots upload when you're online.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            MediaGrid(.adaptive(minimum: 100), spacing: 8) {
                ForEach(Array(remote.enumerated()), id: \.offset) { index, url in
                    MediaFrame(aspect: MediaAspect.screenshot, cornerRadius: 8) { TVRemoteImage(url: url) }
                        .onTapGesture { viewing = index }
                        .contextMenu {
                            Button(role: .destructive) {
                                deleting = paths[safe: index]
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                ForEach(pending, id: \.self) { url in
                    MediaFrame(aspect: MediaAspect.screenshot, cornerRadius: 8) { TVRemoteImage(url: url) }
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "icloud.and.arrow.up").font(.caption).padding(4)
                                .background(.ultraThinMaterial, in: .circle).padding(4)
                        }
                        .accessibilityLabel("Waiting to upload")
                }
            }
        }
        .card()
        .task(id: id) {
            await reload(model, fromServer: true)
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await upload(items, model) }
        }
        .onChange(of: model.isSyncing) { _, syncing in
            if !syncing { Task { await reload(model, fromServer: false) } }
        }
        .fullScreenCover(item: Binding(get: { viewing.map(TVViewerIndex.init) }, set: { viewing = $0?.index })) { start in
            TVScreenshotViewer(urls: remote, start: start.index)
        }
        .confirmationDialog("Delete this screenshot?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let path = deleting {
                    Task {
                        await model.deleteScreenshot(id, path: path)
                        await reload(model, fromServer: false)
                    }
                }
            }
        }
    }

    private func reload(_ model: TVShowsModel, fromServer: Bool) async {
        if fromServer { await model.reloadScreenshots(id) }
        let shots = await model.screenshots(id)
        remote = shots.remote
        paths = shots.paths
        pending = shots.pending
    }

    private func upload(_ items: [PhotosPickerItem], _ model: TVShowsModel) async {
        working = true
        defer { working = false }
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let jpeg = await Task.detached(priority: .userInitiated) { TVScreenshotEncoder.jpeg(from: data) }.value
            guard let jpeg else { continue }
            await model.uploadScreenshot(id, jpeg: jpeg)
        }
        await reload(model, fromServer: false)
    }
}

struct TVViewerIndex: Identifiable {
    let index: Int
    var id: Int { index }
}

struct TVScreenshotViewer: View {
    let urls: [URL]
    let start: Int
    @Environment(\.dismiss) private var dismiss
    @State private var selection = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    TVRemoteImage(url: url, contentMode: .fit)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark").font(.headline).padding(12)
            }
            .buttonStyle(.glass)
            .padding()
            .accessibilityLabel("Close")
        }
        .onAppear { selection = start }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
