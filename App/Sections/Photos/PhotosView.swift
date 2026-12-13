import SwiftUI
import NowfrogCore

/// Library › Photos, after Photos on iOS 26: a Library (Years, Months, All; one continuous grid, newest at the bottom),
/// Collections (people, places, albums, pinned, categories, cameras) and Search, switched by a floating glass bar at
/// the bottom whose search field lives in the bar itself.
struct PhotosView: View {
    enum Tab: Hashable { case library, collections, search }

    enum Zoom: String, CaseIterable, Identifiable {
        case years = "Years", months = "Months", all = "All"
        var id: String { rawValue }
    }

    @Environment(AppEnvironment.self) private var env
    @State private var tab: Tab = .library
    @State private var lastTab: Tab = .library
    @AppStorage("photos.zoom") private var zoom: Zoom = .all
    @State private var query = ""
    @State private var filter = PhotoFilter()
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var showSettings = false
    @State private var jump: Int?
    @State private var monthJump: String?
    @State private var visibleTitle: String?
    /// Bumped when Library is tapped while already showing: the Library scrolls to the newest photos (Photos does it).
    @State private var libraryToEnd = 0
    /// Bumped when Collections is tapped while already showing: back to the top.
    @State private var collectionsToTop = 0
    @AppStorage("photos.recentSearches") private var recentData = Data()
    @FocusState private var searchFocused: Bool
    @Namespace private var glass

    private var model: PhotosModel { env.photos }

