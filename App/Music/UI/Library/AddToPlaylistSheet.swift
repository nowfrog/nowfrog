import NowfrogCore
import SwiftUI

/// Add to playlist (SF `add-to-playlist.tsx`): detents 0.6 and full; track header; "New playlist…" row (52 pt fill
/// square with an accent plus); playlist rows (artwork 52, title 16/500, count 13). Tap: add, close, toast; rows are
/// blocked while adding; a failure is an alert "…Try again shortly." (SF Alert.alert).
struct AddToPlaylistSheet: View {
    let ui: MusicUI
    let tracks: [Track]
    @State private var playlists: [PlaylistSummary] = []
    @State private var naming: NameAlert?
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var library: MusicLibrary { ui.music.library }

    var body: some View {
        NavigationStack {
            List {
                if let first = tracks.first {
                    TrackRow(track: first).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                }
                Button { naming = .create } label: {
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SFTheme.fill(scheme)).frame(width: 52, height: 52)
                            .overlay(Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(SFTheme.accent(scheme)))
                        Text(SFText.t("playlist.add.new")).font(.system(size: 16, weight: .medium)).foregroundStyle(SFTheme.accent(scheme))
                    }
                }
                .disabled(busy || tracks.isEmpty)
                ForEach(playlists, id: \.id) { p in
                    Button { Task { await add(to: p) } } label: {
                        HStack(spacing: 14) {
                            PlaylistArtwork(summary: p, size: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.sf(16, weight: .medium)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                                Text(SFText.t("common.trackCount", ["count": .number(Double(p.trackCount))])).font(.sf(13))
                                    .foregroundStyle(SFTheme.secondaryText(scheme))
                            }
                        }
                    }
                    .disabled(busy || tracks.isEmpty)
                }
            }
            .listStyle(.plain)
            .navigationTitle(SFText.t("nav.addToPlaylist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(SFText.t("common.close"))
                }
            }
            .namePrompt($naming, missingMessage: SFText.t("playlist.add.nameMissingMessage")) { _, name in create(name) }
            .alert(failure ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(SFText.t("common.ok"), role: .cancel) {}
            } message: { Text(SFText.t("playlist.add.retryLater")) }
        }
        .presentationDetents([.fraction(0.6), .large])
        .task { playlists = (try? await library.listPlaylists()) ?? [] }
    }

    private func add(to p: PlaylistSummary) async {
        await add(to: p.id, name: p.name)
    }

    private func add(to id: Int64, name: String) async {
        guard !busy, !tracks.isEmpty else { return }
        busy = true
        do {
            try await library.addToPlaylist(id, tracks)
            dismiss()
            ui.toast.show(SFText.t("playlist.add.added", ["name": .string(name)]))
        } catch {
            busy = false
            failure = SFText.t("playlist.add.addFailed")
        }
    }

    private func create(_ name: String) {
        Task {
            do {
                let id = try await library.createPlaylist(name)
                await add(to: id, name: name)
            } catch {
                failure = SFText.t("playlist.add.createFailed")
            }
        }
    }
}
