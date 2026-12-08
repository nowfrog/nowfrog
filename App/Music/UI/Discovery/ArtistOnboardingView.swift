import NowfrogCore
import SwiftUI

/// First launch (SF `app/onboarding.tsx`): 5–10 artists chosen from a three-column grid (artists already followed
/// first, then the most played in Italy) or from the search. Every tap follows or unfollows the artist at once (choices
/// stay even if the app is closed); after a pick up to 3 similar artists appear right after it. "Continue" and "Skip"
/// save `onboarding.done = 1` and close. Presented full screen, not dismissible by dragging.
struct ArtistOnboardingView: View {
    let ui: MusicUI
    let onClose: () -> Void

    static let searchDebounce: Duration = .milliseconds(400)
    static let columnGap: CGFloat = 16
    static let columns = 3
    static let buttonHeight: CGFloat = 52
    static let barGap: CGFloat = 12
    /// "Continue" waits at most this long for the library writes still running.
    static let writesWait: Duration = .seconds(2)

    private enum ChartsState: Equatable { case loading, failed, done([ArtistSummary]) }
    private enum SearchStatus: Equatable { case loading, done([ArtistSummary]), failed }
    private struct SearchState: Equatable {
        let query: String
        let status: SearchStatus
    }

    @State private var charts = ChartsState.loading
    @State private var followed: [ArtistSummary]?
    @State private var loadAttempt = 0
    @State private var grid: [ArtistSummary]?
    @State private var selected: Set<String> = []
    @State private var writes = Writes()
    @State private var text = ""
    @State private var debounced: String?
    @State private var search: SearchState?
    @State private var searchAttempt = 0
    @State private var width: CGFloat = 390
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.musicTransitions) private var transitions

    private var library: MusicLibrary { ui.music.library }
    private var query: String? { Onboarding.searchQuery(text) }
    private var initial: [ArtistSummary]? {
        if case let .done(top) = charts, let followed { return Onboarding.initialGrid(followed: followed, top: top) }
        return nil
    }
    private var circle: CGFloat {
        ((width - SFTheme.contentMargin * 2 - Self.columnGap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)).rounded(.down)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SFTheme.background(scheme).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomButton }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toastHost(ui.toast)
        .task(id: loadAttempt) { await loadInitial() }
        .onChange(of: initial) { _, initial in
            // the initial grid, once: later it grows with similar artists and search picks; an empty one stays nil so
            // Retry rebuilds it
            guard grid == nil, let initial, !initial.isEmpty, let followed else { return }
            grid = initial
            selected = Set(followed.map(\.id))
        }
        .task(id: query) {
            // at least 2 letters, 400 ms after the last one; clearing goes back to the grid at once
            guard let query else {
                debounced = nil
                return
            }
            try? await Task.sleep(for: Self.searchDebounce)
            if !Task.isCancelled { debounced = query }
        }
        .task(id: SearchKey(query: debounced, attempt: searchAttempt)) { await runSearch() }
    }

    private struct SearchKey: Equatable {
        let query: String?
        let attempt: Int
    }

    // MARK: header

    private var topBar: some View {
        HStack {
            Spacer()
            Button(action: skip) {
                Text(SFText.t("onboarding.skip")).font(.system(size: 17)).foregroundStyle(SFTheme.accent(scheme))
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.5))
            .accessibilityHint(SFText.t("onboarding.skipHint"))
        }
        .frame(height: 44)
        .padding(.horizontal, SFTheme.contentMargin)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SFText.t("onboarding.title")).font(.system(size: 34, weight: .bold)).tracking(0.4)
                .foregroundStyle(SFTheme.text(scheme))
                .accessibilityAddTraits(.isHeader)
            Text(SFText.t("onboarding.subtitle")).font(.system(size: 17)).foregroundStyle(SFTheme.secondaryText(scheme))
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(SFTheme.secondaryText(scheme))
                    TextField("", text: $text, prompt: Text(SFText.t("onboarding.searchPlaceholder")).foregroundStyle(SFTheme.secondaryText(scheme)))
                        .font(.system(size: 17))
                        .foregroundStyle(SFTheme.text(scheme))
                        .tint(SFTheme.accent(scheme))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($searchFocused)
                        // search only with the grid ready: a pick made before would be lost by the initial grid
                        .disabled(grid == nil)
                        .accessibilityLabel(SFText.t("onboarding.searchPlaceholder"))
                    if searchFocused && !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(SFTheme.secondaryText(scheme))
                        }
                        .buttonStyle(PressOpacityStyle(pressed: 0.5))
                        .accessibilityLabel(SFText.t("search.clear"))
                    }
                }
                .padding(.leading, 12).padding(.trailing, 6)
                .frame(height: 40)
                .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                if searchFocused {
                    Button(action: cancelSearch) {
                        Text(SFText.t("common.cancel")).font(.system(size: 17)).foregroundStyle(SFTheme.accent(scheme))
                    }
                    .buttonStyle(PressOpacityStyle(pressed: 0.5))
                    .accessibilityHint(SFText.t("onboarding.cancelHint"))
                    .transition(.opacity)
                }
            }
            .padding(.top, 12)
            .animation(transitions == .full ? .spring(duration: 0.3, bounce: 0) : .easeInOut(duration: 0.2), value: searchFocused)
        }
        .padding(.horizontal, SFTheme.contentMargin).padding(.bottom, 16)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if let query {
            // search results in place of the grid (also during the wait before the request)
            let shown = search?.query == query ? search : nil
            switch shown?.status {
            case let .done(artists)? where !artists.isEmpty:
                artistGrid(artists).id("search:\(query)")
            case .done?:
                SFEmptyState(symbol: "magnifyingglass", title: SFText.t("onboarding.noArtists", ["query": .string(query)]),
                             message: SFText.t("search.noResults.message"))
            case .failed?:
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("onboarding.searchFailed"),
                             retry: { searchAttempt += 1 })
            default:
                loading(SFText.t("search.inProgress"))
            }
        } else if let grid, !grid.isEmpty {
            artistGrid(grid).id("grid")
        } else if charts == .failed || initial?.isEmpty == true {
            SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("onboarding.loadFailed.title"),
                         message: SFText.t("onboarding.loadFailed.message"), retry: { loadAttempt += 1 })
        } else {
            loading(SFText.t("onboarding.loading"))
        }
    }

    private func loading(_ label: String) -> some View {
        ProgressView().tint(SFTheme.secondaryText(scheme))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(label)
    }

    /// Three-column grid of circles: artists added after the first appearance (similar ones) pop in and the others
    /// slide to their place; no entering animation at the first appearance.
    private func artistGrid(_ artists: [ArtistSummary]) -> some View {
        let size = circle
        let columns = Array(repeating: GridItem(.fixed(size), spacing: Self.columnGap, alignment: .top), count: Self.columns)
        return ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(artists, id: \.id) { a in
                    Button { tap(a) } label: { ArtistCircle(artist: a, size: size, selected: selected.contains(a.id)) }
                        .buttonStyle(PressScaleStyle())
                        .transition(transitions == .full ? .scale(scale: 0.3).combined(with: .opacity) : .opacity)
                }
            }
            .padding(.horizontal, SFTheme.contentMargin).padding(.top, 4).padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(transitions == .full ? .spring(duration: 0.25, bounce: 0) : .easeInOut(duration: 0.25), value: artists.map(\.id))
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: bottom button

    private var bottomButton: some View {
        let button = Onboarding.counterButton(selected.count, SFText.translator)
        return Button { Task { await finish() } } label: {
            Text(button.label).font(.system(size: 17, weight: .bold)).lineLimit(1)
                .foregroundStyle(button.enabled ? .white : SFTheme.secondaryText(scheme))
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity).frame(height: Self.buttonHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(PlayButtonStyle())
        .musicGlass(tint: button.enabled ? SFTheme.accent(scheme) : nil, in: Capsule())
        .disabled(!button.enabled)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(button.label)
        .padding(.horizontal, SFTheme.contentMargin).padding(.top, 8).padding(.bottom, Self.barGap)
    }

    // MARK: loading

    private func loadInitial() async {
        charts = .loading
        let youtube = ui.music.youtube
        async let f = library.followedArtists()
        async let c = youtube.charts(.IT)
        followed = (try? await f) ?? []
        charts = (try? await c).map { .done($0.topArtists) } ?? .failed
    }

    private func runSearch() async {
        guard let q = debounced else {
            search = nil
            return
        }
        search = SearchState(query: q, status: .loading)
        // artists only: one filtered search instead of the four of search()
        do {
            let artists = try await ui.music.youtube.searchArtists(q)
            if Task.isCancelled { return }
            // initialGrid also removes duplicates from the results (unique grid keys)
            search = SearchState(query: q, status: .done(Onboarding.initialGrid(followed: artists, top: [])))
        } catch {
            if !Task.isCancelled { search = SearchState(query: q, status: .failed) }
        }
    }

    // MARK: choices

    private func tap(_ artist: ArtistSummary) {
        switch Onboarding.tapOutcome(selected: selected, id: artist.id) {
        case .limit:
            ui.toast.show(SFText.t("onboarding.limit"), symbol: "exclamationmark.circle")
        case .deselect:
            selected.remove(artist.id)
            write(artist, follow: false)
        case .select:
            selected.insert(artist.id)
            // picked from the search: it enters at the top of the grid, so clearing the search finds it again
            if let g = grid { grid = Onboarding.withArtist(g, artist) }
            write(artist, follow: true)
            // similar artists right after the pick; if they do not arrive nothing happens (only the similar are
            // needed: no extra request for the top tracks' durations)
            let youtube = ui.music.youtube, id = artist.id
            Task {
                guard let detail = try? await youtube.artist(id, options: ArtistOptions(topTrackDurations: false)) else { return }
                if let g = grid { grid = Onboarding.insertSimilar(g, afterId: id, similar: detail.similar) }
            }
        }
    }

    /// Library writes one after the other: quick taps on the same artist stay in order. A failed write goes back only if
    /// it is the latest for that artist.
    private func write(_ artist: ArtistSummary, follow: Bool) {
        let writes = self.writes, library = self.library, toast = ui.toast
        writes.seq += 1
        let seq = writes.seq
        writes.latest[artist.id] = seq
        writes.pending += 1
        let previous = writes.chain
        let summary = ArtistSummary(id: artist.id, name: artist.name, artworkUrl: artist.artworkUrl)
        writes.chain = Task { @MainActor in
            await previous?.value
            do {
                if follow { try await library.followArtist(summary) } else { try await library.unfollowArtist(summary.id) }
            } catch {
                if follow { writes.followFailed = true }
                let latest = writes.latest[summary.id] ?? seq
                selected = Onboarding.selectionAfterFailedWrite(selected, failed: Onboarding.ChoiceWrite(id: summary.id, follow: follow, seq: seq),
                                                                latestSeq: latest)
                toast.show(SFText.t(follow ? "onboarding.followFailed" : "onboarding.unfollowFailed", ["name": .string(summary.name)]),
                           symbol: "exclamationmark.triangle")
            }
            writes.pending -= 1
        }
    }

    private func cancelSearch() {
        text = ""
        searchFocused = false
    }

    private func skip() {
        if writes.closing { return }
        writes.closing = true
        dismiss()
    }

    /// "Continue": waits for the running writes (at most 2 s); if a pick was not saved and fewer than 5 artists are
    /// followed it stays here with a notice.
    private func finish() async {
        if writes.closing { return }
        writes.closing = true
        let deadline = ContinuousClock.now.advanced(by: Self.writesWait)
        while writes.pending > 0 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        var count = selected.count
        // unreadable library: the count of the picks shown holds
        if let list = try? await library.followedArtists() { count = list.count }
        if Onboarding.finishBlocked(followFailed: writes.followFailed, followedCount: count) {
            ui.toast.show(SFText.t("onboarding.saveFailed"), symbol: "exclamationmark.triangle")
            writes.closing = false
            return
        }
        dismiss()
    }

    private func dismiss() {
        // mixes, Weekly and New Releases with the artists just chosen (at first launch the Home was empty)
        ui.discovery.finishOnboarding()
        onClose()
    }
}

/// Bookkeeping of the follow/unfollow writes (not drawn: plain reference state).
@MainActor
private final class Writes {
    var chain: Task<Void, Never>?
    var seq = 0
    var latest: [String: Int] = [:]
    var pending = 0
    var followFailed = false
    var closing = false
}
