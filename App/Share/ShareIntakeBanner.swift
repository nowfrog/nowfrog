import SwiftUI
import NowfrogCore

extension View {
    /// The "12 items added: 9 SmileAI, …" banner, the account question for shared bank statements and the
    /// "which game / note / item?" question for shared files that need one.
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
            // A shared file waiting for its game / note / item (none picked in the share sheet, or it is gone).
            .sheet(item: Binding(get: { intake.targetPrompt.flatMap { $0.replacing == nil ? $0 : nil } },
                                 set: { if $0 == nil, let p = intake.targetPrompt, p.replacing == nil { intake.postponeTarget(p) } })) { prompt in
                if let spec = ShareTargets.spec(prompt.destination, kind: prompt.kind) {
                    ShareTargetPicker(destination: prompt.destination, spec: spec,
                                      entries: ShareCatalogWriter.build(env).entries(prompt.destination),
                                      filename: prompt.filename, current: prompt.target,
                                      onPick: { intake.chooseTarget(prompt, $0) },
                                      onCancel: { intake.postponeTarget(prompt) })
                } else {
                    Button("Discard \(prompt.filename)", role: .destructive) { intake.discardTarget(prompt) }
                }
            }
            .confirmationDialog(intake.targetPrompt?.replacing.map { "Replace the save of \($0)?" } ?? "",
                                isPresented: Binding(get: { intake.targetPrompt?.replacing != nil },
                                                     set: { if !$0, let p = intake.targetPrompt, p.replacing != nil { intake.postponeTarget(p) } }),
                                titleVisibility: .visible,
                                presenting: intake.targetPrompt) { prompt in
                Button("Replace Save", role: .destructive) { intake.confirmReplace(prompt) }
                Button("Choose Another Game") { intake.chooseTarget(prompt, nil) }
                Button("Discard", role: .destructive) { intake.discardTarget(prompt) }
                Button("Later", role: .cancel) { intake.postponeTarget(prompt) }
            } message: { prompt in
                Text("\(prompt.filename) was shared to this game; its current save is replaced.")
            }
    }
}
