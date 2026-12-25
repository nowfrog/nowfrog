import SwiftUI
import NowfrogCore

/// The illustration of a section tile: three SF Symbols layered over the section gradient (a large faint backdrop
/// cropped by the tile edge, the hero symbol, a small accent), in the manner of the Fitness and Shortcuts tiles.
struct SectionArt {
    /// The single symbol for lists, chips and the tab bar.
    let symbol: String
    let backdrop: String
    let hero: String
    let accent: String
    var backdropAngle: Double = -14
    var heroAngle: Double = -8
    var accentAngle: Double = 10

    static func art(for section: AppSection) -> SectionArt {
        switch section {
        case .music: return SectionArt(symbol: "music.note", backdrop: "music.quarternote.3", hero: "headphones", accent: "music.note")
        case .movies: return SectionArt(symbol: "film", backdrop: "film.stack", hero: "film", accent: "popcorn.fill", heroAngle: -12)
        case .tvShows: return SectionArt(symbol: "tv", backdrop: "tv.inset.filled", hero: "tv", accent: "play.circle.fill", heroAngle: -6)
        case .books: return SectionArt(symbol: "book", backdrop: "books.vertical.fill", hero: "book.fill", accent: "bookmark.fill")
        case .games: return SectionArt(symbol: "gamecontroller", backdrop: "gamecontroller", hero: "gamecontroller.fill", accent: "star.fill", heroAngle: -16)
        case .shop: return SectionArt(symbol: "bag", backdrop: "cart.fill", hero: "bag.fill", accent: "tag.fill")
        case .wardrobe: return SectionArt(symbol: "tshirt", backdrop: "hanger", hero: "tshirt.fill", accent: "sparkles", backdropAngle: -8)
        case .journal: return SectionArt(symbol: "book.closed", backdrop: "text.alignleft", hero: "book.closed.fill", accent: "pencil", accentAngle: -30)
        case .exploreit: return SectionArt(symbol: "photo.on.rectangle", backdrop: "map.fill", hero: "photo.on.rectangle.angled", accent: "location.fill")
        case .smileai: return SectionArt(symbol: "face.smiling", backdrop: "face.smiling", hero: "face.smiling.inverse", accent: "sparkles")
        case .social: return SectionArt(symbol: "paperplane", backdrop: "paperplane.fill", hero: "megaphone.fill", accent: "clock.fill", heroAngle: -14)
        case .presence: return SectionArt(symbol: "person.crop.circle", backdrop: "person.2.fill", hero: "person.crop.circle.fill", accent: "checkmark.seal.fill")
        case .rss: return SectionArt(symbol: "dot.radiowaves.up.forward", backdrop: "dot.radiowaves.left.and.right", hero: "newspaper.fill", accent: "dot.radiowaves.up.forward", backdropAngle: 0)
        case .reminders: return SectionArt(symbol: "checklist", backdrop: "checklist", hero: "checklist.checked", accent: "checkmark.circle.fill", heroAngle: -4)
        case .finance: return SectionArt(symbol: "banknote", backdrop: "chart.line.uptrend.xyaxis", hero: "banknote.fill", accent: "eurosign.circle.fill", backdropAngle: 0)
        case .subscriptions: return SectionArt(symbol: "creditcard", backdrop: "repeat", hero: "creditcard.fill", accent: "arrow.triangle.2.circlepath", backdropAngle: -20)
        case .voiceMemos: return SectionArt(symbol: "waveform", backdrop: "waveform", hero: "mic.fill", accent: "waveform.circle.fill", backdropAngle: 0, heroAngle: -6)
        case .calendar: return SectionArt(symbol: "calendar", backdrop: "calendar.day.timeline.left", hero: "calendar", accent: "clock.fill", heroAngle: -6)
        case .notes: return SectionArt(symbol: "note.text", backdrop: "list.bullet", hero: "note.text", accent: "checklist", heroAngle: -4)
        case .counters: return SectionArt(symbol: "plus.circle", backdrop: "number", hero: "plus.circle.fill", accent: "chart.bar.fill", heroAngle: 0)
        case .saved: return SectionArt(symbol: "bookmark", backdrop: "doc.richtext", hero: "bookmark.fill", accent: "arrow.down.circle.fill", heroAngle: -6)
        case .photos: return SectionArt(symbol: "photo.on.rectangle.angled", backdrop: "photo.stack.fill", hero: "photo.fill", accent: "heart.fill", heroAngle: -10)
        case .atlas: return SectionArt(symbol: "globe.europe.africa", backdrop: "map.fill", hero: "globe.europe.africa.fill", accent: "mappin.circle.fill", heroAngle: -8)
        case .inventory: return SectionArt(symbol: "shippingbox", backdrop: "cabinet.fill", hero: "shippingbox.fill", accent: "tag.fill", heroAngle: -10)
        @unknown default: return SectionArt(symbol: "square.grid.2x2", backdrop: "square.grid.2x2.fill", hero: "square.fill", accent: "sparkles")
        }
    }
}

/// The symbols of a `SectionArt`, laid out in a box `height` tall on the trailing side of the tile.
struct SectionArtView: View {
    let art: SectionArt
    let height: CGFloat

    var body: some View {
        ZStack {
            Image(systemName: art.backdrop)
                .font(.system(size: height * 1.0, weight: .bold))
                .foregroundStyle(.white.opacity(0.12))
                .rotationEffect(.degrees(art.backdropAngle))
                .offset(x: height * 0.34, y: -height * 0.16)
            Image(systemName: art.hero)
                .font(.system(size: height * 0.46, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .rotationEffect(.degrees(art.heroAngle))
                .shadow(color: .black.opacity(0.28), radius: height * 0.07, y: height * 0.04)
                .offset(x: -height * 0.02, y: -height * 0.1)
            Image(systemName: art.accent)
                .font(.system(size: height * 0.2, weight: .bold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .white.opacity(0.55))
                .rotationEffect(.degrees(art.accentAngle))
                .shadow(color: .black.opacity(0.22), radius: height * 0.04, y: height * 0.02)
                .offset(x: height * 0.3, y: height * 0.2)
        }
        .frame(width: height * 1.05, height: height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .accessibilityHidden(true)
    }
}

/// A section tile of Library and Life: section gradient, illustration, a soft glow and sheen, title at the bottom.
struct SectionTile: View {
    let entry: SectionEntry
    let height: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: entry.tint, startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.3), .clear], center: .topTrailing, startRadius: 0, endRadius: height * 1.2)
            SectionArtView(art: .art(for: entry.id), height: height)
            // Keeps the title legible over the art.
            LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .bottom, endPoint: .center)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title)
                    .font(.headline.weight(.bold))
                Text(entry.subtitle)
                    .font(.caption.weight(.medium))
                    .opacity(0.85)
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            .padding(.horizontal, 14)
            .padding(.bottom, 11)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(shape)
        .overlay {
            // Sheen on the top edge and a hairline rim: the tile reads as a lit object, not a flat swatch.
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.06)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
        .shadow(color: (entry.tint.last ?? .black).opacity(0.28), radius: 12, y: 6)
        .contentShape(shape)
    }
}

/// Tiles shrink a little when pressed.
struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
