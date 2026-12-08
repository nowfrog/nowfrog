import NowfrogCore
import SwiftUI

/// Cerca v0: songs from YouTube Music (Spotifrog's searchSongs); a tap plays the list from that song.
struct SearchScreen: View {
    let music: MusicService
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var searching = false
    @State private var error: String?
    @State private var lastQuery = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            if let error {
                Text("\(SFText.t("search.error")): \(error)").foregroundStyle(SFTheme.accent(scheme)).listRowSeparator(.hidden)
            } else if !searching && results.isEmpty && !lastQuery.isEmpty {
                Text(SFText.t("search.empty")).foregroundStyle(SFTheme.secondaryText(scheme)).listRowSeparator(.hidden)
            }
            ForEach(Array(results.enumerated()), id: \.offset) { i, t in
                TrackRow(track: t, playing: music.state.queue.current?.id == t.id)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .onTapGesture { music.play(results, at: i, context: PlayContext(type: .search, title: lastQuery)) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(SFTheme.background(scheme))
        .overlay { if searching { ProgressView() } }
        .navigationTitle(SFText.t("tabs.search"))
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: SFText.t("search.placeholder"))
        .onSubmit(of: .search) { Task { await run() } }
        .task(id: query) {
            // search as you type, after a short pause (like Spotifrog)
            guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    private func run() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q != lastQuery || error != nil else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await music.search(q)
            guard q == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            results = found
            lastQuery = q
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
