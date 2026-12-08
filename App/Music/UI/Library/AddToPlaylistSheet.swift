import NowfrogCore
import SwiftUI

/// Add to playlist (SF `add-to-playlist.tsx`): detents 0.6 and full; track header; "New playlist…" row (52 pt fill
/// square with an accent plus); playlist rows (artwork 52, title 16/500, count 13). Tap: add, close, toast.
struct AddToPlaylistSheet: View {
    let ui: MusicUI
    let tracks: [Track]
    @State private var playlists: [PlaylistSummary] = []
    @State private var naming: NameAlert?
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
                        Text(SFText.t("playlist.add.new")).font(.system(size: 16, weight: .medium)).foregroundStyle(SFTheme.text(scheme))
                    }
                }
                ForEach(playlists, id: \.id) { p in
                    Button { Task { await add(to: p) } } label: {
                        HStack(spacing: 14) {
                            PlaylistArtwork(summary: p, size: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.system(size: 16, weight: .medium)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                                Text(SFText.t("common.trackCount", ["count": .number(Double(p.trackCount))])).font(.system(size: 13))
                                    .foregroundStyle(SFTheme.secondaryText(scheme))
                            }
                        }
                    }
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
            .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { alert in
                NameAlertFields(alert: alert) { name in submit(alert, name) }
            } message: { alert in Text(alert.message) }
        }
        .presentationDetents([.fraction(0.6), .large])
        .task { playlists = (try? await library.listPlaylists()) ?? [] }
    }

    private func add(to p: PlaylistSummary) async {
        do {
            try await library.addToPlaylist(p.id, tracks)
            ui.toast.show(SFText.t("playlist.add.added", ["name": .string(p.name)]))
            dismiss()
        } catch {
            ui.toast.show(SFText.t("playlist.add.addFailed"), symbol: "exclamationmark.triangle")
        }
    }

    private func submit(_ alert: NameAlert, _ name: String) {
        switch alert {
        case .missingName(let then): naming = then
        default:
            Task {
                do {
                    let id = try await library.createPlaylist(name)
                    if let p = try await library.playlist(id) { await add(to: p) }
                } catch LibraryError.emptyName {
                    naming = .missingName(then: .create)   // OK reopens the prompt (SF)
                } catch {
                    ui.toast.show(SFText.t("playlist.add.createFailed"), symbol: "exclamationmark.triangle")
                }
            }
        }
    }
}
