import NowfrogCore
import SwiftUI

/// Cerca v0: songs from YouTube Music (Spotifrog's searchSongs); a tap plays the list from that song.
struct SearchScreen: View {
    let ui: MusicUI
    private var music: MusicService { ui.music }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var m = music.searchModel
        let query = m.query, results = m.results, searching = m.searching, error = m.error, lastQuery = m.lastQuery
        List {
            if let error {
                Text("\(SFText.t("search.error")): \(error)").foregroundStyle(SFTheme.accent(scheme)).listRowSeparator(.hidden)
            } else if !searching && results.isEmpty && !lastQuery.isEmpty {
                Text(SFText.t("search.noResults.all", ["query": .string(lastQuery)])).foregroundStyle(SFTheme.secondaryText(scheme)).listRowSeparator(.hidden)
            }
            ForEach(Array(results.enumerated()), id: \.offset) { i, t in
                TrackRow(track: t, playing: music.state.queue.current?.id == t.id, liked: ui.isLiked(t))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .onTapGesture { music.play(results, at: i, context: PlayContext(type: .search, title: lastQuery)) }
                    .contextMenu { TrackMenuItems(track: t, ui: ui) }
                    .trackSwipes(t, ui)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(SFTheme.background(scheme))
        .overlay { if searching { ProgressView() } }
        .navigationTitle(SFText.t("tabs.search"))
        // SF search.tsx: the profile circle next to the title
        .toolbar { ToolbarItem(placement: .topBarTrailing) { ProfileTitleButton(ui: ui) } }
        .searchable(text: $m.query, placement: .navigationBarDrawer(displayMode: .always), prompt: SFText.t("search.placeholder"))
        .onSubmit(of: .search) { Task { await run() } }
        .task(id: music.searchModel.query) {
            // search as you type, after a short pause (like Spotifrog)
            guard music.searchModel.query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    private func run() async {
        let m = music.searchModel
        let q = m.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q != m.lastQuery || m.error != nil else { return }
        m.searching = true
        defer { m.searching = false }
        do {
            let found = try await music.search(q)
            guard q == m.query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            m.results = found
            m.lastQuery = q
            m.error = nil
        } catch {
            m.error = error.localizedDescription
        }
    }
}
