import SwiftUI
import NowfrogCore

extension Color {
    /// `Color(lifeHex: "#5E5CE6")`; anything unreadable falls back to indigo.
    init(lifeHex hexString: String) {
        let digits = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(digits, radix: 16) ?? 0x5E5CE6)
    }
}

/// Colours and symbols offered by the Life editors (the files accept any value).
enum LifePalette {
    static let colors: [String] = [
        "#FF453A", "#FF9F0A", "#FFD60A", "#34C759", "#30B0C7", "#3D7BFF",
        "#5E5CE6", "#BF5AF2", "#FF6FAE", "#A2845E", "#8E8E93", "#1C1C1E",
    ]

    static let counterSymbols: [String] = [
        "plus.circle", "cup.and.saucer.fill", "drop.fill", "figure.walk", "figure.run", "dumbbell.fill",
        "bicycle", "book.fill", "pills.fill", "cigarette", "wineglass.fill", "fork.knife",
        "bed.double.fill", "heart.fill", "brain.head.profile", "leaf.fill", "music.note", "gamecontroller.fill",
        "phone.fill", "envelope.fill", "car.fill", "sun.max.fill", "moon.fill", "star.fill",
    ]

    static let listSymbols: [String] = [
        "list.bullet", "bookmark.fill", "cart.fill", "house.fill", "briefcase.fill", "graduationcap.fill",
        "gift.fill", "airplane", "heart.fill", "star.fill", "flag.fill", "tag.fill",
        "pills.fill", "fork.knife", "dumbbell.fill", "book.fill", "tv.fill", "gamecontroller.fill",
        "music.note", "paintbrush.fill", "wrench.and.screwdriver.fill", "creditcard.fill", "pawprint.fill", "leaf.fill",
    ]
}

struct ColorSwatchPicker: View {
    @Binding var selection: String

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(LifePalette.colors, id: \.self) { hex in
                Button {
                    selection = hex
                } label: {
                    Circle()
                        .fill(Color(lifeHex: hex))
                        .frame(width: 34, height: 34)
                        .overlay {
                            if hex.caseInsensitiveCompare(selection) == .orderedSame {
                                Circle().strokeBorder(Color.primary.opacity(0.35), lineWidth: 3).padding(-5)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hex)
                .accessibilityAddTraits(hex.caseInsensitiveCompare(selection) == .orderedSame ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }
}

struct SymbolPicker: View {
    let symbols: [String]
    @Binding var selection: String
    let tint: Color

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(symbols, id: \.self) { name in
                Button {
                    selection = name
                } label: {
                    Image(systemName: name)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .foregroundStyle(selection == name ? Color.white : Color.primary)
                        .background(selection == name ? tint : Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A round coloured badge with a symbol, as in Apple Reminders' lists.
struct SymbolBadge: View {
    let symbol: String
    let colorHex: String
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(lifeHex: colorHex), in: Circle())
            .accessibilityHidden(true)
    }
}

extension Date {
    /// "Today", "Tomorrow", "Yesterday" or a short date, optionally with the time.
    func lifeLabel(withTime: Bool, calendar: Calendar) -> String {
        let time = withTime ? " " + formatted(date: .omitted, time: .shortened) : ""
        if calendar.isDateInToday(self) { return "Today" + time }
        if calendar.isDateInTomorrow(self) { return "Tomorrow" + time }
        if calendar.isDateInYesterday(self) { return "Yesterday" + time }
        return formatted(date: .abbreviated, time: withTime ? .shortened : .omitted)
    }
}
