import SwiftUI
import UIKit
import NowfrogCore

/// The year on one card, like a museum label: the opening painting, the headline numbers (`WrappedSummary`: never
/// counters, notes, sales or money) and the theme. Shown on the last page and shared as an image.
struct WrappedSummaryCard: View {
    let snapshot: WrappedSnapshot
    let theme: any WrappedTheme
    /// Fixed sizes for the shared image.
    var fixed = false
    /// The covers' images (the shared image is drawn in one pass, so they are loaded before; on screen they load here).
    var coverImages: [String: UIImage] = [:]
    /// Added to a shared image only when the owner turns photos on for that share (off by default).
    var photoImages: [UIImage] = []
    var people: [String] = []
    @Environment(AppEnvironment.self) private var env
    @State private var loaded: [String: UIImage] = [:]

    var body: some View {
        let style = WrappedStyle(theme: theme)
        let rows = WrappedSummary.rows(snapshot.data)
        let cover = theme.painting(for: .opening)
        VStack(alignment: .leading, spacing: 0) {
            WrappedPaintingView(painting: cover, moving: false)
                .frame(height: fixed ? (photoImages.isEmpty && people.isEmpty ? (snapshot.data.shareCovers.isEmpty ? 250 : 180) : 120) : 150)
                .clipped()
            VStack(alignment: .leading, spacing: fixed ? 14 : 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("nowfrog Wrapped")
                        .font(style.font(fixed ? 15 : 13, .semibold))
                        .tracking(1.6)
                        .textCase(.uppercase)
                    Spacer()
                    Text(String(snapshot.year))
                        .font(style.font(fixed ? 30 : 24, .semibold))
                        .italic()
                }
                .foregroundStyle(style.paperInk)
                Rectangle().fill(style.paperInk.opacity(0.2)).frame(height: 1)
                let covers = snapshot.data.shareCovers
                if !covers.isEmpty {
                    WrappedCoverRow(covers: covers, images: coverImages.merging(loaded) { a, _ in a }, style: style,
                                    width: fixed ? 50 : 40)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, fixed ? 6 : 2)
                }
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(row.label)
                            .font(style.font(fixed ? 15 : 13))
                            .foregroundStyle(style.paperInk.opacity(0.7))
                        Spacer(minLength: 8)
                        Text(row.value)
                            .font(style.font(fixed ? 19 : 16, .semibold))
                            .foregroundStyle(style.paperInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                if !photoImages.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(photoImages.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(width: 46, height: 46).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }
                if !people.isEmpty {
                    Text("With " + people.joined(separator: ", "))
                        .font(style.font(fixed ? 13 : 12))
                        .foregroundStyle(style.paperInk.opacity(0.75))
                        .lineLimit(1)
                }
                Rectangle().fill(style.paperInk.opacity(0.2)).frame(height: 1)
                Text("\(theme.name) · \(cover.title), \(cover.artist)")
                    .font(style.font(fixed ? 12 : 11).italic())
                    .foregroundStyle(style.paperInk.opacity(0.6))
                    .lineLimit(2)
            }
            .padding(fixed ? 24 : 16)
        }
        .background(style.paper)
        .clipShape(RoundedRectangle(cornerRadius: fixed ? 0 : 14, style: .continuous))
        .shadow(color: .black.opacity(fixed ? 0 : 0.35), radius: 18, y: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Summary: " + rows.map { "\($0.label) \($0.value)" }.joined(separator: ", "))
        .task(id: snapshot.year) {
            guard !fixed, coverImages.isEmpty else { return }
            loaded = await WrappedCoverImages.loadAll(snapshot.data.shareCovers, snapshot: snapshot, env: env)
        }
    }

    static let shareSize = CGSize(width: 360, height: 640)

