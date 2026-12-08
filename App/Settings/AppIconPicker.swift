import SwiftUI
import UIKit

/// Settings › App Icon: the five "n with frog eyes" icons (tools/icons/build.mjs). Night is the primary icon.
struct AppIconPicker: View {
    struct Choice: Identifiable {
        let id: String
        let title: String
        /// nil = the primary icon.
        let iconName: String?
    }

    static let choices = [
        Choice(id: "night", title: "Night", iconName: nil),
        Choice(id: "green", title: "Green", iconName: "AppIcon-Green"),
        Choice(id: "black", title: "Black", iconName: "AppIcon-Black"),
        Choice(id: "red", title: "Red & Yellow", iconName: "AppIcon-Red"),
        Choice(id: "yellow", title: "Yellow", iconName: "AppIcon-Yellow"),
    ]

    @State private var current: String? = UIApplication.shared.alternateIconName
    @State private var failed = false

    var body: some View {
        List {
            ForEach(Self.choices) { choice in
                Button { select(choice) } label: {
                    HStack(spacing: 14) {
                        Image("IconPreview-\(choice.id)")
                            .resizable()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 13.5, style: .continuous).strokeBorder(.white.opacity(0.15)))
                        Text(choice.title).foregroundStyle(.primary)
                        Spacer()
                        if current == choice.iconName {
                            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityAddTraits(current == choice.iconName ? .isSelected : [])
            }
        }
        .navigationTitle("App Icon")
        .alert("The icon could not be changed", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private func select(_ choice: Choice) {
        guard choice.iconName != current, UIApplication.shared.supportsAlternateIcons else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(choice.iconName)
                current = choice.iconName
            } catch {
                failed = true
            }
        }
    }
}
