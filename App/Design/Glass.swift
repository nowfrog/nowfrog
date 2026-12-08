import SwiftUI
import NowfrogCore

extension Color {
    /// `Color(hex: 0x3d7bff)`
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }
}

/// The coloured squares of Library and Life (mockup: 24 pt corners, 160° gradient, white text at the bottom).
struct GradientTile: View {
    let title: String
    let subtitle: String
    let colors: [Color]
    var height: CGFloat = 150

    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(height: height)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.subheadline).opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(14)
            }
            .shadow(color: (colors.last ?? .black).opacity(0.25), radius: 10, y: 6)
    }
}

/// Content cards: plain grouped background. Glass is kept for floating controls.
struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardModifier()) }

    /// The "AM" profile button that opens Settings.
    func profileToolbar() -> some View { modifier(ProfileToolbar()) }
}

struct ProfileToolbar: ViewModifier {
    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    env.showSettings = true
                } label: {
                    Text("AM").font(.subheadline.weight(.semibold))
                }
                .accessibilityLabel("Settings")
            }
        }
    }
}

struct StatusDot: View {
    let health: ConnectionHealth

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch health {
        case .good: return .green
        case .busy: return .orange
        case .idle: return .gray
        case .bad: return .red
        }
    }
}
