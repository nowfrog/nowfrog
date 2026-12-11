import Foundation

/// The RSS section. User data lives in `Documents/RSS/`: `feeds.opml` (subscriptions and folders, the truth),
/// `starred.json` (full copies of starred articles), `settings.json`, `activity.jsonl`. Fetched articles and their
/// read state are a cache in `Application Support/nowfrog/rss/<feedID>.json` (one file per feed), rebuilt by refreshing.
public actor RSSStore {
    public let directory: URL
    public let cacheDirectory: URL
    public let activity: ActivityLog
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date

    private struct FeedCache: Codable {
        var state: RSSFeedState
        var articles: [RSSArticle]
    }

    private struct WorkerState: Codable {
        var pushedFeeds: [String]?
        var lastCachePull: Date?
    }

    private struct CacheEntry: Decodable {
        let id: String
        let url: String
        let fetchedAt: String
    }

    private var subs = RSSSubscriptions()
    private var states: [String: RSSFeedState] = [:]
    /// Every known article by id: the subscribed feeds' articles plus starred ones whose feed is gone.
    private var articles: [String: RSSArticle] = [:]
    private var cachedSettings = RSSSettings()
    private var loaded = false

    /// Bodies larger than this are refused (a feed is a few hundred KB at most).
    static let maxFeedBytes = 10_000_000

    public init(directory: URL, cacheDirectory: URL, transport: HTTPTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.cacheDirectory = cacheDirectory
        self.activity = ActivityLog(directory: directory)
        self.transport = transport
        self.now = now
    }

    public nonisolated var opmlURL: URL { directory.appendingPathComponent("feeds.opml") }
    private var starredURL: URL { directory.appendingPathComponent("starred.json") }
    private var settingsURL: URL { directory.appendingPathComponent("settings.json") }
    private var workerURL: URL { cacheDirectory.appendingPathComponent("worker.json") }
    private func cacheURL(_ feedID: String) -> URL { cacheDirectory.appendingPathComponent("\(feedID).json") }

    // MARK: Loading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        subs = RSSSubscriptions()
        if FileManager.default.fileExists(atPath: opmlURL.path) {
            do {
                subs = try OPML.parse(Data(contentsOf: opmlURL))
                // A hand-edited file may name local or app URLs: only web feeds are fetched.
                subs.feeds = subs.feeds.compactMap { f in
                    guard Self.webURL(f.url) != nil else { return nil }
                    var f = f
                    f.homeURL = f.homeURL.flatMap { HTMLText.resolve($0, base: nil) }?.absoluteString
                    return f
                }
            } catch {
                skipped.append(SkippedFile(name: "feeds.opml", reason: "Not a readable OPML file"))
            }
        }
        let decoder = JSONFileStore.makeDecoder()
        articles = [:]
        states = [:]
        for feed in subs.feeds {
            guard let data = try? Data(contentsOf: cacheURL(feed.id)) else { continue }
            if let cache = try? decoder.decode(FeedCache.self, from: data) {
                states[feed.id] = cache.state
                for a in cache.articles { articles[a.id] = a }
            }
        }
        if let data = try? Data(contentsOf: starredURL) {
            if let starred = try? decoder.decode([RSSArticle].self, from: data) {
                for var a in starred {
                    a.starred = true
                    if let existing = articles[a.id] { a.read = existing.read }
                    articles[a.id] = a
                }
            } else {
                skipped.append(SkippedFile(name: "starred.json", reason: "Not valid JSON"))
            }
        }
        if let data = try? Data(contentsOf: settingsURL), let s = try? decoder.decode(RSSSettings.self, from: data) {
            cachedSettings = s.clamped()
        }
        loaded = true
        return LoadReport(loaded: subs.feeds.count, skipped: skipped)
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    // MARK: Reading

    public func subscriptions() -> RSSSubscriptions {
        ensureLoaded()
        return subs
    }

    public func feedState(_ feedID: String) -> RSSFeedState? {
        ensureLoaded()
        return states[feedID]
    }

    public func article(_ id: String) -> RSSArticle? {
        ensureLoaded()
        return articles[id]
    }

    private func matches(_ a: RSSArticle, _ scope: RSSScope, at: Date) -> Bool {
        let subscribed = subs.feed(a.feedID)
        switch scope {
        case .all: return subscribed != nil || a.starred
        case .today: return (subscribed != nil || a.starred) && (a.published ?? a.firstSeen) >= at.addingTimeInterval(-86400)
        case .starred: return a.starred
        case .feed(let id): return a.feedID == id
        case .folder(let name): return subscribed?.folder == name
        }
    }

    /// The scope's articles, newest first (or oldest first when the settings say so).
    public func articles(_ scope: RSSScope, unreadOnly: Bool = false) -> [RSSArticle] {
        ensureLoaded()
        let t = now()
        let list = articles.values.filter { matches($0, scope, at: t) && (!unreadOnly || !$0.read) }
        let newest = cachedSettings.newestFirst
        return list.sorted {
            if $0.date != $1.date { return newest ? $0.date > $1.date : $0.date < $1.date }
            return $0.id < $1.id
        }
    }

    public func unreadCount(_ scope: RSSScope) -> Int {
        ensureLoaded()
        let t = now()
        return articles.values.reduce(0) { $0 + (!$1.read && matches($1, scope, at: t) ? 1 : 0) }
    }

    /// Unread articles per feed id.
    public func unreadCounts() -> [String: Int] {
        ensureLoaded()
        var out: [String: Int] = [:]
        for a in articles.values where !a.read && subs.feed(a.feedID) != nil { out[a.feedID, default: 0] += 1 }
        return out
    }

    // MARK: Settings

    public func settings() -> RSSSettings {
        ensureLoaded()
        return cachedSettings
    }

    public func saveSettings(_ s: RSSSettings) throws {
        ensureLoaded()
        let clean = s.clamped()
        try SectionFiles.write(clean, to: settingsURL)
        cachedSettings = clean
    }

    // MARK: Subscriptions

    /// An absolute http(s) address as is; nil otherwise.
    static func webURL(_ raw: String) -> String? {
        guard let u = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil else { return nil }
        return u.absoluteString
    }

    /// "example.com/blog" → "https://example.com/blog"; nil when it is not a web address.
    public static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("feed://") { s = "https://" + s.dropFirst(7) }
        if !s.contains("://") { s = "https://" + s }
        guard var c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, host.contains(".") || host == "localhost" else { return nil }
        if c.path.isEmpty { c.path = "/" }
        return c.url
    }

    /// Fetches the address; a web page is searched for the feed it advertises.
    public func addFeed(url raw: String, folder: String?) async throws -> RSSFeed {
        ensureLoaded()
        guard let url = Self.normalize(raw) else { throw LifeStoreError.invalid("Enter a web address, like example.com/feed.") }
        try ensureNew(url.absoluteString)
        var response = try await Self.fetch(url, state: nil, transport: transport)
        var feedURL = url
        var parsed: ParsedFeed
        do {
            parsed = try FeedParser.parse(response.body)
        } catch FeedParserError.notAFeed {
            let html = String(decoding: response.body, as: UTF8.self)
            var found: (URL, ParsedFeed, HTTPResponse)?
            for candidate in FeedDiscovery.feedLinks(html: html, base: url) {
                guard let r = try? await Self.fetch(candidate, state: nil, transport: transport),
                      let p = try? FeedParser.parse(r.body) else { continue }
                found = (candidate, p, r)
                break
            }
            guard let found else { throw LifeStoreError.invalid("No feed found at this address.") }
            (feedURL, parsed, response) = found
            try ensureNew(feedURL.absoluteString)
        }
        let cleanFolder = folder?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let title = parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? feedURL.host ?? feedURL.absoluteString
        let home = parsed.homeURL.flatMap { HTMLText.resolve($0, base: feedURL) }?.absoluteString
        let feed = RSSFeed(url: feedURL.absoluteString, title: title, homeURL: home, folder: cleanFolder)
        subs.feeds.append(feed)
        if let cleanFolder, !subs.folders.contains(cleanFolder) { subs.folders.append(cleanFolder) }
        try saveOPML()
        let t = now()
        _ = apply(parsed, to: feed.id, at: t, prune: false)
        states[feed.id] = RSSFeedState(lastFetched: t, lastError: nil, etag: response.headerValue("ETag"),
                                       lastModified: response.headerValue("Last-Modified"))
        try saveCache(feed.id)
        try? activity.append(ActivityEvent(section: .rss, kind: .created, itemId: feed.id, title: feed.title, at: t, value: nil))
        return feed
    }

    private func ensureNew(_ url: String) throws {
        if subs.feeds.contains(where: { $0.url == url }) { throw LifeStoreError.invalid("You already follow this feed.") }
    }

    public func renameFeed(_ id: String, to title: String) throws {
        ensureLoaded()
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw LifeStoreError.invalid("Give it a name.") }
        guard let i = subs.feeds.firstIndex(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        subs.feeds[i].title = t
        try saveOPML()
    }

    public func moveFeed(_ id: String, to folder: String?) throws {
        ensureLoaded()
        guard let i = subs.feeds.firstIndex(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        let f = folder?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let f, !subs.folders.contains(f) { subs.folders.append(f) }
        subs.feeds[i].folder = f
        try saveOPML()
    }

    /// Removes the feed and its cached articles; starred ones stay in Starred.
    public func unsubscribe(_ id: String) throws {
        ensureLoaded()
        guard let feed = subs.feed(id) else { throw LifeStoreError.notFound }
        subs.feeds.removeAll { $0.id == id }
        try saveOPML()
        for (key, a) in articles where a.feedID == id && !a.starred { articles[key] = nil }
        states[id] = nil
        try? FileManager.default.removeItem(at: cacheURL(id))
        try? activity.append(ActivityEvent(section: .rss, kind: .deleted, itemId: id, title: feed.title, at: now(), value: nil))
    }

    public func addFolder(_ name: String) throws {
        ensureLoaded()
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw LifeStoreError.invalid("Give it a name.") }
        guard !subs.folders.contains(n) else { throw LifeStoreError.invalid("There is already a folder called \(n).") }
        subs.folders.append(n)
        try saveOPML()
    }

    public func renameFolder(_ old: String, to new: String) throws {
        ensureLoaded()
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw LifeStoreError.invalid("Give it a name.") }
        guard let i = subs.folders.firstIndex(of: old) else { throw LifeStoreError.notFound }
        if n == old { return }
        guard !subs.folders.contains(n) else { throw LifeStoreError.invalid("There is already a folder called \(n).") }
        subs.folders[i] = n
        for k in subs.feeds.indices where subs.feeds[k].folder == old { subs.feeds[k].folder = n }
        try saveOPML()
    }

    /// Deletes the folder; its feeds move to the top level (nothing is unsubscribed).
    public func deleteFolder(_ name: String) throws {
        ensureLoaded()
        guard subs.folders.contains(name) else { throw LifeStoreError.notFound }
        subs.folders.removeAll { $0 == name }
        for k in subs.feeds.indices where subs.feeds[k].folder == name { subs.feeds[k].folder = nil }
        try saveOPML()
    }

    /// Adds the file's feeds and folders that are not here yet. Their articles arrive with the next refresh.
    public func importOPML(_ data: Data) throws -> (added: Int, skipped: Int) {
        ensureLoaded()
        let incoming = try OPML.parse(data)
        var added = 0, skipped = 0
        for folder in incoming.folders where !subs.folders.contains(folder) { subs.folders.append(folder) }
        let t = now()
        for var f in incoming.feeds {
            guard let url = Self.webURL(f.url) else { skipped += 1; continue }
            f = RSSFeed(url: url, title: f.title, homeURL: f.homeURL.flatMap { HTMLText.resolve($0, base: nil) }?.absoluteString,
                        folder: f.folder)
            if subs.feeds.contains(where: { $0.url == f.url }) { skipped += 1; continue }
            subs.feeds.append(f)
            added += 1
            // Subscribing from a file is an import, not one action per feed.
            try? activity.append(ActivityEvent(section: .rss, kind: .created, itemId: f.id, title: f.title, at: t, value: nil,
                                               origin: .import))
        }
        try saveOPML()
        return (added, skipped)
    }

    public func exportOPML() -> Data {
        ensureLoaded()
        return OPML.export(subs, title: "nowfrog subscriptions", now: now())
    }

    // MARK: Reading state

    public func setRead(_ ids: [String], _ read: Bool) throws {
        ensureLoaded()
        var touched = Set<String>()
        for id in ids {
            guard var a = articles[id], a.read != read else { continue }
            a.read = read
            articles[id] = a
            touched.insert(a.feedID)
        }
        for feedID in touched where subs.feed(feedID) != nil { try saveCache(feedID) }
        if ids.contains(where: { articles[$0]?.starred == true }) { try saveStarred() }
    }

    /// The ids of the known articles with these links (Claude names articles by link).
    public func articleIDs(links: [String]) -> [String] {
        ensureLoaded()
        func key(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        let wanted = Set(links.map(key))
        return articles.values.filter { a in a.link.map { wanted.contains(key($0)) } ?? false }.map(\.id).sorted()
    }

    public func markAllRead(_ scope: RSSScope) throws {
        try setRead(articles(scope, unreadOnly: true).map(\.id), true)
    }

    public func setStarred(_ id: String, _ starred: Bool) throws {
        ensureLoaded()
        guard var a = articles[id] else { throw LifeStoreError.notFound }
        guard a.starred != starred else { return }
        a.starred = starred
        articles[id] = a
        if subs.feed(a.feedID) != nil { try saveCache(a.feedID) }
        if !starred && subs.feed(a.feedID) == nil { articles[id] = nil }
        try saveStarred()
        if starred {
            try? activity.append(ActivityEvent(section: .rss, kind: .starred, itemId: id, title: a.title, at: now(), value: nil))
        }
    }

    /// Opened in the reader: marked read and recorded as read (scrolling past or "mark all read" is not reading).
    public func opened(_ id: String) throws {
        ensureLoaded()
        guard let a = articles[id] else { throw LifeStoreError.notFound }
        try setRead([id], true)
        try? activity.append(ActivityEvent(section: .rss, kind: .read, itemId: id, title: a.title, at: now(), value: nil))
    }

    /// Sent to the Social queue (or copied for it).
    public func shared(_ id: String) throws {
        ensureLoaded()
        guard let a = articles[id] else { throw LifeStoreError.notFound }
        try? activity.append(ActivityEvent(section: .rss, kind: .shared, itemId: id, title: a.title, at: now(), value: nil))
    }

    // MARK: Refreshing

    /// Fetches every feed (6 at a time) and reports what failed; a failing feed keeps its articles.
    public func refreshAll() async -> RSSRefreshReport {
        ensureLoaded()
        let jobs = subs.feeds.map { ($0, states[$0.id]) }
        let transport = self.transport
        var results: [(RSSFeed, Result<HTTPResponse, Error>)] = []
        for chunk in stride(from: 0, to: jobs.count, by: 6).map({ Array(jobs[$0..<min($0 + 6, jobs.count)]) }) {
            await withTaskGroup(of: (RSSFeed, Result<HTTPResponse, Error>).self) { group in
                for (feed, state) in chunk {
                    group.addTask {
                        guard let url = URL(string: feed.url) else { return (feed, .failure(LifeStoreError.invalid("Bad address"))) }
                        do { return (feed, .success(try await Self.fetch(url, state: state, transport: transport))) }
                        catch { return (feed, .failure(error)) }
                    }
                }
                for await r in group { results.append(r) }
            }
        }
        var report = RSSRefreshReport(newArticles: 0, failures: [])
        let t = now()
        for (feed, result) in results where subs.feed(feed.id) != nil {
            var state = states[feed.id] ?? RSSFeedState()
            state.lastFetched = t
            switch result {
            case .success(let response) where response.status == 304:
                state.lastError = nil
            case .success(let response):
                do {
                    let parsed = try FeedParser.parse(response.body)
                    report.newArticles += apply(parsed, to: feed.id, at: t, prune: true)
                    state.lastError = nil
                    state.etag = response.headerValue("ETag")
                    state.lastModified = response.headerValue("Last-Modified")
                } catch {
                    state.lastError = error.localizedDescription
                }
            case .failure(let error):
                state.lastError = Self.describe(error)
            }
            if let message = state.lastError {
                report.failures.append(RSSRefreshFailure(feedID: feed.id, title: feed.title, message: message))
            }
            states[feed.id] = state
            try? saveCache(feed.id)
        }
        report.failures.sort { $0.title < $1.title }
        return report
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case APIError.offline: return "Offline"
        case APIError.rejected(let status, _), APIError.server(let status): return "HTTP \(status)"
        case APIError.unauthorized: return "Access denied"
        default: return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// GET with the stored validators; 304 comes back as a response, other non-2xx statuses throw.
    static func fetch(_ url: URL, state: RSSFeedState?, transport: HTTPTransport) async throws -> HTTPResponse {
        var headers = ["Accept": "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/html;q=0.8, */*;q=0.5"]
        if let etag = state?.etag { headers["If-None-Match"] = etag }
        if let lm = state?.lastModified { headers["If-Modified-Since"] = lm }
        let r = try await transport.send(HTTPRequest(method: "GET", url: url, headers: headers, maxBytes: maxFeedBytes))
        switch r.status {
        case 200..<300, 304:
            // The transport enforces the cap while receiving; this is a second line for one that does not.
            try ByteLimit.checkAnnounced(r.headerValue("Content-Length").flatMap { Int64($0) }, max: maxFeedBytes)
            var limit = ByteLimit(max: maxFeedBytes)
            try limit.add(r.body.count)
            return r
        case 401, 403: throw APIError.rejected(status: r.status, message: "")
        case 500...: throw APIError.server(status: r.status)
        default: throw APIError.rejected(status: r.status, message: "")
        }
    }

    /// Merges a parsed feed into the feed's articles. Returns how many were new.
    /// `prune` (a live fetch, which shows what the feed lists now): forgets old articles the feed no longer lists.
    private func apply(_ parsed: ParsedFeed, to feedID: String, at t: Date, prune: Bool, updateExisting: Bool = true) -> Int {
        var added = 0
        var current = Set<String>()
        // Relative links resolve against the feed's own address; only http(s) links and images are kept.
        let base = subs.feed(feedID).flatMap { URL(string: $0.url) }
        for parsedItem in parsed.items {
            var item = parsedItem
            item.link = item.link.flatMap { HTMLText.resolve($0, base: base) }?.absoluteString
            let id = RSSArticle.makeID(feedID: feedID, externalID: item.externalID)
            guard current.insert(id).inserted else { continue }
            let image = item.imageURL.flatMap { HTMLText.resolve($0, base: base) }?.absoluteString
                ?? HTMLText.firstImage(item.contentHTML ?? item.summaryHTML ?? "", base: base)?.absoluteString
            if var a = articles[id] {
                guard updateExisting else { continue }
                a.title = item.title
                a.link = item.link
                a.author = item.author
                a.summaryHTML = item.summaryHTML
                a.contentHTML = item.contentHTML
                a.imageURL = image
                a.published = item.published ?? a.published
                a.updated = item.updated
                articles[id] = a
            } else {
                articles[id] = RSSArticle(id: id, feedID: feedID, externalID: item.externalID, title: item.title, link: item.link,
                                          author: item.author, summaryHTML: item.summaryHTML, contentHTML: item.contentHTML,
                                          imageURL: image, published: item.published, updated: item.updated,
                                          firstSeen: t, read: false, starred: false)
                added += 1
            }
        }
        if prune {
            let keep = Double(cachedSettings.keepDays) * 86400
            for (id, a) in articles where a.feedID == feedID && !a.starred && !current.contains(id) {
                let limit = a.read ? keep : keep * 3
                if t.timeIntervalSince(a.firstSeen) > limit { articles[id] = nil }
            }
        }
        return added
    }

    // MARK: Worker (daily fetch cache)

    /// Sends the feed list to the nowfrog Worker when it changed, then adds the articles from the bodies the Worker
    /// fetched since the last pull (articles that rolled off a busy feed while the phone was off).
    /// Feeds added through the Claude connector wait in the Worker's inbox: subscribe to them (no fetch here, the
    /// next refresh reads them) and acknowledge every entry seen. An older Worker without the inbox answers 404: skipped.
    private func mergeInbox(_ api: APIClient) async throws {
        struct InboxFeed: Decodable { let url: String; let title: String?; let folder: String? }
        struct Inbox: Decodable { let feeds: [InboxFeed] }
        struct Ack: Encodable { let urls: [String] }
        struct Answer: Decodable {}
        guard let inbox: Inbox = try? await api.get("rss/inbox"), !inbox.feeds.isEmpty else { return }
        var changed = false
        for f in inbox.feeds {
            guard let url = Self.webURL(f.url), !subs.feeds.contains(where: { $0.url == url }) else { continue }
            let folder = f.folder?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let title = f.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? URL(string: url)?.host ?? url
            let feed = RSSFeed(url: url, title: title, homeURL: nil, folder: folder)
            subs.feeds.append(feed)
            if let folder, !subs.folders.contains(folder) { subs.folders.append(folder) }
            try? activity.append(ActivityEvent(section: .rss, kind: .created, itemId: feed.id, title: feed.title, at: now(), value: nil))
            changed = true
        }
        if changed { try saveOPML() }
        let _: Answer? = try? await api.send("POST", "rss/inbox/ack", body: Ack(urls: inbox.feeds.map(\.url)))
    }

    public func syncWorker(_ api: APIClient) async throws -> RSSWorkerReport {
        ensureLoaded()
        let decoder = JSONFileStore.makeDecoder()
        var ws = (try? decoder.decode(WorkerState.self, from: Data(contentsOf: workerURL))) ?? WorkerState()
        try await mergeInbox(api)
        let urls = subs.feeds.map(\.url)
        var pushed = false
        if ws.pushedFeeds != urls {
            struct Body: Encodable { let feeds: [String] }
            let _: [String: [String]] = try await api.send("PUT", "rss/feeds", body: Body(feeds: urls))
            ws.pushedFeeds = urls
            pushed = true
            try SectionFiles.write(ws, to: workerURL)
        }
        let query = ws.lastCachePull.map { ["since": ISODate.string($0)] } ?? [:]
        let entries: [CacheEntry] = try await api.get("rss/cache", query: query)
        var added = 0
        var latest = ws.lastCachePull
        for entry in entries {
            guard let fetchedAt = ISODate.parse(entry.fetchedAt) else { continue }
            if latest == nil || fetchedAt > latest! { latest = fetchedAt }
            guard let feed = subs.feeds.first(where: { $0.url == entry.url }),
                  entry.id.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}/[0-9a-f]{16}\\.xml$", options: .regularExpression) != nil,
                  let response = try? await api.raw("GET", "rss/cache/" + entry.id, body: nil, headers: ["Accept": "*/*"]),
                  response.body.count <= Self.maxFeedBytes,
                  let parsed = try? FeedParser.parse(response.body),
                  subs.feed(feed.id) != nil else { continue }
            let n = apply(parsed, to: feed.id, at: now(), prune: false, updateExisting: false)
            if n > 0 {
                added += n
                try saveCache(feed.id)
            }
        }
        ws.lastCachePull = latest
        try SectionFiles.write(ws, to: workerURL)
        return RSSWorkerReport(newArticles: added, pushedFeeds: pushed)
    }

    // MARK: Search

    /// Articles and feeds for the global search.
    public func searchItems() -> [SearchItem] {
        ensureLoaded()
        var items: [SearchItem] = subs.feeds.map {
            SearchItem(id: "rss:feed:\($0.id)", section: .rss, title: $0.title, subtitle: $0.folder ?? "Feed", body: $0.url)
        }
        for a in articles.values where subs.feed(a.feedID) != nil || a.starred {
            let body = String(HTMLText.plainText(a.bodyHTML).prefix(2000))
            items.append(SearchItem(id: "rss:\(a.id)", section: .rss, title: a.title,
                                    subtitle: subs.feed(a.feedID)?.title ?? "", body: body, date: a.date))
        }
        return items
    }

    // MARK: Files

    private func saveOPML() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try OPML.export(subs, title: "nowfrog subscriptions", now: now()).write(to: opmlURL, options: .atomic)
    }

    private func saveCache(_ feedID: String) throws {
        let list = articles.values.filter { $0.feedID == feedID }.sorted { $0.date > $1.date }
        try SectionFiles.write(FeedCache(state: states[feedID] ?? RSSFeedState(), articles: list), to: cacheURL(feedID))
    }

    private func saveStarred() throws {
        let list = articles.values.filter(\.starred).sorted { $0.date > $1.date }
        try SectionFiles.write(list, to: starredURL)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension HTTPResponse {
    /// A header by name, any case.
    func headerValue(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