    /// 1080 × 1920: the story size of the social networks.
    @MainActor static func render(_ snapshot: WrappedSnapshot, theme: any WrappedTheme, env: AppEnvironment,
                                  coverImages: [String: UIImage] = [:], photoImages: [UIImage] = [],
                                  people: [String] = []) -> UIImage? {
        let style = WrappedStyle(theme: theme)
        let card = WrappedSummaryCard(snapshot: snapshot, theme: theme, fixed: true, coverImages: coverImages,
                                      photoImages: photoImages, people: people)
            .environment(env)
            .frame(width: shareSize.width, height: shareSize.height, alignment: .top)
            .background(style.paper)
            .environment(\.colorScheme, .light)
            .transaction { $0.disablesAnimations = true }
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        renderer.proposedSize = ProposedViewSize(shareSize)
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

/// "Share" on the last page: the summary card as an image through the share sheet. The story pauses meanwhile.
struct WrappedShareButton: View {
    let snapshot: WrappedSnapshot
    let theme: any WrappedTheme
    let style: WrappedStyle
    /// The photos and names on the card when the switch is on (loaded by the page, shown on its card too).
    let extras: WrappedSharePhotos
    /// Photos and people on the shared image: off unless turned on for this share.
    @Binding var withPhotos: Bool
    let onSheet: (Bool) -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let image {
                    ShareLink(item: Image(uiImage: image),
                              preview: SharePreview("My \(String(snapshot.year)) Wrapped", image: Image(uiImage: image))) {
                        label
                    }
                    .simultaneousGesture(TapGesture().onEnded { onSheet(true) })
                } else {
                    label.opacity(0.5)
                }
            }
            if let p = snapshot.data.photos, !p.mosaic.isEmpty || !p.people.isEmpty {
                Toggle(isOn: $withPhotos) {
                    Text("Add my photos and people")
                        .font(style.font(14))
                        .foregroundStyle(style.ink)
                }
                .tint(style.accent)
                .frame(maxWidth: 300)
                if withPhotos && extras.loaded && extras.isEmpty {
                    Text("No photos of this year on this iPhone yet")
                        .font(style.font(12).italic())
                        .foregroundStyle(style.ink.opacity(0.75))
                }
            }
        }
        .task(id: ShareState(on: withPhotos, extras: extras)) {
            image = nil
            // the switch is on but the page is still loading the photos: the image waits for them
            if withPhotos && extras.isEmpty && !extras.loaded { return }
            // the opening painting decoded through the cache, not on the main thread while the card is drawn
            await WrappedPaintingCache.shared.prepare([theme.painting(for: .opening).asset])
            let covers = await WrappedCoverImages.loadAll(snapshot.data.shareCovers, snapshot: snapshot, env: env)
            guard !Task.isCancelled else { return }
            image = WrappedSummaryCard.render(snapshot, theme: theme, env: env, coverImages: covers,
                                              photoImages: extras.images, people: extras.people)
        }
        .onDisappear { onSheet(false) }
    }

    /// What the shared image depends on: the switch (so turning it off while photos load still redraws) and the extras.
    private struct ShareState: Equatable {
        let on: Bool
        let extras: WrappedSharePhotos
    }

    private var label: some View {
        Label("Share", systemImage: "square.and.arrow.up")
            .font(style.font(17, .semibold))
            .foregroundStyle(style.paperInk)
            .padding(.horizontal, 24)
            .frame(height: 48)
            .background(style.paper, in: Capsule())
            .contentShape(Capsule())
    }
}

/// The photos and names added to the share card when the owner turns them on (never by default). Read from the phone's
/// own thumbnails and the names given to faces; nothing leaves the phone unless the owner shares the image.
struct WrappedSharePhotos: Equatable {
    var images: [UIImage]
    var people: [String]
    /// True once a load finished (an empty result then means there is nothing to add, not "still loading").
    var loaded: Bool

    static var none: WrappedSharePhotos { WrappedSharePhotos(images: [], people: [], loaded: false) }
    var isEmpty: Bool { images.isEmpty && people.isEmpty }

    @MainActor static func load(_ snapshot: WrappedSnapshot, env: AppEnvironment) async -> WrappedSharePhotos {
        guard let p = snapshot.data.photos else { return WrappedSharePhotos(images: [], people: [], loaded: true) }
        let images = await WrappedPhotosMosaic.images(p.mosaic, env: env)
        return WrappedSharePhotos(images: images, people: p.people.prefix(3).map(\.name), loaded: true)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.loaded == b.loaded && a.people == b.people && a.images.count == b.images.count
            && zip(a.images, b.images).allSatisfy { $0 === $1 }
    }
}
