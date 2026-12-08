import SwiftUI
import NowfrogCore

/// HalfFrog's 10-star rating, read-only (full, half, empty stars).
struct GameStarsView: View {
    let rating: Double
    var size: CGFloat = 12

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...10, id: \.self) { n in
                Image(systemName: symbol(n))
                    .font(.system(size: size))
                    .foregroundStyle(Double(n) - 0.5 <= rating ? GamesPalette.star : Color(.tertiaryLabel))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rating > 0 ? "\(GameFormat.ratingText(rating)) out of 10" : "Unrated")
    }

    private func symbol(_ n: Int) -> String {
        if Double(n) <= rating { return "star.fill" }
        if Double(n) - 0.5 <= rating { return "star.leadinghalf.filled" }
        return "star"
    }
}

/// The editable rating: tap or slide across the stars; the left half of a star gives a half point.
/// Clearing is an explicit button (the web cleared on a second tap of the same star, so a rating was easy to
/// lose by accident: dossier bug 20).
struct GameRatingPicker: View {
    @Binding var rating: Double
    var size: CGFloat = 26
    var showsClear = true

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(1...10, id: \.self) { n in
                        Image(systemName: symbol(n))
                            .font(.system(size: size * 0.8))
                            .foregroundStyle(Double(n) - 0.5 <= rating ? GamesPalette.star : Color(.tertiaryLabel))
                            .frame(width: geo.size.width / 10, height: geo.size.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let w = max(1, geo.size.width)
                    let raw = (value.location.x / w * 20).rounded(.up) / 2
                    let v = min(10, max(0.5, raw))
                    if v != rating { rating = v }
                })
            }
            .frame(height: size)
            if showsClear && rating > 0 {
                Button {
                    rating = 0
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear rating")
            }
        }
        .sensoryFeedback(.selection, trigger: rating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rating")
        .accessibilityValue(rating > 0 ? "\(GameFormat.ratingText(rating)) out of 10" : "Unrated")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: rating = min(10, rating + 0.5)
            case .decrement: rating = max(0, rating - 0.5)
            @unknown default: break
            }
        }
    }

    private func symbol(_ n: Int) -> String {
        if Double(n) <= rating { return "star.fill" }
        if Double(n) - 0.5 <= rating { return "star.leadinghalf.filled" }
        return "star"
    }
}

/// The three round status buttons of the game sheet (backlog / playing / completed).
struct GameStatusSwitcher: View {
    let status: GameStatus
    let onChange: (GameStatus) -> Void

    var body: some View {
        HStack(spacing: 22) {
            ForEach(GameStatus.allCases, id: \.self) { s in
                Button {
                    onChange(s)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: GamesPalette.symbol(s))
                            .font(.system(size: 22, weight: .semibold))
                            .frame(width: 56, height: 56)
                            .foregroundStyle(s == status ? GamesPalette.status(s) : Color.secondary)
                            .background(s == status ? GamesPalette.status(s).opacity(0.16) : Color(.tertiarySystemFill), in: Circle())
                            .overlay(Circle().strokeBorder(s == status ? GamesPalette.status(s) : .clear, lineWidth: 2))
                            .scaleEffect(s == status ? 1.08 : 1)
                        Text(s.label).font(.caption).foregroundStyle(s == status ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(s == status ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: status)
        .animation(.snappy, value: status)
    }
}
