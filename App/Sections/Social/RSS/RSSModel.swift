import SwiftUI
import NowfrogCore

/// A list row, prepared off the main thread (the summary snippet needs HTML parsing).
struct RSSRow: Identifiable, Equatable, Sendable {
    let article: RSSArticle
    let feedTitle: String
    let snippet: String
    var id: String { article.id }
}

/// The RSS section as the screens see it: subscriptions, unread counts and actions on `RSSStore`.
@MainActor @Observable
final class RSSModel {
    private(set) var subs = RSSSubscriptions()
    private(set) var unread: [String: Int] = [:]
    private(set) var totalUnread = 0
    private(set) var todayUnread = 0
    private(set) var starredCount = 0
    private(set) var settings = RSSSettings()
    /// Feed id → why its last refresh failed.
    private(set) var failures: [String: String] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    /// Bumped on every change, so open lists reload.
    private(set) var revision = 0
    var banner: String?
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    @ObservationIgnored let store: RSSStore
    @ObservationIgnored private let search: SearchIndex
    /// The nowfrog Worker, or nil when not logged in. Set by `AppEnvironment`.
    @ObservationIgnored var api: @MainActor () async -> APIClient? = { nil }
    @ObservationIgnored private var started = false
    @ObservationIgnored private var indexTask: Task<Void, Never>?

    init(store: RSSStore, search: SearchIndex) {
        self.store = store
        self.search = search
    }

    var opmlURL: URL { store.opmlURL }

    func start() {
        guard !started else { return }
        started = true
        Task {
            await store.load()
            await reloadMeta()
            if settings.refreshOnOpen { await refresh() }
        }
    }

    /// When the app comes back: refresh if the last one is more than 30 minutes old.
    func becameActive() {
        guard started, settings.refreshOnOpen else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 1800 { return }
        Task { await refresh() }
    }

    func reloadMeta() async {
        subs = await store.subscriptions()
        unread = await store.unreadCounts()
        totalUnread = await store.unreadCount(.all)
        todayUnread = await store.unreadCount(.today)
        starredCount = await store.articles(.starred).count
        settings = await store.settings()
        revision += 1
        reindex()
    }

    private func reindex() {
        indexTask?.cancel()
        let store = self.store
        let search = self.search
        indexTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let items = await store.searchItems()
            await search.replace(section: .rss, items: items)
        }
    }

    // MARK: Lists

    func rows(_ scope: RSSScope, unreadOnly: Bool) async -> [RSSRow] {
        let articles = await store.articles(scope, unreadOnly: unreadOnly)
        let titles = Dictionary(subs.feeds.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return await Task.detached(priority: .userInitiated) {
            articles.map { a in
                let text = HTMLText.plainText(a.summaryHTML ?? a.contentHTML ?? "")
                return RSSRow(article: a, feedTitle: titles[a.feedID] ?? "", snippet: String(text.prefix(240)))
            }
        }.value
    }

    func article(_ id: String) async -> RSSArticle? { await store.article(id) }

    func title(_ scope: RSSScope) -> String {
        switch scope {
        case .all: return "All Unread"
        case .today: return "Today"
        case .starred: return "Starred"
        case .feed(let id): return subs.feed(id)?.title ?? "Feed"
        case .folder(let name): return name
        }
    }

    func unreadCount(folder: String) -> Int {
        subs.feeds(in: folder).reduce(0) { $0 + (unread[$1.id] ?? 0) }
    }

    // MARK: Refresh

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        var added = 0
        // Articles the Worker caught while the phone was off, then the live feeds.
        if let api = await api() {
            if let r = try? await store.syncWorker(api) { added += r.newArticles }
        }
        let report = await store.refreshAll()
        added += report.newArticles
        failures = Dictionary(report.failures.map { ($0.feedID, $0.message) }, uniquingKeysWith: { a, _ in a })
        lastRefresh = Date()
        await reloadMeta()
        if added > 0 { banner = added == 1 ? "1 new article" : "\(added) new articles" }
    }

    /// After subscriptions change: tell the Worker which feeds to fetch (quietly; retried on the next refresh).
    private func pushFeeds() {
        Task {
            guard let api = await api() else { return }
            _ = try? await store.syncWorker(api)
        }
    }

    // MARK: Actions

    func addFeed(_ url: String, folder: String?) async throws -> RSSFeed {
        let feed = try await store.addFeed(url: url, folder: folder)
        await reloadMeta()
        pushFeeds()
        return feed
    }

    func setRead(_ ids: [String], _ read: Bool) {
        run { try await $0.setRead(ids, read) }
    }

    func toggleStar(_ a: RSSArticle) {
        let id = a.id, starred = !a.starred
        run { try await $0.setStarred(id, starred) }
    }

    func opened(_ id: String) {
        run { try await $0.opened(id) }
    }

    func markAllRead(_ scope: RSSScope) {
        run { try await $0.markAllRead(scope) }
    }

    func renameFeed(_ id: String, _ title: String) { run(push: false) { try await $0.renameFeed(id, to: title) } }
    func moveFeed(_ id: String, to folder: String?) { run(push: false) { try await $0.moveFeed(id, to: folder) } }
    func unsubscribe(_ id: String) { run(push: true) { try await $0.unsubscribe(id) } }
    func addFolder(_ name: String) { run(push: false) { try await $0.addFolder(name) } }
    func renameFolder(_ old: String, _ new: String) { run(push: false) { try await $0.renameFolder(old, to: new) } }
    func deleteFolder(_ name: String) { run(push: false) { try await $0.deleteFolder(name) } }

    func saveSettings(_ s: RSSSettings) { run { try await $0.saveSettings(s) } }

    func importOPML(from url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let r = try await store.importOPML(data)
            await reloadMeta()
            banner = "Imported \(r.added) feed\(r.added == 1 ? "" : "s")" + (r.skipped > 0 ? " · \(r.skipped) already here" : "")
            pushFeeds()
            await refresh()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Hands the article to the Social queue (or copies it) and records it.
    func sendToQueue(_ a: RSSArticle, env: AppEnvironment) async {
        guard let url = a.linkURL else {
            banner = "This article has no link."
            return
        }
        banner = await SocialQueueAction.send(SocialQueueItem(title: a.title, url: url, source: .rss), env: env)
        let id = a.id
        run { try await $0.shared(id) }
    }

    private func run(push: Bool = false, _ work: @escaping @Sendable (RSSStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            await self?.reloadMeta()
            if push { self?.pushFeeds() }
        }
    }
}
