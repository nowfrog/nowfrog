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

    /// The profile button (the owner's photo, else initials) that opens Settings. Only on tab roots.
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
                    if let photo = env.profile.photo {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 30, height: 30)
                            .clipShape(.circle)
                    } else if let initials = env.profile.profile?.initials {
                        Text(initials)
                            .font(.subheadline.weight(.semibold))
                            .fontDesign(.rounded)
                            .foregroundStyle(.tint)
                    } else {
                        Image(systemName: "person.crop.circle")
                    }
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
