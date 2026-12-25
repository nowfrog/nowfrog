import SwiftUI
import UIKit
import NowfrogCore

/// The covers of the year's top titles (`WrappedYear.covers`: ids and titles only). The images come from the caches the
/// sections already keep on the phone (posters, album art, book and game covers): nothing is bundled or uploaded. A
/// cover that cannot be found is a framed tile with its title in the theme's type.
@MainActor
enum WrappedCoverImages {
    static func load(_ cover: WrappedCover, snapshot: WrappedSnapshot, env: AppEnvironment, px: Int = 600) async -> UIImage? {
        switch cover.kind {
        case .show:
            guard let link = TVImageMemory.https(env.tvShows.doc.shows[cover.id]?.image?.large) else { return nil }
            return await TVImageMemory.shared.load(link)
        case .movie:
            guard let id = Int(cover.id),
                  let movie = env.movies.catalog.watchEvents().first(where: { $0.id == id && $0.posterPath != nil }),
                  let url = MovieImages.poster(movie.posterPath, size: .w500) else { return nil }
            return await MoviesImageCache.shared.image([url], maxPixel: CGFloat(px))
        case .album:
            let tracks = snapshot.data.music?.soundtrack ?? []
            let track = tracks.first { $0.albumId == cover.id || "track:\($0.id)" == cover.id }
            guard let art = track?.artworkUrl, !art.isEmpty else { return nil }
            return await ArtworkImageCache.shared.load(art, px: px)
        case .book:
            guard let book = env.books.library.books.first(where: { $0.id == cover.id }),
                  let source = await env.books.coverSource(book) else { return nil }
            return await env.books.covers.image(for: source, maxPixel: CGFloat(px))
        case .game:
            guard let game = env.games.game(cover.id) else { return nil }
            for s in GameCover.sources(game) {
                let source: GameImageLoader.Source
                switch s {
                case .remote(let u): source = .remote(u)
                case .asset(let n): source = .asset(.covers, n)
                }
                if let img = await env.games.images.image(source, px: px) { return img }
            }
            return nil
        }
    }

    /// The images of `covers` that can be found, by cover id (for the share card, drawn in one pass).
    static func loadAll(_ covers: [WrappedCover], snapshot: WrappedSnapshot, env: AppEnvironment, px: Int = 400) async -> [String: UIImage] {
        var out: [String: UIImage] = [:]
        for c in covers {
            if let img = await load(c, snapshot: snapshot, env: env, px: px) { out[c.id] = img }
        }
        return out
    }
}

/// One cover in the theme's frame; the title on a framed tile when there is no image.
struct WrappedCoverTile: View {
    let cover: WrappedCover
    let image: UIImage?
    let style: WrappedStyle
    let width: CGFloat
    var prominent = false

    var body: some View {
        let h = width * 1.5
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    style.paper
                    VStack(spacing: 4) {
                        Text(cover.title)
                            .font(style.font(max(11, width / 7), .semibold))
                            .textCase(style.headlineCase)
                            .italic(style.italicHeadlines)
                        if let d = cover.detail {
                            Text(d).font(style.font(max(9, width / 11)))
                                .opacity(0.7)
                        }
                    }
                    .foregroundStyle(style.paperInk)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .padding(width / 10)
                }
            }
        }
        .frame(width: width, height: h)
        .clipped()
        .modifier(WrappedFrame(kind: style.theme.coverStyle, style: style, width: width, prominent: prominent))
        .accessibilityLabel(cover.detail.map { "\(cover.title), \($0)" } ?? cover.title)
    }
}

/// The theme's frame around a cover or a photo.
struct WrappedFrame: ViewModifier {
    let kind: WrappedCoverStyle
    let style: WrappedStyle
    let width: CGFloat
    var prominent = false

