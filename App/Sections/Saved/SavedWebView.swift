import SwiftUI
import WebKit

/// A saved page (reader.html or snapshot.html) from its item folder. JavaScript is off, and nothing navigates inside
/// the view: an http(s) link tap opens in Safari's in-app view, every other scheme is cancelled.
struct SavedWebView: UIViewRepresentable {
    let file: URL
    let folder: URL
    let open: @MainActor (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(file: file, open: open) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.allowsLinkPreview = false
        web.loadFileURL(file, allowingReadAccessTo: folder)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.file != file else { return }
        context.coordinator.file = file
        web.loadFileURL(file, allowingReadAccessTo: folder)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var file: URL
        let open: @MainActor (URL) -> Void

        init(file: URL, open: @escaping @MainActor (URL) -> Void) {
            self.file = file
            self.open = open
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
            preferences.allowsContentJavaScript = false
            guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return (.cancel, preferences) }
            // the saved file itself (first load, or an in-page #anchor)
            if url.isFileURL, url.standardizedFileURL.path == file.standardizedFileURL.path {
                return (.allow, preferences)
            }
            if navigationAction.navigationType == .linkActivated, scheme == "http" || scheme == "https" {
                open(url)
            }
            return (.cancel, preferences)
        }
    }
}
