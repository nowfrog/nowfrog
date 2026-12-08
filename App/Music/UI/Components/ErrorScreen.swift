import NowfrogCore
import SwiftUI
import UIKit

/// Screen of an error that would otherwise leave the Music world unusable (SF `ui/ErrorScreen.tsx`): title, message
/// and the first stack lines (selectable), Retry and Copy. Fixed dark colours and no theme, services or navigation:
/// they could be the cause of the error.
struct ErrorScreen: View {
    let details: FatalErrorDetails
    var onRetry: (() -> Void)?
    @State private var copied: Copied = .no

    private enum Copied { case no, yes, failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SFText.t("errors.fatal.title"))
                .font(.system(size: 24, weight: .bold)).foregroundStyle(Color(hex: 0xF5F5F7))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 16)
            ScrollView {
                Text(details.text)
                    .font(.custom("Menlo", size: 12)).lineSpacing(5).foregroundStyle(Color(hex: 0xE5E5EA))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(hex: 0x1C1C22), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                if let onRetry {
                    button(SFText.t("common.retry"), Color(hex: 0xFF4D5E), action: onRetry)
                }
                button(copyLabel, Color(hex: 0x2C2C34), action: copy)
                    .accessibilityHint(SFText.t("errors.fatal.copyHint"))
            }
            .padding(.top, 16)
        }
        .padding(.top, 64).padding(.bottom, 40).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x0B0B0F).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }

    private var copyLabel: String {
        switch copied {
        case .no: SFText.t("errors.fatal.copy")
        case .yes: SFText.t("errors.fatal.copied")
        case .failed: SFText.t("errors.fatal.select")
        }
    }

    private func copy() {
        UIPasteboard.general.string = details.text
        copied = UIPasteboard.general.hasStrings ? .yes : .failed
    }

    private func button(_ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(color, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(PressOpacityStyle(pressed: 0.7))
    }
}

/// Start-up failure of the Music world (SF root layout boot error): empty state "Can't Start Spotifrog" with the
/// detail and an accent Retry pill (28/12, radius 24).
struct MusicStartupError: View {
    let detail: String
    let retry: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("errors.startup.title"),
                     message: SFText.t("errors.startup.message", ["detail": .string(detail)]), retry: retry)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SFTheme.background(scheme).ignoresSafeArea())
    }
}