    var body: some View {
        content
            .navigationTitle(navTitle)
            .navigationSubtitle(navSubtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            // A bar, not an inset: content runs edge to edge behind it with the soft scroll edge effect.
            .safeAreaBar(edge: .bottom, spacing: 0) { bottomChrome }
            .overlay(alignment: .bottom) { PhotoToast() }
            .sheet(isPresented: $showSettings) { PhotosSettingsView().environment(env) }
            .navigationDestination(for: PhotosRoute.self) { PhotoRouteScreen(route: $0) }
            .photoViewerHost()
            .onChange(of: tab) { old, new in
                selecting = false
                selection = []
                if new != .search { lastTab = new }
                searchFocused = new == .search && query.isEmpty
            }
            .onChange(of: zoom) { _, _ in
                selecting = false
                selection = []
            }
    }

    // MARK: Pages

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .library:
            library
        case .collections:
            PhotoCollectionsPage(scrollToTop: collectionsToTop)
        case .search:
            PhotoSearchPage(query: $query, filter: $filter, selecting: $selecting, selection: $selection,
                            recent: recentSearches) { remember($0) } clearRecent: { recentData = Data() }
        }
    }

    @ViewBuilder
    private var library: some View {
        if model.photos.isEmpty {
            if model.loading || !model.loadedOnce {
                ProgressView("Loading the archive…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle.angled",
                                       description: Text(model.error ?? "Run “Elabora foto” on the PC to publish the archive."))
            }
        } else if model.libraryOrder.isEmpty {
            ContentUnavailableView("Nothing Here", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("No photos match this filter."))
        } else {
            Group {
                switch zoom {
                case .years:
                    PhotoYearsPage(scrollToEnd: libraryToEnd) { year in
                        monthJump = year.months.first?.id
                        withAnimation(.smooth(duration: 0.35)) { zoom = .months }
                    }
                case .months:
                    PhotoMonthsPage(jump: $monthJump, scrollToEnd: libraryToEnd) { month in
                        jump = month.first
                        withAnimation(.smooth(duration: 0.35)) { zoom = .all }
                    }
                case .all:
                    PhotoGridView(indices: model.libraryOrder, selecting: $selecting, selection: $selection, jump: $jump,
                                  scrollToEnd: libraryToEnd,
                                  onVisible: { ids in
                                      let t = monthTitle(ids)
                                      if t != visibleTitle { visibleTitle = t }
                                  })
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97)))
        }
    }

    /// "March 2024" for the photo in the middle of the screen, read off the capture string (no date parsing: this runs
    /// whenever the visible rows change while scrolling).
    private func monthTitle(_ ids: [Int]) -> String? {
        guard !ids.isEmpty else { return nil }
        let i = ids[ids.count / 2]
        guard model.photos.indices.contains(i), let y = model.photos[i].year, let m = model.photos[i].month,
              (1...12).contains(m) else { return "No Date" }
        return "\(PhotoMonthCard.names[m - 1]) \(y)"
    }

    private var navTitle: String {
        if selecting { return selectionTitle }
        switch tab {
        case .library: return "Library"
        case .collections: return "Collections"
        case .search: return "Search"
        }
    }

    private var navSubtitle: String {
        guard !selecting, tab == .library, !model.photos.isEmpty else { return "" }
        switch zoom {
        case .years: return "\(model.yearCards.count) Years"
        case .months: return "\(model.monthCards.count) Months"
        case .all: return visibleTitle ?? itemsCount(model.libraryOrder.count)
        }
    }

    private func itemsCount(_ n: Int) -> String { "\(n.formatted()) Item\(n == 1 ? "" : "s")" }

    private var selectionTitle: String {
        PhotoSelectionBar.title(for: selection, model: model)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    withAnimation(.snappy) {
                        selecting = false
                        selection = []
                    }
                }
                .fontWeight(.semibold)
            }
        } else {
            if (tab == .library && zoom == .all) || tab == .search {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Select") { withAnimation(.snappy) { selecting = true } }
                        .disabled(model.photos.isEmpty)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if tab == .library {
                        Picker("Show", selection: quickFilter) {
                            ForEach(QuickFilter.allCases) { f in
                                Label(f.rawValue, systemImage: f.symbol).tag(f)
                            }
                        }
                        Divider()
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    Button("Photos Settings", systemImage: "gearshape") { showSettings = true }
                } label: {
                    Image(systemName: model.libraryFilter.isEmpty || tab != .library ? "ellipsis" : "line.3.horizontal.decrease")
                }
                .accessibilityLabel("More")
            }
        }
    }

    enum QuickFilter: String, CaseIterable, Identifiable {
        case all = "All Items", favorites = "Favorites", photos = "Photos", videos = "Videos", undated = "No Date"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: return "photo.on.rectangle"
            case .favorites: return "heart"
            case .photos: return "photo"
            case .videos: return "video"
            case .undated: return "calendar.badge.exclamationmark"
            }
        }
        var filter: PhotoFilter {
            switch self {
            case .all: return PhotoFilter()
            case .favorites: return PhotoFilter(favorites: true)
            case .photos: return PhotoFilter(kind: "photo")
            case .videos: return PhotoFilter(kind: "video")
            case .undated: return PhotoFilter(undated: true)
            }
        }
    }

    private var quickFilter: Binding<QuickFilter> {
        Binding {
            QuickFilter.allCases.first { $0.filter == model.libraryFilter } ?? .all
        } set: { f in
            withAnimation(.smooth) { model.libraryFilter = f.filter }
        }
    }

    // MARK: Bottom chrome

    @ViewBuilder
    private var bottomChrome: some View {
        if selecting {
            PhotoSelectionBar(selection: $selection, selecting: $selecting)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            VStack(spacing: 12) {
                if tab == .library && !model.photos.isEmpty {
                    HStack(spacing: 8) {
                        zoomControl
                        if !model.libraryFilter.isEmpty {
                            Button {
                                withAnimation(.smooth) { model.libraryFilter = PhotoFilter() }
                            } label: {
                                Label(quickFilter.wrappedValue.rawValue, systemImage: "xmark")
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(.accentColor.opacity(0.35)).interactive(), in: .capsule)
                            .accessibilityLabel("Show All Items")
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                tabBar
            }
            .padding(.bottom, 4)
            .animation(.smooth(duration: 0.3), value: tab)
        }
    }

    private var zoomControl: some View {
        PhotoSegmentedControl(Zoom.allCases, selection: $zoom, segmentWidth: 74, height: 34,
                              accessibilityName: { $0.rawValue }) { z, on in
            Text(z.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Color.primary : Color.secondary)
        }
    }

    private var tabBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if tab == .search {
                    Button {
                        withAnimation(.smooth(duration: 0.35)) { tab = lastTab }
                    } label: {
                        Image(systemName: lastTab == .collections ? "rectangle.stack.fill" : "photo.fill.on.rectangle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 54, height: 54)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("tabs", in: glass)
                    .accessibilityLabel(lastTab == .collections ? "Collections" : "Library")
                    searchField
                        .glassEffectID("search", in: glass)
                } else {
                    PhotoSegmentedControl([Tab.library, .collections], selection: $tab, segmentWidth: 92, height: 48,
                                          accessibilityName: { $0 == .library ? "Library" : "Collections" },
                                          onReselect: reselect) { t, on in
                        VStack(spacing: 2) {
                            Image(systemName: t == .library ? "photo.fill.on.rectangle.fill" : "rectangle.stack.fill")
                                .font(.system(size: 17, weight: .semibold))
                            Text(t == .library ? "Library" : "Collections").font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(on ? Color.accentColor : Color.primary)
                    }
                    .glassEffectID("tabs", in: glass)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(.smooth(duration: 0.35)) { tab = .search }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .semibold))
                            .frame(width: 54, height: 54)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("search", in: glass)
                    .accessibilityLabel("Search")
                }
            }
            .padding(.horizontal, 20)
        }
    }

    /// Library tapped on Library: to the newest photos (the bottom); Collections on Collections: to the top.
    private func reselect() {
        guard !selecting else { return }
        switch tab {
        case .library: libraryToEnd += 1
        case .collections: collectionsToTop += 1
        case .search: break
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Photos, People, Places…", text: $query)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { remember(query) }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    // MARK: Recent searches

    private var recentSearches: [String] {
        (try? JSONDecoder().decode([String].self, from: recentData)) ?? []
    }

    private func remember(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(t) != .orderedSame }
        list.insert(t, at: 0)
        recentData = (try? JSONEncoder().encode(Array(list.prefix(8)))) ?? Data()
    }
}

// MARK: - Years and Months

/// Years: one large card per year, its key photo and the places it was taken, newest at the bottom.
struct PhotoYearsPage: View {
    @Environment(AppEnvironment.self) private var env
    /// Changes when Library is tapped again: scroll to the newest year.
    var scrollToEnd = 0
    let onPick: (PhotoYearCard) -> Void
    @State private var position = ScrollPosition(idType: Int.self)

    var body: some View {
        let model = env.photos
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(model.yearCards) { y in
                    Button {
                        onPick(y)
                    } label: {
                        PhotoKeyCard(entry: model.photos[y.key], title: String(y.year), subtitle: y.places.joined(separator: ", "),
                                     height: 250, sharp: true, titleFont: .system(.largeTitle, weight: .bold))
                    }
                    .buttonStyle(PhotoCardPressStyle())
                    .accessibilityLabel("\(y.year), \(y.count) items")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .onChange(of: scrollToEnd) { _, _ in
            withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .bottom) }
        }
    }
}

