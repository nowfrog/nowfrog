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
    /// SF default `max(4, round(size × 0.1))`; callers pass 10 (Library rows), 12 (tiles, editor), 0 (page hero).
    var radius: CGFloat?
    @State private var photo: UIImage?
    @Environment(\.colorScheme) private var scheme

    init(summary: PlaylistSummary, size: CGFloat, radius: CGFloat? = nil) {
        self.summary = summary
        self.size = size
        self.radius = radius
        _photo = State(initialValue: PlaylistCoverFiles.url(summary.coverPath).flatMap { CoverThumbnails.cached($0, points: size) })
    }

    private var corner: CGFloat { radius ?? max(4, (size * 0.1).rounded()) }
    private var signature: String {
        summary.coverPath ?? (summary.artworkUrls.count >= 4 ? summary.artworkUrls.prefix(4).joined(separator: "|") : summary.artworkUrls.first ?? "empty")
    }

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .id(signature)
            .transition(.opacity.animation(.easeInOut(duration: 0.25)))
            .task(id: summary.coverPath) {
                guard let url = PlaylistCoverFiles.url(summary.coverPath) else { photo = nil; return }
                photo = await CoverThumbnails.load(url, points: size)
            }
    }

    @ViewBuilder private var content: some View {
        if PlaylistCoverFiles.url(summary.coverPath) != nil {
            if let photo { Image(uiImage: photo).resizable().aspectRatio(contentMode: .fill) } else { SFTheme.fill(scheme) }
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

/// Artist as a circle (SF `ArtistCircle`): round photo and the name under it, centred (13/600, gap 6); without a photo
/// (artists taken from the history) a monogram with the initial. `selected` (first launch): accent ring and check.
struct ArtistCircle: View {
    let artist: ArtistSummary
    let size: CGFloat
    var selected: Bool?
    @Environment(\.colorScheme) private var scheme

    private var initial: String { artist.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "" }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                if artist.artworkUrl != nil {
                    SFArtwork(url: artist.artworkUrl, size: size, radius: size / 2)
                } else {
                    Circle().fill(SFTheme.fill(scheme)).frame(width: size, height: size)
                        .overlay {
                            if initial.isEmpty {
                                Image(systemName: "person.fill").font(.system(size: (size * 0.4).rounded()))
                            } else {
                                Text(initial).font(.system(size: (size * 0.4).rounded(), weight: .bold))
                            }
                        }
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                if selected == true {
                    Circle().strokeBorder(SFTheme.accent(scheme), lineWidth: 3).frame(width: size, height: size)
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(SFTheme.accent(scheme), in: Circle())
                        .overlay(Circle().strokeBorder(SFTheme.background(scheme), lineWidth: 2))
                }
            }
            .frame(width: size, height: size)
            Text(artist.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(SFTheme.text(scheme))
                .lineLimit(1).multilineTextAlignment(.center).frame(width: size)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(artist.name)
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }
}
