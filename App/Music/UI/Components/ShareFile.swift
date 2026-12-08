import SwiftUI
import UIKit

/// Writes an export into the caches folder (overwriting it) and opens the iOS share sheet: Save to Files, AirDrop…
/// (SF `platform/share.ts`). Closing the sheet is not an error; a failed write shows "Export failed".
@MainActor
enum MusicShare {
    static func share(_ fileName: String, _ contents: Data, toast: ToastCenter) {
        let url: URL
        do {
            let dir = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            url = dir.appendingPathComponent(fileName, isDirectory: false)
            try contents.write(to: url, options: .atomic)
        } catch {
            toast.show(SFText.t("toast.export.failed"), symbol: "exclamationmark.triangle")
            return
        }
        guard let top = topViewController() else {
            toast.show(SFText.t("toast.export.failed"), symbol: "exclamationmark.triangle")
            return
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad: anchored to the middle of the screen
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        top.present(sheet, animated: true)
    }

    static func share(_ fileName: String, _ text: String, toast: ToastCenter) {
        share(fileName, Data(text.utf8), toast: toast)
    }

    /// The view controller on top of everything (sheets included), where the share sheet is presented.
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