    private var gold: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xF3D98B), Color(hex: 0xB8862F), Color(hex: 0xE9C66A), Color(hex: 0x8C6420)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func body(content: Content) -> some View {
        let b = max(3, width * 0.06)
        switch kind {
        case .galleryWall:
            content
                .padding(b * 0.6).background(Color(hex: 0xF1E8D4))
                .padding(b).background(gold)
                .shadow(color: .black.opacity(0.45), radius: 10, x: 4, y: 8)
        case .diagonalFlow:
            content
                .overlay(alignment: .leading) { Rectangle().fill(style.accent).frame(width: b * 0.8) }
                .shadow(color: style.accent.opacity(0.35), radius: 0, x: b * 1.2, y: b * 1.2)
        case .printSeries:
            content
                .padding(b * 0.5).background(Color(hex: 0xF3EBD8))
                .overlay(alignment: .bottomTrailing) {
                    Rectangle().fill(style.accent).frame(width: b * 2.4, height: b * 2.4).padding(b)
                }
                .shadow(color: .black.opacity(0.3), radius: 4, y: 3)
        case .leaningCanvases:
            content
                .padding(b).background(style.accent)
                .shadow(color: .black.opacity(0.4), radius: 8, x: 3, y: 6)
        case .candlelitOvals:
            content
                .clipShape(Ellipse())
                .padding(b * 0.4).background(Ellipse().fill(.black))
                .padding(b * 0.7).background(Ellipse().fill(gold))
                .shadow(color: Color(hex: 0xFFB54A).opacity(prominent ? 0.45 : 0.25), radius: prominent ? 24 : 10)
        case .altarpiece:
            content
                .clipShape(WrappedArchTop())
                .padding(b * 0.7).background(WrappedArchTop().fill(gold))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 6)
        case .sketchbook:
            content
                .padding(b).padding(.bottom, b * 1.6).background(Color(hex: 0xF7F3EA))
                .overlay(alignment: .top) { Circle().fill(style.accent).frame(width: b * 1.6).offset(y: b * 0.4) }
                .shadow(color: .black.opacity(0.35), radius: 6, x: 2, y: 5)
        case .archedPanels:
            content
                .clipShape(WrappedArchTop())
                .padding(b * 0.5).background(WrappedArchTop().fill(style.background))
                .overlay(WrappedArchTop().stroke(style.accent, lineWidth: max(1, b * 0.35)))
        case .cabinet:
            content
                .padding(b * 0.4).background(.black)
                .padding(b).background(LinearGradient(colors: [Color(hex: 0x5A3A22), Color(hex: 0x2E1C10)],
                                                      startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.5), radius: 6, y: 4)
        case .orbit:
            content
                .clipShape(RoundedRectangle(cornerRadius: width * 0.08, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: width * 0.08, style: .continuous)
                    .stroke(style.accent.opacity(0.8), lineWidth: 1))
                .shadow(color: style.accent.opacity(0.5), radius: prominent ? 18 : 8)
        }
    }
}

/// A panel with a round arch on top (altarpieces, Art Nouveau posters).
struct WrappedArchTop: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let radius = r.width / 2
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + radius), radius: radius, startAngle: .degrees(180),
                 endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Where a cover sits in a theme's layout (0 = the top title), its width and angle, and where it comes in from.
struct WrappedCoverPlace {
    var center: CGPoint
    var width: CGFloat
    var angle: Double = 0
    var enter: CGSize = .zero
}

/// A page's covers laid out the theme's way: the top title enters large with a small zoom, before the numbers; the
/// others follow it in. Drawn ahead on the pages next to the one on screen (covers already loaded), they come in each
/// time their page becomes `active` and go back to their start, without animating, when it stops being.
struct WrappedCoverStage: View {
    let covers: [WrappedCover]
    let snapshot: WrappedSnapshot
    let style: WrappedStyle
    let animate: Bool
    var active = true
    @Environment(AppEnvironment.self) private var env
    @State private var images: [String: UIImage] = [:]
    @State private var shown = false

    static let height: CGFloat = 230

