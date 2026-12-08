import SwiftUI
import NowfrogCore

/// Colours of the Life Clock: lived squares, ring and accents.
enum LifeClockPalette {
    static let colors: [Color] = [Color(hex: 0x30d158), Color(hex: 0x0fb5ae), Color(hex: 0x5e5ce6)]
    static let current = Color(hex: 0xff9f0a)
    static var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum ProfileFormat {
    /// "07"
    static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    static func clock(_ a: LifeClock.Age) -> String { "\(two(a.hours)):\(two(a.minutes)):\(two(a.seconds))" }

    static func years(_ y: Double) -> String { y.formatted(.number.precision(.fractionLength(1))) }

    /// The birth instant from a picked day and time of day, read in `calendar`'s zone; without a time it is 12:00.
    static func birth(day: Date, time: Date, timeKnown: Bool, calendar: Calendar) -> Date {
        let d = calendar.dateComponents([.year, .month, .day], from: day)
        let t = calendar.dateComponents([.hour, .minute], from: time)
        return Profile.birthDate(year: d.year ?? 2000, month: d.month ?? 1, day: d.day ?? 1,
                                 hour: timeKnown ? t.hour : nil, minute: timeKnown ? t.minute : nil,
                                 timeZone: calendar.timeZone) ?? day
    }

    static func sex(_ s: Sex?) -> String {
        switch s {
        case .female: return "Female"
        case .male: return "Male"
        case .unspecified: return "Prefer not to say"
        case nil: return "Not set"
        }
    }
}

/// A full-screen step of the first-launch flow: back button, large title, content, buttons pinned at the bottom.
struct StepScaffold<Content: View, Footer: View>: View {
    let title: String
    let subtitle: String?
    let back: (() -> Void)?
    let content: Content
    let footer: Footer

    init(title: String, subtitle: String? = nil, back: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.subtitle = subtitle
        self.back = back
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            if let back {
                HStack {
                    Button(action: back) {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Back")
                    Spacer()
                }
                .frame(height: 52)
                .padding(.horizontal, 20)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle {
                        Text(subtitle)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 12) { footer }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
    }
}

/// Wide primary button label for the glass buttons at the bottom of a step.
struct WideLabel: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        Group {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

/// A big tappable answer.
struct ChoiceRow: View {
    let title: String
    let detail: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    if let detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(selected ? Glass.regular.tint(Color.accentColor.opacity(0.3)).interactive() : Glass.regular.interactive(),
                     in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Dots showing the current question.
struct ProgressDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Color.accentColor : Color.secondary.opacity(i < current ? 0.6 : 0.25))
                    .frame(width: i == current ? 18 : 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Question \(min(current + 1, count)) of \(count)")
    }
}

/// Left-aligned wrapping row of chips.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (positions, CGSize(width: maxX, height: y + rowHeight))
    }
}

/// "+2.5 Active" chip of the estimate breakdown.
struct ContributionChip: View {
    let contribution: LongevityContribution
    let answers: LongevityAnswers

    var body: some View {
        let color: Color = contribution.years > 0 ? .green : contribution.years < 0 ? .orange : .secondary
        HStack(spacing: 6) {
            Text(LongevityCopy.signed(contribution.years))
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
            Text(LongevityCopy.answerLabel(contribution.question, in: answers))
                .font(.subheadline)
        }
        .foregroundStyle(color)
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(color.opacity(0.14), in: .capsule)
        .accessibilityElement(children: .combine)
    }
}
