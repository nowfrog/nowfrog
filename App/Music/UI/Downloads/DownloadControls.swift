import NowfrogCore
import SwiftUI

extension EnvironmentValues {
    /// Download state of the Music world (row badges read it without a MusicUI reference).
    @Entry var musicDownloads: DownloadsStore?
}

/// Row indicator of a track (SF TrackDownloadBadge): observes only this track's model, so progress redraws the ring.
struct TrackDownloadBadge: View {
    let trackId: String
    var onColor = false
    @Environment(\.musicDownloads) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let store {
            let m = store.model(trackId)
            TrackDownloadBadgeFace(status: m.status, fraction: m.fraction, ink: .of(scheme, onColor: onColor))
        }
    }
}

/// Download items at the top of the track menu (SF downloadItem): Download, Retry Download, Remove Download.
struct TrackDownloadMenuItems: View {
    let track: Track
    let store: DownloadsStore

    var body: some View {
        ForEach(DownloadView.trackActions(status: store.model(track.id).status), id: \.self) { action in
            switch action {
            case .download:
                Button { store.downloadTrack(track) } label: { Label(SFText.t("downloads.a11y.download"), systemImage: "arrow.down.circle") }
            case .retry:
                Button { store.retryTrackDownload(track) } label: { Label(SFText.t("menu.download.retry"), systemImage: "arrow.clockwise") }
            case .remove:
                Button(role: .destructive) { store.removeTrackDownload(track) } label: {
                    Label(SFText.t("menu.download.remove"), systemImage: "trash")
                }
            }
        }
    }
}

/// Download button of an album, playlist or Liked Songs page (SF DownloadButton): arrow, ring while downloading,
/// filled when done; tapping it again asks "Remove Downloads?" (with "Retry Songs That Didn't Download" when some
/// failed). `prepare` runs before queueing (the album is saved to the library).
struct CollectionDownloadButton: View {
    let store: DownloadsStore
    let kind: CollectionKind
    let id: String
    let title: String
    let tracks: [Track]
    var prepare: (() async throws -> Void)?
    var onColor = false
    @State private var confirm = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let v = store.collectionView(kind, id, trackIds: DownloadView.uniqueTrackIds(tracks))
        Button {
            if case .none = v.state { store.downloadCollection(kind, id, tracks, prepare: prepare) } else { confirm = true }
        } label: {
            DownloadButtonFace(shape: DownloadView.buttonShape(v.state), fraction: v.fraction, ink: .of(scheme, onColor: onColor))
        }
        .buttonStyle(PressOpacityStyle())
        // an empty collection cannot start a download, but one already downloaded (then emptied) can still be removed
        .disabled(tracks.isEmpty && v.state == .none)
        .accessibilityLabel(DownloadView.a11yLabel(v.state, store.pause, SFText.translator))
        .accessibilityHint(SFText.t(v.state == .none ? "downloads.a11y.hintDownload" : "downloads.a11y.hintRemove"))
        .alert(SFText.t("downloads.removeConfirm.title"), isPresented: $confirm) {
            if case .incomplete = v.state {
                Button(SFText.t("downloads.removeConfirm.retry")) { store.downloadCollection(kind, id, tracks, prepare: prepare) }
            }
            Button(SFText.t("common.remove"), role: .destructive) { store.removeCollectionDownload(kind, id) }
            Button(SFText.t("common.cancel"), role: .cancel) {}
        } message: {
            Text(SFText.t("downloads.removeConfirm.message", ["title": .string(title)]))
        }
    }
}

/// Line under the page title (SF CollectionDownloadStatus): "Downloading · 18 of 42", the queue pause, "Downloaded";
/// nothing when the collection is not downloaded. 13/600, accent (white at 72 % on cover pages).
struct CollectionDownloadStatus: View {
    let store: DownloadsStore
    let kind: CollectionKind
    let id: String
    let tracks: [Track]
    var onColor = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let v = store.collectionView(kind, id, trackIds: DownloadView.uniqueTrackIds(tracks))
        if let text = DownloadView.label(v.state, store.pause, SFText.translator) {
            Text(text).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
                .foregroundStyle(onColor ? SFTheme.onColorSecondary : SFTheme.accent(scheme))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

/// "Downloaded" mark before the subtitle of Library rows (SF CollectionDownloadMark: filled circle 13 pt).
struct CollectionDownloadMark: View {
    let kind: CollectionKind
    let id: String
    @Environment(\.musicDownloads) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let store, store.isCollectionDownloaded(kind, id) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(SFTheme.accent(scheme))
                .accessibilityLabel(SFText.t("downloads.a11y.markDownloaded"))
        }
    }
}
