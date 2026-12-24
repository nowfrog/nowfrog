import SwiftUI
import WebKit
import NowfrogCore

/// A site Andrea signs in to inside nowfrog (Saved: Instagram; Presence: LinkedIn), each in a persistent web data
/// store of its own (Library/WebKit, outside Documents: never in nowfrog's backup). nowfrog reads the cookies only to
/// send them to that site, through a session that keeps no cookies; they are never logged, written to a file or sent
/// to the nowfrog Worker.
struct WebLoginSite: Hashable, Identifiable, Sendable {
    /// Names the site's web data store: fixed forever (a new one would forget the sign-in).
    let id: UUID
    let title: String
    let domain: String
    let loginURL: URL
    /// The cookie that exists only while signed in.
    let sessionCookie: String
    /// Shown in the sign-in sheet once the session cookie exists.
    let signedInNote: String

    static let instagram = WebLoginSite(id: UUID(uuidString: "6E1F0B7A-3C2D-4B8E-9A51-2F7C8D4E1A01")!, title: "Instagram",
                                        domain: "instagram.com", loginURL: URL(string: "https://www.instagram.com/accounts/login/")!,
                                        sessionCookie: "sessionid",
                                        signedInNote: "Signed in. Tap Done, then Retry on the items that need it.")
    static let linkedin = WebLoginSite(id: UUID(uuidString: "3B9D5C2E-7A41-4F6B-8C0D-1E2F3A4B5C02")!, title: "LinkedIn",
                                       domain: "linkedin.com", loginURL: URL(string: "https://www.linkedin.com/login")!,
                                       sessionCookie: LinkedInPhone.sessionCookie,
                                       signedInNote: "Signed in. Tap Done: Presence now reads your LinkedIn numbers from this phone.")
}

@MainActor
enum WebLogins {
    private static var stores: [UUID: WKWebsiteDataStore] = [:]

    static func store(for site: WebLoginSite) -> WKWebsiteDataStore {
        if let s = stores[site.id] { return s }
        let s = WKWebsiteDataStore(forIdentifier: site.id)
        stores[site.id] = s
        return s
    }

    /// The site's cookies (name → value) when signed in, else nil.
    static func cookies(for site: WebLoginSite) async -> [String: String]? {
        let all = await store(for: site).httpCookieStore.allCookies()
        let suffix = site.domain
        let now = Date()
        let mine = all.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return (d == suffix || d.hasSuffix("." + suffix)) && (c.expiresDate.map { $0 > now } ?? true)
        }
        guard mine.contains(where: { $0.name == site.sessionCookie && !$0.value.isEmpty }) else { return nil }
        var out: [String: String] = [:]
        for c in mine where out[c.name] == nil { out[c.name] = c.value }
        return out
    }

    static func isSignedIn(_ site: WebLoginSite) async -> Bool {
        await cookies(for: site) != nil
    }

    /// Erases everything the site's web storage holds (cookies, local storage, caches).
    static func signOut(_ site: WebLoginSite) async {
        await store(for: site).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

extension SavedLoginSite {
    var web: WebLoginSite {
        switch self {
        case .instagram: return .instagram
        }
    }
}

/// Saved's sign-ins (the sites of `SavedLoginSite`).
@MainActor
enum SavedLogins {
    static func store(for site: SavedLoginSite) -> WKWebsiteDataStore { WebLogins.store(for: site.web) }
    static func cookies(for site: SavedLoginSite) async -> [String: String]? { await WebLogins.cookies(for: site.web) }
    static func isSignedIn(_ site: SavedLoginSite) async -> Bool { await WebLogins.isSignedIn(site.web) }
    static func signOut(_ site: SavedLoginSite) async { await WebLogins.signOut(site.web) }
}

/// What the archiver asks for: the signed-in cookies of a site, read from its web storage on the main actor.
struct SavedSessionStore: SavedSessionProviding {
    func cookies(for site: SavedLoginSite) async -> [String: String]? {
        await SavedLogins.cookies(for: site)
    }
}

/// Saved's sign-in sheet for one of its sites.
struct SavedLoginSheet: View {
    let site: SavedLoginSite
    let done: () -> Void

    var body: some View {
        WebLoginSheet(site: site.web, done: done)
    }
}

/// The site's own login page in a web view that uses the site's own web storage. Nothing typed here is read by
/// nowfrog: once the session cookie exists the sheet says "Signed in".
struct WebLoginSheet: View {
    let site: WebLoginSite
    let done: () -> Void
    @State private var signedIn = false

    var body: some View {
        NavigationStack {
            WebLoginWebView(site: site) { signedIn = $0 }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to \(site.title)")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if signedIn {
                        Label(site.signedInNote, systemImage: "checkmark.circle.fill")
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

private struct WebLoginWebView: UIViewRepresentable {
    let site: WebLoginSite
    let changed: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(site: site, changed: changed) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebLogins.store(for: site)
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = SavedArchiver.browserAgent
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: site.loginURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let site: WebLoginSite
        let changed: @MainActor (Bool) -> Void

        init(site: WebLoginSite, changed: @escaping @MainActor (Bool) -> Void) {
            self.site = site
            self.changed = changed
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let site = site
            Task { [weak self] in
                let signedIn = await WebLogins.isSignedIn(site)
                self?.changed(signedIn)
            }
        }
    }
}
