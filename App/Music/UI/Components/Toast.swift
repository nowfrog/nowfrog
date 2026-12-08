import SwiftUI

/// One toast at a time, 1800 ms with 180 ms fades (SF `src/ui/Toast.tsx`, `src/state/toast.ts`).
@MainActor
@Observable
final class ToastCenter {
    struct Item: Equatable { let id = UUID(); let text: String; let symbol: String }
    private(set) var current: Item?
    @ObservationIgnored private var hide: Task<Void, Never>?

    func show(_ text: String, symbol: String = "checkmark.circle.fill") {
        hide?.cancel()
        let item = Item(text: text, symbol: symbol)
        withAnimation(.easeInOut(duration: 0.18)) { current = item }
        hide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, self?.current == item else { return }
            withAnimation(.easeInOut(duration: 0.18)) { self?.current = nil }
        }
    }
}

/// Glass pill at the top: top inset + 8, sides 24, padding 16/11, radius 22, symbol 18 accent, text 15/600.
struct ToastHost: ViewModifier {
    let center: ToastCenter
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let item = center.current {
                HStack(spacing: 8) {
                    Image(systemName: item.symbol).font(.system(size: 18)).foregroundStyle(SFTheme.accent(scheme))
                    Text(item.text).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .transition(.opacity)
                .id(item.id)
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func toastHost(_ center: ToastCenter) -> some View { modifier(ToastHost(center: center)) }
}