/// Months: a card per month under its year, newest at the bottom; tapping opens All at that month.
struct PhotoMonthsPage: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var jump: String?
    /// Changes when Library is tapped again: scroll to the newest month.
    var scrollToEnd = 0
    let onPick: (PhotoMonthCard) -> Void
    @State private var position = ScrollPosition(idType: String.self)

    var body: some View {
        let model = env.photos
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(model.yearCards) { y in
                    Text(String(y.year))
                        .font(.title.weight(.bold))
                        .padding(.top, 14)
                        .padding(.horizontal, 4)
                        .id("year-\(y.year)")
                    ForEach(y.months) { m in
                        Button {
                            onPick(m)
                        } label: {
                            PhotoKeyCard(entry: model.photos[m.key], title: m.monthName, subtitle: m.places.joined(separator: ", "),
                                         height: 190, sharp: false, titleFont: .title2.weight(.bold), count: m.count)
                        }
                        .buttonStyle(PhotoCardPressStyle())
                        .id(m.id)
                        .accessibilityLabel("\(m.title), \(m.count) items")
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .onChange(of: jump, initial: true) { _, j in
            guard let j else { return }
            Task { @MainActor in
                position.scrollTo(id: j, anchor: .top)
                jump = nil
            }
        }
        .onChange(of: scrollToEnd) { _, _ in
            withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .bottom) }
        }
    }
}