    var body: some View {
        GeometryReader { geo in
            let shownCovers = Array(covers.prefix(5))
            let kind = style.theme.coverStyle
            ZStack(alignment: .topLeading) {
                if kind == .diagonalFlow {
                    WrappedSpeedLines(color: style.accent).opacity(shown ? 0.8 : 0)
                }
                if kind == .orbit {
                    Ellipse().stroke(style.accent.opacity(0.35), lineWidth: 1)
                        .frame(width: geo.size.width * 0.95, height: geo.size.height * 0.62)
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.52)
                }
                // the others first (behind), the top title last (on top)
                ForEach(Array(shownCovers.enumerated()).reversed(), id: \.element.id) { i, c in
                    let p = Self.place(kind, index: i, count: shownCovers.count, in: geo.size)
                    WrappedCoverTile(cover: c, image: images[c.id], style: style, width: p.width, prominent: i == 0)
                        .rotationEffect(.degrees(p.angle))
                        .position(p.center)
                        .scaleEffect(i == 0 && !shown ? 0.86 : 1, anchor: .center)
                        .opacity(shown ? 1 : 0)
                        .offset(x: shown ? 0 : p.enter.width, y: shown ? 0 : p.enter.height)
                        .animation(entrance(i), value: shown)
                }
            }
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .task(id: covers.map(\.id)) {
            for c in covers.prefix(5) where images[c.id] == nil {
                if let img = await WrappedCoverImages.load(c, snapshot: snapshot, env: env) { images[c.id] = img }
            }
        }
        .onAppear { reveal() }
        .onChange(of: active) { reveal() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Top titles: " + covers.prefix(5).map(\.title).joined(separator: ", "))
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

    /// The top title springs in with its zoom; the others follow, one after another (no animation going back).
    private func entrance(_ i: Int) -> Animation? {
        guard animate, shown else { return nil }
        if i == 0 { return Animation.spring(duration: 0.7, bounce: 0.2) }
        return Animation.easeOut(duration: 0.6).delay(0.25 + Double(i) * 0.08)
    }

    static func place(_ kind: WrappedCoverStyle, index i: Int, count n: Int, in box: CGSize) -> WrappedCoverPlace {
        let w = box.width, h = box.height
        let big: CGFloat = min(118, h / 1.5 * 0.8), small: CGFloat = min(60, h / 1.5 * 0.48)
        let k = CGFloat(i)
        switch kind {
        case .galleryWall:
            // hung on a wall: the big one left, the small ones in two rows beside it
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: big / 2 + 16, y: h / 2), width: big) }
            let col = CGFloat((i - 1) % 2), row = CGFloat((i - 1) / 2)
            return WrappedCoverPlace(center: CGPoint(x: big + 74 + col * (small + 28), y: h * 0.28 + row * (small * 1.5 + 24)),
                                     width: small, enter: CGSize(width: 0, height: 8))
        case .diagonalFlow:
            // a stream rising to the right
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: big / 2 + 12, y: h * 0.58), width: big, angle: -10) }
            return WrappedCoverPlace(center: CGPoint(x: big + 34 + (k - 1) * small, y: h * 0.62 - (k - 1) * 30),
                                     width: small, angle: -10, enter: CGSize(width: -60, height: 40))
        case .printSeries:
            let pw = min(big * 0.8, (w - 20) / CGFloat(max(n, 1)) - 10)
            return WrappedCoverPlace(center: CGPoint(x: 12 + pw / 2 + k * (pw + 10), y: h / 2), width: i == 0 ? pw : pw * 0.86,
                                     enter: CGSize(width: 0, height: 14))
        case .leaningCanvases:
            let angles: [Double] = [-4, 6, -7, 5, -3]
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: big / 2 + 18, y: h / 2), width: big, angle: angles[0]) }
            return WrappedCoverPlace(center: CGPoint(x: big + 44 + (k - 1) * small * 0.8, y: h * 0.56 + (i % 2 == 0 ? -14 : 10)),
                                     width: small, angle: angles[i % 5], enter: CGSize(width: 0, height: 20))
        case .candlelitOvals:
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: w / 2, y: h / 2), width: big * 0.92) }
            let side: CGFloat = i % 2 == 1 ? -1 : 1, step = CGFloat((i + 1) / 2)
            return WrappedCoverPlace(center: CGPoint(x: w / 2 + side * (big * 0.55 + step * small * 0.95), y: h * 0.55),
                                     width: small * 0.9, enter: CGSize(width: side * 20, height: 0))
        case .altarpiece:
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: w / 2, y: h / 2), width: big * 0.9) }
            let side: CGFloat = i % 2 == 1 ? -1 : 1, step = CGFloat((i + 1) / 2)
            let sw = small * (step == 1 ? 1.05 : 0.8)
            return WrappedCoverPlace(center: CGPoint(x: w / 2 + side * (big * 0.45 + 10 + (step - 0.5) * (sw + 8)), y: h / 2 + 10 * step),
                                     width: sw, enter: CGSize(width: 0, height: 12))
        case .sketchbook:
            let angles: [Double] = [-3, 8, -9, 4, -6]
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: big / 2 + 22, y: h / 2), width: big, angle: angles[0]) }
            return WrappedCoverPlace(center: CGPoint(x: big + 48 + (k - 1) * small * 0.78, y: h * 0.45 + (i % 2 == 0 ? 26 : -18)),
                                     width: small, angle: angles[i % 5], enter: CGSize(width: 10, height: -10))
        case .archedPanels:
            let pw = min(big * 0.8, (w - 20) / CGFloat(max(n, 1)) - 12)
            return WrappedCoverPlace(center: CGPoint(x: 12 + pw / 2 + k * (pw + 12), y: h / 2 + (i == 0 ? 0 : 12)),
                                     width: i == 0 ? pw : pw * 0.85, enter: CGSize(width: 0, height: 16))
        case .cabinet:
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: big / 2 + 14, y: h / 2), width: big) }
            let col = CGFloat((i - 1) % 2), row = CGFloat((i - 1) / 2)
            return WrappedCoverPlace(center: CGPoint(x: big + 54 + col * (small + 20), y: h * 0.27 + row * (small * 1.5 + 16)), width: small)
        case .orbit:
            if i == 0 { return WrappedCoverPlace(center: CGPoint(x: w / 2, y: h * 0.5), width: big * 0.85) }
            let angle = Double(i - 1) / Double(max(n - 1, 1)) * 2 * .pi + .pi / 5
            return WrappedCoverPlace(center: CGPoint(x: w / 2 + cos(angle) * w * 0.4, y: h * 0.52 + sin(angle) * h * 0.28),
                                     width: small * 0.8, enter: CGSize(width: -cos(angle) * 30, height: -sin(angle) * 30))
        }
    }
}

/// Futurism's lines of force behind the stream of covers.
struct WrappedSpeedLines: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            for i in 0..<6 {
                let y = size.height * (0.15 + Double(i) * 0.13)
                var p = Path()
                p.move(to: CGPoint(x: size.width * 0.35, y: y + 40))
                p.addLine(to: CGPoint(x: size.width, y: y - 50))
                ctx.stroke(p, with: .color(color.opacity(0.18 + Double(i % 3) * 0.08)), lineWidth: CGFloat(1 + i % 3))
            }
        }
    }
}

/// The share card's row of the year's top covers (images already loaded: the card is drawn in one pass).
struct WrappedCoverRow: View {
    let covers: [WrappedCover]
    let images: [String: UIImage]
    let style: WrappedStyle
    let width: CGFloat

    var body: some View {
        HStack(spacing: width * 0.22) {
            ForEach(covers, id: \.self) { c in
                WrappedCoverTile(cover: c, image: images[c.id], style: style, width: width)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Top titles: " + covers.map(\.title).joined(separator: ", "))
    }
}
