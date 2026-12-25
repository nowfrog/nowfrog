import SwiftUI
import UIKit
import NowfrogCore

/// "Your year in pictures": the mosaic (one real photo per month, from the phone's own thumbnails, framed the theme's
/// way) and the most photographed people by the names given to faces. Shown in the app only: nothing here is sent
/// anywhere, and the share card carries the numbers alone unless the owner adds the photos at share time.
struct WrappedPhotosMosaic: View {
    let photos: WrappedYear.Photos
    let style: WrappedStyle
    let animate: Bool
    /// Off while the page is drawn ahead next to the one on screen: the mosaic comes in when it becomes active.
    var active = true
    @Environment(AppEnvironment.self) private var env
    @State private var shown = false

    var body: some View {
        let entries = Self.entries(photos.mosaic, env: env)
        VStack(alignment: .leading, spacing: 12) {
            if !entries.isEmpty {
                let columns = entries.count > 8 ? 4 : 3
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { PhotoThumb(entry: e) }
                            .clipped()
                            .modifier(WrappedFrame(kind: style.theme.coverStyle, style: style, width: 70))
                            .rotationEffect(.degrees(Self.tilt(style.theme.coverStyle, i)))
                            .opacity(shown ? 1 : 0)
                            .scaleEffect(shown ? 1 : 0.9)
                            .animation(animate && shown ? .easeOut(duration: 0.5).delay(0.1 + Double(i) * 0.05) : nil, value: shown)
                    }
                }
                .frame(maxWidth: 360)
            }
            if !photos.people.isEmpty {
                // names only in the app (never in the lines, the snapshot's words or the default share card)
                HStack(spacing: 8) {
                    ForEach(photos.people.prefix(4), id: \.name) { p in
                        Text("\(p.name) · \(WrappedFormat.number(p.count))")
                            .font(style.font(13, .semibold))
                            .foregroundStyle(style.ink)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(style.accent.opacity(0.28), in: Capsule())
                    }
                }
                .opacity(shown ? 1 : 0)
                .animation(animate && shown ? .easeOut(duration: 0.5).delay(0.6) : nil, value: shown)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Most photographed: " + photos.people.prefix(4).map(\.name).joined(separator: ", "))
            }
        }
        .allowsHitTesting(false)
        .onAppear { reveal() }
        .onChange(of: active) { reveal() }
    }

    private func reveal() {
        if active {
            shown = true
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { shown = false }
        }
    }

    /// The saved ids still on the phone (a photo deleted since is skipped).
    static func entries(_ ids: [String], env: AppEnvironment) -> [PhotoEntry] {
        let model = env.photos
        let visible = WrappedPhotoMosaic.visible(ids) { id in
            model.byID[id] != nil && !model.library.isDeleted(id)
        }
        return visible.compactMap { id in model.byID[id].map { model.photos[$0] } }
    }

    static func tilt(_ kind: WrappedCoverStyle, _ i: Int) -> Double {
        switch kind {
        case .leaningCanvases, .sketchbook: return [-3, 2.5, -1.5, 3, -2.5, 1.5][i % 6]
        case .diagonalFlow: return -6
        default: return 0
        }
    }

    /// Thumbnails of the mosaic for the share card (only when the owner turned photos on for that share).
    @MainActor static func images(_ ids: [String], env: AppEnvironment, max: Int = 6) async -> [UIImage] {
        var out: [UIImage] = []
        for e in entries(ids, env: env).prefix(max) {
            if let img = env.photos.thumbs.cached(e.id) { out.append(img) } else if let img = await env.photos.thumbs.image(for: e) { out.append(img) }
        }
        return out
    }
}
