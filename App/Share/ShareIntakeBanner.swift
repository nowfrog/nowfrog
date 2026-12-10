import SwiftUI
import NowfrogCore

extension View {
    /// The "12 items added: 9 SmileAI, …" banner and the account question for shared bank statements.
    func shareIntakeBanner() -> some View { modifier(ShareIntakeBanner()) }
}

private struct ShareIntakeBanner: ViewModifier {
    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        let intake = env.shareIntake
        content
            .overlay(alignment: .top) {
                if let text = intake.banner {
                    Label(text, systemImage: "tray.and.arrow.down.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(radius: 6, y: 2)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { intake.banner = nil }
                        .accessibilityAddTraits(.isButton)
                }
            }
            .animation(.snappy, value: intake.banner)
            .confirmationDialog(intake.financePrompt.map { "Import \($0.filename) into…" } ?? "",
                                isPresented: Binding(get: { intake.financePrompt != nil },
                                                     set: { if !$0 { intake.financePrompt = nil } }),
                                titleVisibility: .visible,
                                presenting: intake.financePrompt) { prompt in
                ForEach(env.finance.accounts.filter { !$0.archived }) { account in
                    Button(account.name) {
                        Task { await intake.importStatement(prompt, into: account.id) }
                    }
                }
                Button("Discard", role: .destructive) { intake.discardStatement(prompt) }
                Button("Later", role: .cancel) { intake.postponeStatement(prompt) }
            }
    }
}