/// A large rounded card filled by a key photo, its title over the photo's top.
struct PhotoKeyCard: View {
    let entry: PhotoEntry
    let title: String
    let subtitle: String
    let height: CGFloat
    let sharp: Bool
    let titleFont: Font
    var count: Int?

    var body: some View {
        Color.clear
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .overlay { PhotoKeyImage(entry: entry, sharp: sharp) }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 0.45),
                                       .init(color: .clear, location: 0.75), .init(color: .black.opacity(count == nil ? 0 : 0.35), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(titleFont)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline.weight(.semibold)).lineLimit(1).opacity(0.92)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 4)
                .padding(16)
            }
            .overlay(alignment: .bottomTrailing) {
                if let count {
                    Text(count.formatted())
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassEffect(.regular, in: .capsule)
                        .padding(12)
                }
            }
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

/// Cards sink a little while pressed.
struct PhotoCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

// MARK: - Selection

/// The selection's actions, in a floating glass bar: share, favorite, add to album and the rest of nowfrog.
struct PhotoSelectionBar: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selection: Set<String>
    @Binding var selecting: Bool
    /// In an album: also "Remove from Album" and "Make Key Photo".
    var album: String?
    @State private var pickingAlbum = false
    @State private var deleting: [String]?

    static func title(for selection: Set<String>, model: PhotosModel) -> String {
        guard !selection.isEmpty else { return "Select Items" }
        let videos = selection.filter { model.photo($0)?.isVideo == true }.count
        let n = selection.count
        if videos == 0 { return "\(n) Photo\(n == 1 ? "" : "s") Selected" }
        if videos == n { return "\(n) Video\(n == 1 ? "" : "s") Selected" }
        return "\(n) Items Selected"
    }

    var body: some View {
        let ids = ordered
        let model = env.photos
        let allFavorite = !ids.isEmpty && ids.allSatisfy(model.isFavorite)
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    model.run(.share, ids: ids)
                } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 52, height: 52)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Share")
                Spacer(minLength: 0)
                HStack(spacing: 28) {
                    Button {
                        Task { await model.setFavorite(ids, !allFavorite) }
                    } label: {
                        Image(systemName: allFavorite ? "heart.fill" : "heart")
                    }
                    .accessibilityLabel(allFavorite ? "Unfavorite" : "Favorite")
                    Button { pickingAlbum = true } label: { Image(systemName: "rectangle.stack.badge.plus") }
                        .accessibilityLabel("Add to Album")
                }
                .padding(.horizontal, 24)
                .frame(height: 52)
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
                Menu {
                    if let album {
                        if ids.count == 1, let id = ids.first {
                            Button("Make Key Photo", systemImage: "photo.badge.checkmark") {
                                Task { await model.setCover(album, id) }
                            }
                        }
                        Button("Remove from Album", systemImage: "rectangle.stack.badge.minus", role: .destructive) {
                            Task {
                                await model.removeFromAlbum(album, ids)
                                selection = []
                            }
                        }
                    }
                    Section("Send To") {
                        ForEach([PhotoAction.exploreit, .smileai, .social]) { a in
                            Button(a.title, systemImage: a.symbol) { model.run(a, ids: ids) }
                        }
                    }
                    Section("Create") {
                        ForEach([PhotoAction.note, .journal, .shop]) { a in
                            Button(a.title, systemImage: a.symbol) { model.run(a, ids: ids) }
                        }
                    }
                    Section {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = ids }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 52, height: 52)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("More")
            }
            .font(.title3)
            .disabled(ids.isEmpty)
            .padding(.horizontal, 20)
        }
        .padding(.bottom, 4)
        .sheet(isPresented: $pickingAlbum) { PhotoAlbumPicker(ids: ids).environment(env) }
        .photoDeleteFlow($deleting) { gone in
            selection.subtract(gone)
            selecting = false
        }
    }

    /// The selection in library order (newest first).
    private var ordered: [String] {
        selection.sorted { (env.photos.byID[$0] ?? 0) < (env.photos.byID[$1] ?? 0) }
    }
}

/// The model's short messages, at the bottom, for a few seconds.
struct PhotoToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let t = env.photos.toast {
            Text(t)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 150)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(3))
                    if env.photos.toast == t { env.photos.toast = nil }
                }
        }
    }
}
