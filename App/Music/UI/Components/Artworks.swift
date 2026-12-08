import NowfrogCore
import SwiftUI

/// Where playlist photos live: Documents/covers (SF `platform/playlistCovers.ts`).
enum PlaylistCoverFiles {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    /// Only paths the app creates (`covers/<one file>`) are ever read or deleted.
    static func url(_ path: String?) -> URL? {
        guard let path, SpotifrogBackup.isCoverPath(path) else { return nil }
        return documents.appendingPathComponent(path)
    }
}

/// Playlist artwork (SF `PlaylistArtwork.tsx`): the user's photo, else a 2×2 mosaic when there are 4 covers, else the
/// first cover, else `music.note.list`. Radius 10 % (minimum 4); a new signature fades in over 250 ms.
struct PlaylistArtwork: View {
    let summary: PlaylistSummary
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    private var radius: CGFloat { max(4, size * 0.1) }
    private var signature: String {
        summary.coverPath ?? (summary.artworkUrls.count >= 4 ? summary.artworkUrls.prefix(4).joined(separator: "|") : summary.artworkUrls.first ?? "empty")
    }

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .id(signature)
            .transition(.opacity.animation(.easeInOut(duration: 0.25)))
    }

    @ViewBuilder private var content: some View {
        if let url = PlaylistCoverFiles.url(summary.coverPath), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else if summary.artworkUrls.count >= 4 {
            let half = size / 2
            VStack(spacing: 0) {
                HStack(spacing: 0) { tile(0, half); tile(1, half) }
                HStack(spacing: 0) { tile(2, half); tile(3, half) }
            }
        } else if let first = summary.artworkUrls.first {
            SFArtwork(url: first, size: size, radius: 0)
        } else {
            SFTheme.fill(scheme).overlay(
                Image(systemName: "music.note.list").font(.system(size: (size * 0.4).rounded())).foregroundStyle(SFTheme.secondaryText(scheme)))
        }
    }

    private func tile(_ i: Int, _ s: CGFloat) -> some View { SFArtwork(url: summary.artworkUrls[i], size: s, radius: 0) }
}

/// Liked songs artwork: 135° gradient accent → #B0124A (dark) / #8E0E35 (light), white heart at 0.43 × size.
struct LikedArtwork: View {
    let size: CGFloat
    var radius: CGFloat?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(colors: [SFTheme.accent(scheme), scheme == .light ? Color(hex: 0x8E0E35) : Color(hex: 0xB0124A)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(Image(systemName: "heart.fill").font(.system(size: size * 0.43)).foregroundStyle(.white))
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius ?? max(4, size * 0.1), style: .continuous))
    }
}

/// Round artist picture (circles in artist rows and Similar artists).
struct ArtistCircle: View {
    let artist: ArtistSummary
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            SFArtwork(url: artist.artworkUrl, size: size, radius: size / 2)
            Text(artist.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(SFTheme.text(scheme))
                .lineLimit(1).frame(width: size + 8)
        }
    }
}
