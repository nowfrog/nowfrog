import NowfrogCore
import SwiftUI

/// Liked songs (SF `liked.tsx` on `TrackCollectionPage`): fixed page colour from #B0124A, gradient artwork.
struct LikedPage: View {
    let ui: MusicUI
    @State private var tracks: [Track]?
    @State private var failed = false

    private var context: PlayContext { PlayContext(type: .liked, title: SFText.t("tabs.liked")) }

    var body: some View {
        CoverPage(pageColor: Color(hexString: PageColor.fromHex("#B0124A")), title: SFText.t("tabs.liked"), hasTracks: !(tracks ?? []).isEmpty,
                  play: { ui.playAll(tracks ?? [], context: context) },
                  shuffle: { ui.playAll(tracks ?? [], context: context, shuffle: true) }) { size in
            LikedArtwork(size: size, radius: 0)
        } header: {
            VStack(spacing: 6) {
                CoverHeaderText(title: SFText.t("tabs.liked"),
                                meta: tracks.map { SFText.translator.collectionSummary($0.map(\.durationSec)) })
                CollectionDownloadStatus(store: ui.downloads, kind: .liked, id: DownloadView.likedCollectionId, tracks: tracks ?? [], onColor: true)
            }
        } rows: {
            if failed {
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("liked.readError.title"), retry: { Task { await reload() } })
            } else if let tracks, tracks.isEmpty {
                SFEmptyState(symbol: "heart", title: SFText.t("liked.empty.title"), message: SFText.t("liked.empty.message"))
            } else {
                ForEach(Array((tracks ?? []).enumerated()), id: \.offset) { i, t in
                    VStack(spacing: 0) {
                        TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, liked: true, onColor: true, menu: AnyView(TrackMenuItems(track: t, ui: ui)))
                        OnColorSeparator()
                    }
                    .onTapGesture { ui.playAll(tracks ?? [], from: i, context: context) }
                    .contextMenu { TrackMenuItems(track: t, ui: ui) }
                    .trackSwipes(t, ui)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let tracks, !tracks.isEmpty {
                    CollectionDownloadButton(store: ui.downloads, kind: .liked, id: DownloadView.likedCollectionId,
                                             title: SFText.t("tabs.liked"), tracks: tracks, onColor: true)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let tracks, !tracks.isEmpty {
                    CollectionMoreMenu(ui: ui, radioId: "liked", title: SFText.t("tabs.liked"), tracks: tracks)
                }
            }
        }
        .task(id: ui.version) { await reload() }
    }

    private func reload() async {
        do { tracks = try await ui.music.library.likedTracks(); failed = false } catch { failed = true }
    }
}
