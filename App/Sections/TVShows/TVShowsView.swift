import SwiftUI
import NowfrogCore

/// TV Shows (TVfrog): Next Up, Following, Calendar and the lists, as pills; search across TVMaze, Kitsu,
/// MyAnimeList and AniList; show pages with seasons and episodes.
struct TVShowsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var page: TVPage = .nextUp
    @State private var showSearch = false
    @State private var showLists = false
    @State private var showLogin = false
    @State private var confirmRefreshAll = false
    @State private var showStats = false

    var body: some View {
        let tv = env.tvShows
        @Bindable var model = tv
        content(tv)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("TV Shows")
            .navigationDestination(for: TVRoute.self) { route in
                switch route {
                case .show(let id): TVShowDetailView(id: id)
                }
            }
            .navigationDestination(isPresented: $showStats) { TVStatsView() }
            .toolbar { toolbar(tv) }
            .sheet(isPresented: $showSearch) { TVSearchSheet() }
            .sheet(isPresented: $showLists) { TVListsSheet() }
            .sheet(isPresented: $showLogin, onDismiss: { Task { await tv.refreshLoginState(); await tv.syncNow() } }) {
                LoginSheet(service: .tvfrog)
            }
            .confirmationDialog("Refresh every show?", isPresented: $confirmRefreshAll, titleVisibility: .visible) {
                Button("Refresh All") { tv.refreshAll() }
            } message: {
                Text("Downloads fresh details and episodes for all \(tv.doc.shows.count) shows. It takes a few minutes.")
            }
            .alert("TV Shows", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(tv.errorMessage ?? "")
            }
            .refreshable { await tv.syncNow() }
            .task {
                tv.start()
                tv.tick()
                await tv.refreshLoginState()
                tv.refreshFollowedEpisodes()
            }
    }

    @ViewBuilder
    private func content(_ model: TVShowsModel) -> some View {
        if !model.loggedIn && !model.hasServerCopy && model.doc.isEmpty {
            ContentUnavailableView {
                Label("Log in to TVfrog", systemImage: "tv")
            } description: {
                Text("Your lists, followed shows and watched episodes come from TVfrog. After the first sync they stay on this iPhone and work offline.")
            } actions: {
                Button("Log In") { showLogin = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !model.loggedIn {
                        loginBanner
                    }
                    if let p = model.refreshProgress {
                        refreshBanner(p, model)
                    }
                    pills(model)
                    pageContent(model)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(pageIsEmpty(model) ? .basedOnSize : .automatic)
        }
    }

    /// The page shows only its empty message: the scroll view then stays put instead of bouncing.
    private func pageIsEmpty(_ model: TVShowsModel) -> Bool {
        switch page {
        case .nextUp: return model.nextUp.isEmpty
        case .following: return model.doc.followed.isEmpty
        case .calendar: return model.upcoming.isEmpty
        case .list(let name): return model.doc.lists[name]?.isEmpty ?? true
        }
    }

    private var loginBanner: some View {
        Button {
            showLogin = true
        } label: {
            Label("Not logged in: changes wait on this iPhone. Log in to sync.", systemImage: "person.crop.circle.badge.exclamationmark")
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .card()
    }

    private func refreshBanner(_ p: TVShowsModel.RefreshProgress, _ model: TVShowsModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Refreshing shows… \(p.done)/\(p.total)").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Stop") { model.cancelRefreshAll() }
                    .font(.subheadline)
            }
            ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
        }
        .card()
    }

    private func pages(_ model: TVShowsModel) -> [TVPage] {
        [.nextUp, .following, .calendar] + model.doc.displayListNames.map { .list($0) }
    }

    private func pills(_ model: TVShowsModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pages(model), id: \.self) { p in
                    Button {
                        page = p
                    } label: {
                        TVPill(title: pillTitle(p, model), color: p.color, selected: p == page)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
        .scrollClipDisabled()
    }

    private func pillTitle(_ p: TVPage, _ model: TVShowsModel) -> String {
        switch p {
        case .following: return "Following (\(model.doc.followed.count))"
        case .list(let name): return "\(name) (\(model.doc.lists[name]?.count ?? 0))"
        default: return p.title
        }
    }

    @ViewBuilder
    private func pageContent(_ model: TVShowsModel) -> some View {
        switch page {
        case .nextUp: TVNextUpList()
        case .following: TVFollowingList()
        case .calendar: TVCalendarList()
        case .list(let name):
            if model.doc.lists[name] != nil {
                TVListPage(list: name)
            } else {
                // The list was deleted (here or on the web).
                TVNextUpList().onAppear { page = .nextUp }
            }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ model: TVShowsModel) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showStats = true
                } label: {
                    Label("Stats", systemImage: "chart.bar")
                }
                Button {
                    showLists = true
                } label: {
                    Label("Manage Lists", systemImage: "list.bullet")
                }
                Button {
                    confirmRefreshAll = true
                } label: {
                    Label("Refresh All Shows", systemImage: "arrow.clockwise")
                }
                .disabled(model.refreshProgress != nil || model.doc.shows.isEmpty)
                Button {
                    Task { await model.syncNow() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                if !model.loggedIn {
                    Button {
                        showLogin = true
                    } label: {
                        Label("Log In to TVfrog", systemImage: "person.crop.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showSearch = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add Show")
        }
    }
}

// MARK: - Next Up

struct TVNextUpList: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.tvShows
        let items = model.nextUp
        LazyVStack(spacing: 10) {
            if items.isEmpty {
                empty(model)
            }
            ForEach(items) { item in
                NavigationLink(value: TVRoute.show(item.show.id)) {
                    TVNextUpCard(item: item) {
                        model.markWatched(item.show, item.episode)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func empty(_ model: TVShowsModel) -> some View {
        let loading = model.doc.followed.contains { model.episodes[$0.key] == nil }
        ContentUnavailableView {
            Label(loading ? "Loading Episodes" : "All Caught Up", systemImage: loading ? "hourglass" : "checkmark.circle")
        } description: {
            Text(model.doc.followed.isEmpty
                 ? "Follow a show to see its next episode here."
                 : (loading ? "Episode lists are on their way." : "Nothing aired is left to watch in the shows you follow."))
        }
        .padding(.top, 40)
    }
}

struct TVNextUpCard: View {
    let item: TVSchedule.NextUpItem
    let onWatched: () -> Void
    @State private var ticks = 0

    var body: some View {
        HStack(spacing: 12) {
            TVPoster(url: item.show.image?.best, name: item.show.name, width: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.show.name).font(.headline).lineLimit(1)
                Text(item.episode.key.code + (item.episode.name.isEmpty ? "" : " · \(item.episode.name)"))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                if item.left > 0 {
                    Text("+\(item.left) left").font(.caption.weight(.semibold)).foregroundStyle(Color(hex: 0xff9500))
                }
            }
            Spacer(minLength: 0)
            Button {
                ticks += 1
                onWatched()
            } label: {
                Image(systemName: "checkmark.circle")
                    .font(.title)
                    .foregroundStyle(Color(hex: 0x34c759))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark \(item.episode.key.code) watched")
        }
        .card()
        .sensoryFeedback(.success, trigger: ticks)
    }
}

// MARK: - Following

struct TVFollowingList: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.tvShows
        let shows = model.followedShows
        LazyVStack(spacing: 10) {
            if shows.isEmpty {
                ContentUnavailableView("No Followed Shows", systemImage: "heart",
                                       description: Text("Follow a show from its page to get Next Up and Calendar."))
                    .padding(.top, 40)
            }
            ForEach(shows) { show in
                NavigationLink(value: TVRoute.show(show.id)) {
                    HStack(spacing: 12) {
                        TVPoster(url: show.image?.best, name: show.name, width: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(show.name).font(.headline).lineLimit(1)
                            Text(subtitle(show, model)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Button("Unfollow") { model.setFollowed(show, false) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .card()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subtitle(_ show: ShowSnapshot, _ model: TVShowsModel) -> String {
        let eps = model.episodes(for: show.id)
        let next = TVSchedule.nextLine(eps, source: show.id.source, now: model.now, calendar: model.calendar)
        return next ?? [show.status ?? "", show.network ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - Calendar

struct TVCalendarList: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.tvShows
        let items = model.upcoming
        LazyVStack(spacing: 10) {
            if items.isEmpty {
                ContentUnavailableView("Nothing Scheduled", systemImage: "calendar",
                                       description: Text("Upcoming episodes of the shows you follow appear here."))
                    .padding(.top, 40)
            }
            ForEach(items) { item in
                NavigationLink(value: TVRoute.show(item.show.id)) {
                    HStack(spacing: 12) {
                        VStack(spacing: 0) {
                            Text(item.countdown.short)
                                .font(item.countdown == .today || item.countdown == .tomorrow ? .headline.weight(.heavy) : .title.weight(.heavy))
                            if case .days = item.countdown {
                                Text("days").font(.caption2.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(width: 62, height: 62)
                        .background(color(item.countdown), in: .rect(cornerRadius: 14, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.show.name).font(.headline).lineLimit(1)
                            Text(item.episode.key.code + (item.episode.name.isEmpty ? "" : " · \(item.episode.name)"))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            Text(item.date.formatted(date: .abbreviated, time: hasTime(item.episode) ? .shortened : .omitted))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        TVPoster(url: item.show.image?.best, name: item.show.name, width: 40)
                    }
                    .card()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func hasTime(_ e: Episode) -> Bool { e.airstamp != nil }

    private func color(_ c: TVSchedule.Countdown) -> Color {
        switch c {
        case .today: return Color(hex: 0xff3b30)
        case .tomorrow: return Color(hex: 0xff9500)
        case .days: return Color(hex: 0x5856d6)
        }
    }
}

// MARK: - A list

enum TVListSort: String, CaseIterable, Identifiable {
    case added = "Recently Added"
    case name = "Name"
    case rating = "Rating"
    case year = "Year"
    case progress = "Progress"

    var id: String { rawValue }
}

struct TVListPage: View {
    let list: String
    @Environment(AppEnvironment.self) private var env
    @State private var filter = ""
    @AppStorage("tv.listSort") private var sort: TVListSort = .added

    var body: some View {
        let model = env.tvShows
        let shows = sorted(filtered(model.shows(inList: list)), model)
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter \(list)", text: $filter)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: .capsule)
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(TVListSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle").font(.title2)
                }
                .accessibilityLabel("Sort")
            }
            if shows.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "No Shows in \(list)" : "No Matches", systemImage: "tv",
                                       description: Text(filter.isEmpty ? "Add shows from their page." : "Try another name."))
                    .padding(.top, 30)
            }
            LazyVStack(spacing: 10) {
                ForEach(shows) { show in
                    NavigationLink(value: TVRoute.show(show.id)) {
                        TVShowRow(show: show, progress: model.progress(show.id))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            model.setInList(show, list, false)
                        } label: {
                            Label("Remove from \(list)", systemImage: "minus.circle")
                        }
                    }
                }
            }
        }
    }

    private func filtered(_ shows: [ShowSnapshot]) -> [ShowSnapshot] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return shows }
        return shows.filter { $0.name.localizedStandardContains(q) || $0.genres.contains { $0.localizedStandardContains(q) } }
    }

    private func sorted(_ shows: [ShowSnapshot], _ model: TVShowsModel) -> [ShowSnapshot] {
        switch sort {
        case .added:
            // The file's order is the order they were added in; newest first.
            return shows.reversed()
        case .name:
            return shows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .rating:
            return shows.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
        case .year:
            return shows.sorted { ($0.premiered ?? "") > ($1.premiered ?? "") }
        case .progress:
            // Once per show, not twice per comparison.
            let fraction = Dictionary(shows.map { ($0.id.key, model.progress($0.id)?.fraction ?? -1) }, uniquingKeysWith: { a, _ in a })
            return shows.sorted { (fraction[$0.id.key] ?? -1) > (fraction[$1.id.key] ?? -1) }
        }
    }
}

struct TVShowRow: View {
    let show: ShowSnapshot
    let progress: TVSchedule.Progress?

    var body: some View {
        HStack(spacing: 12) {
            TVPoster(url: show.image?.best, name: show.name, width: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(show.name).font(.headline).lineLimit(2)
                Text(show.metaLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let progress, progress.total > 0 {
                    ProgressView(value: progress.fraction)
                        .tint(progress.watched >= progress.aired ? Color(hex: 0x34c759) : Color(hex: 0x3d7bff))
                    Text(progress.label).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .card()
    }
}
