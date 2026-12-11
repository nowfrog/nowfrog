import SwiftUI
import WebKit
import NowfrogCore

/// Sites Andrea signs in to from Saved, each in a persistent web data store of its own (Library/WebKit, outside
/// Documents: never in nowfrog's backup). Saved reads the cookies only to send them to that site, through a session
/// that keeps no cookies; they are never logged, written to a file or sent to the nowfrog Worker.
@MainActor
enum SavedLogins {
    private static var stores: [SavedLoginSite: WKWebsiteDataStore] = [:]

    private static func identifier(_ site: SavedLoginSite) -> UUID {
        switch site {
        case .instagram: return UUID(uuidString: "6E1F0B7A-3C2D-4B8E-9A51-2F7C8D4E1A01")!
        }
    }

    static func domain(_ site: SavedLoginSite) -> String {
        switch site {
        case .instagram: return "instagram.com"
        }
    }

    static func loginURL(_ site: SavedLoginSite) -> URL {
        switch site {
        case .instagram: return URL(string: "https://www.instagram.com/accounts/login/")!
        }
    }

    /// The cookie that exists only while signed in.
    private static func sessionCookie(_ site: SavedLoginSite) -> String {
        switch site {
        case .instagram: return "sessionid"
        }
    }

    static func store(for site: SavedLoginSite) -> WKWebsiteDataStore {
        if let s = stores[site] { return s }
        let s = WKWebsiteDataStore(forIdentifier: identifier(site))
        stores[site] = s
        return s
    }

    /// The site's cookies (name → value) when signed in, else nil.
    static func cookies(for site: SavedLoginSite) async -> [String: String]? {
        let all = await store(for: site).httpCookieStore.allCookies()
        let suffix = domain(site)
        let now = Date()
        let mine = all.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return (d == suffix || d.hasSuffix("." + suffix)) && (c.expiresDate.map { $0 > now } ?? true)
        }
        guard mine.contains(where: { $0.name == sessionCookie(site) && !$0.value.isEmpty }) else { return nil }
        var out: [String: String] = [:]
        for c in mine where out[c.name] == nil { out[c.name] = c.value }
        return out
    }

    static func isSignedIn(_ site: SavedLoginSite) async -> Bool {
        await cookies(for: site) != nil
    }

    /// Erases everything the site's web storage holds (cookies, local storage, caches).
    static func signOut(_ site: SavedLoginSite) async {
        await store(for: site).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// What the archiver asks for: the signed-in cookies of a site, read from its web storage on the main actor.
struct SavedSessionStore: SavedSessionProviding {
    func cookies(for site: SavedLoginSite) async -> [String: String]? {
        await SavedLogins.cookies(for: site)
    }
}

/// The site's own login page in a web view that uses the site's Saved web storage. Nothing typed here is read by
/// nowfrog: once the session cookie exists the sheet says "Signed in".
struct SavedLoginSheet: View {
    let site: SavedLoginSite
    let done: () -> Void
    @State private var signedIn = false

    var body: some View {
        NavigationStack {
            SavedLoginWebView(site: site) { signedIn = $0 }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to \(site.title)")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if signedIn {
                        Label("Signed in. Tap Done, then Retry on the items that need it.", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity)
                            .padding(8)
                            .background(.regularMaterial)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
                }
        }
    }
}

private struct SavedLoginWebView: UIViewRepresentable {
    let site: SavedLoginSite
    let changed: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(site: site, changed: changed) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = SavedLogins.store(for: site)
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = SavedArchiver.browserAgent
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: SavedLogins.loginURL(site)))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let site: SavedLoginSite
        let changed: @MainActor (Bool) -> Void

        init(site: SavedLoginSite, changed: @escaping @MainActor (Bool) -> Void) {
            self.site = site
            self.changed = changed
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let site = site
            Task { [weak self] in
                let signedIn = await SavedLogins.isSignedIn(site)
                self?.changed(signedIn)
            }
        }
    }
}
