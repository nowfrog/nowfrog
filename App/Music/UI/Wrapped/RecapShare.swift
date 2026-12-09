import NowfrogCore
import SwiftUI
import UIKit

/// Card to share (SF `ShareCard.tsx`): a 9:16 view of 360×640 pt rendered at 1080×1920 px. Only year, minutes,
/// artist and song of the year, first 5 artists and first 5 songs and the brand: no profile name nor other data.
/// Fixed sizes and texts (no Dynamic Type): the image always comes out the same. Images are passed in already loaded
/// (ImageRenderer draws one frame, it does not wait for downloads).
struct RecapShareCard: View {
    let data: WrappedData
    let artistImage: UIImage?
    let trackImage: UIImage?

    static let size = CGSize(width: 360, height: 640)
    /// 1080 px wide.
    static let scale: CGFloat = 3
    static let heroSize: CGFloat = 76
    /// Entries per column.
    private static let top = 5

    var body: some View {
        ZStack(alignment: .topLeading) {
            RecapStyle.mockupBase
            Circle()
                .fill(RecapStyle.accent.opacity(0.35))
                .frame(width: 320, height: 320)
                .position(x: Self.size.width + 100 - 160, y: -120 + 160)
            content
            Text(verbatim: "Spotifrog")
                .font(.system(size: 16, weight: .heavy))
                .tracking(1)
                .foregroundStyle(RecapStyle.soft)
                .lineLimit(1)
                .frame(width: Self.size.width - 48)
                .position(x: Self.size.width / 2, y: Self.size.height - 28 - 10)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(RecapText.year(data.year))
                .font(.system(size: 72, weight: .heavy))
                .tracking(-2)
                .foregroundStyle(RecapStyle.text)
            Text(SFText.t("wrapped.share.minutes", ["count": .number(jsRound(data.totals.minutes))]))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(RecapStyle.soft)
                .padding(.top, 2)
                .padding(.bottom, 20)
            if let artist = data.artists.first {
                hero(label: SFText.t("wrapped.shareCard.artist"), name: artist.name, sub: nil) { artistArt(artist) }
            }
            if let track = data.tracks.first?.track {
                let artists = RecapText.artists(track)
                hero(label: SFText.t("wrapped.shareCard.track"), name: track.title, sub: artists.isEmpty ? nil : artists) {
                    trackArt
                }
            }
            HStack(alignment: .top, spacing: 16) {
                column(SFText.t("wrapped.share.topArtists"), data.artists.prefix(Self.top).map(\.name))
                column(SFText.t("wrapped.share.topTracks"), data.tracks.prefix(Self.top).map(\.track.title))
            }
            .padding(.top, 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .padding(.bottom, 64)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .bold))
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundStyle(RecapStyle.accent)
    }

    private func hero<Art: View>(label title: String, name: String, sub: String?, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: 14) {
            art()
            VStack(alignment: .leading, spacing: 0) {
                label(title)
                Text(name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(RecapStyle.text)
                    .lineLimit(2)
                    .padding(.top, 2)
                if let sub {
                    Text(sub)
                        .font(.system(size: 14))
                        .foregroundStyle(RecapStyle.soft)
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, 16)
    }

    @ViewBuilder private func artistArt(_ artist: WrappedArtist) -> some View {
        let size = Self.heroSize
        if let artistImage {
            Image(uiImage: artistImage).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else if artist.artist.artworkUrl != nil {
            Circle().fill(SFTheme.fill(.dark)).frame(width: size, height: size)
        } else {
            let initial = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? ""
            Circle().fill(SFTheme.fill(.dark)).frame(width: size, height: size)
                .overlay {
                    Text(initial)
                        .font(.system(size: (size * 0.4).rounded(), weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(.dark))
                }
        }
    }

    @ViewBuilder private var trackArt: some View {
        let size = Self.heroSize
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if let trackImage {
            Image(uiImage: trackImage).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(shape)
        } else {
            shape.fill(SFTheme.fill(.dark)).frame(width: size, height: size)
                .overlay { Image(systemName: "music.note").foregroundStyle(SFTheme.secondaryText(.dark)) }
        }
    }

    private func column(_ title: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label(title)
            ForEach(names.indices, id: \.self) { i in
                Text(SFText.t("wrapped.share.item", ["rank": .string(String(i + 1)), "name": .string(names[i])]))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(RecapStyle.text)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sharing the recap (SF `platform/shareImage.ts`): the share card rendered to a 1080×1920 image and the share sheet;
/// without an image (rendering failed) the text only.
@MainActor
enum RecapShare {
    /// Longest wait (SF IMAGES_MAX_WAIT_MS) for the card's artist photo and cover before rendering anyway.
    static let imagesMaxWait: Duration = .milliseconds(1500)

    /// Loads an artwork for the share card at the rendered size (memory cache, offline file first).
    static func loadImage(_ url: String) async -> UIImage? {
        let px = ArtworkSize.bucket(Int((RecapShareCard.heroSize * RecapShareCard.scale).rounded(.up)))
        let offline = OfflineArtwork.shared
        let source = ArtworkSize.atSize(url, px, local: { name in offline.local(name).map { "\($0)#\(px)" } })
        guard let source else { return nil }
        return await ArtworkImageCache.shared.load(source, px: px)
    }

    static func render(_ data: WrappedData, artist: UIImage?, track: UIImage?) -> UIImage? {
        let renderer = ImageRenderer(content: RecapShareCard(data: data, artistImage: artist, trackImage: track))
        renderer.scale = RecapShareCard.scale
        renderer.proposedSize = ProposedViewSize(RecapShareCard.size)
        renderer.isOpaque = true
        return renderer.uiImage
    }

    /// Opens the share sheet over the topmost presented screen (the Wrapped cover): the image with the share text, or
    /// the text alone.
    static func present(image: UIImage?, text: String) {
        guard let top = topController() else { return }
        var items: [Any] = []
        if let image { items.append(image) }
        items.append(text)
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY, width: 0, height: 0)
        }
        top.present(sheet, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        guard var top = window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        return top
    }
}
