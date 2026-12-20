import Foundation

// MARK: What the app provides

public struct SavedDownload: Equatable, Sendable {
    public var bytes: Int
    /// The Content-Type the server sent.
    public var mime: String?
    public init(bytes: Int, mime: String?) {
        self.bytes = bytes
        self.mime = mime
    }
}

public enum SavedDownloadError: Error, Equatable, LocalizedError {
    case http(Int)
    /// A Range part came back shorter or longer than asked.
    case incomplete(got: Int, expected: Int)
    public var errorDescription: String? {
        switch self {
        case .http(let status): return "The server answered \(status)"
        case .incomplete(let got, let expected): return "A part of the file came back with \(got) of \(expected) bytes"
        }
    }
}

/// Large files (videos, PDFs, photos) are downloaded straight to disk, by a background URLSession on the phone.
/// Throws `SavedDownloadError.http` on a non-2xx answer and `APIError.offline` without a network.
public protocol SavedDownloading: Sendable {
    func download(_ request: HTTPRequest, to destination: URL) async throws -> SavedDownload
}

/// The Music YouTube engine (JavaScriptCore on the phone).
public protocol SavedYouTubeResolving: Sendable {
    func video(_ id: String) async throws -> SavedYouTubeVideo
}

/// Puts a video track and a sound track into one MP4 (AVFoundation on the phone).
public protocol SavedMuxing: Sendable {
    func mux(video: URL, audio: URL, into output: URL) async throws
}

/// Loads a page in a web view and returns its HTML after scripts ran (pages that are empty without JavaScript).
public protocol SavedPageRendering: Sendable {
    func html(for url: URL) async throws -> String
}

/// Sites Andrea can sign in to from Saved's settings, for posts they show only to signed-in people.
public enum SavedLoginSite: String, CaseIterable, Identifiable, Sendable {
    case instagram

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .instagram: return "Instagram"
        }
    }
}

/// The cookies of a site Andrea signed in to (a web data store of its own on the phone). Saved sends them only to
/// that site, never logs or stores them, never sends them to the nowfrog Worker.
public protocol SavedSessionProviding: Sendable {
    /// name → value, or nil when not signed in.
    func cookies(for site: SavedLoginSite) async -> [String: String]?
}

/// The photos and videos a post page shows once rendered in a web view, in page order.
public struct SavedHarvest: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var kind: SavedPostMedia.Kind
        public var url: URL
        public init(kind: SavedPostMedia.Kind, url: URL) {
            self.kind = kind
            self.url = url
        }
    }

    public var items: [Item]
    /// Videos played from a `blob:` address (streamed in pieces by the page's scripts): they cannot be downloaded.
    public var blobVideos: Int
    /// The page asked to log in.
    public var loginWall: Bool

    public init(items: [Item], blobVideos: Int = 0, loginWall: Bool = false) {
        self.items = items
        self.blobVideos = blobVideos
        self.loginWall = loginWall
    }
}

/// Renders a post page off screen (signed in when `site` is given) and lists its `<img>` (largest of `srcset`) and
/// `<video>` addresses.
public protocol SavedMediaHarvesting: Sendable {
    func harvest(_ url: URL, signedInTo site: SavedLoginSite?) async throws -> SavedHarvest
}

// MARK: Helpers

/// YouTube serves big files fastest in `Range` parts of about 10 MB.
public enum SavedRanges {
    public static let chunk = 10 * 1_048_576

    public static func ranges(length: Int, chunk: Int = chunk) -> [String] {
        guard length > 0, chunk > 0 else { return [] }
        var out: [String] = []
        var start = 0
        while start < length {
            let end = min(start + chunk, length) - 1
            out.append("bytes=\(start)-\(end)")
            start = end + 1
        }
        return out
    }
}

public enum SavedFileName {
    /// A name that is safe in one folder of Documents (no separators, never `item.json`, never hidden).
    public static func safe(_ raw: String, fallbackExt: String) -> String {
        var name = raw.replacingOccurrences(of: #"[/\\:?%*|"<>\x{00}-\x{1f}]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 120 {
            let ext = (name as NSString).pathExtension
            name = String((name as NSString).deletingPathExtension.prefix(110)) + (ext.isEmpty ? "" : "." + ext)
        }
        if name.isEmpty { name = "file" }
        if (name as NSString).pathExtension.isEmpty { name += "." + fallbackExt }
        if name.lowercased() == SavedStore.itemFile {
            name = (name as NSString).deletingPathExtension + "-file." + (name as NSString).pathExtension
        }
        return name
    }

    private static let byMime: [String: String] = [
        "image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp", "image/heic": "heic",
        "image/avif": "avif", "image/svg+xml": "svg", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm",
        "audio/mp4": "m4a", "audio/mpeg": "mp3", "application/pdf": "pdf", "text/html": "html", "text/plain": "txt",
        "application/zip": "zip", "application/epub+zip": "epub",
    ]

    public static func ext(for mime: String?) -> String? {
        guard let m = mime?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        return byMime[m]
    }

    public static func mime(forExt ext: String) -> String? {
        let e = ext.lowercased()
        if e == "jpeg" { return "image/jpeg" }
        if e == "m4v" { return "video/mp4" }
        if e == "heif" { return "image/heic" }
        return byMime.first { $0.value == e }?.key
    }
}

// MARK: Archiver

/// Saves links and downloads what they point at, on the phone: pages for offline reading (reader view and a full
/// snapshot), YouTube videos up to 1080p, the public media of Instagram, TikTok, X and Reddit posts, files.
/// Media that cannot be had leaves the item "partial" with the link, caption and preview, and Retry.
public actor SavedArchiver {
    public static let mediaProblem = "Media couldn't be downloaded"
    public static let offlineProblem = "Waiting for a connection"
    /// Pages are fetched as Safari on iPhone fetches them, so sites send their normal page.
    public static let browserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let apiAgent = "nowfrog/1.0 (iOS; personal archive)"

    public let store: SavedStore
    private let transport: HTTPTransport
    private let downloader: SavedDownloading
    private let youtube: SavedYouTubeResolving?
    private let muxer: SavedMuxing?
    private let renderer: SavedPageRendering?
    private let resolver: SavedHostResolving?
    private let sessions: SavedSessionProviding?
    /// Requests that carry Andrea's cookies for a site: a session that neither stores nor adds cookies of its own.
    private let sessionTransport: HTTPTransport?
    private let harvester: SavedMediaHarvesting?
    /// The host of the link being archived when Andrea saved it himself (share sheet, Shortcuts, the app): it may be
    /// on his own network. Everything else is checked by `SavedNetworkGuard`.
    @TaskLocal static var trustedHost: String?
    private let now: @Sendable () -> Date
    private var progress: (@Sendable (String, Double) -> Void)?

    public init(store: SavedStore, transport: HTTPTransport, downloader: SavedDownloading, youtube: SavedYouTubeResolving?,
                muxer: SavedMuxing?, renderer: SavedPageRendering?, resolver: SavedHostResolving? = nil,
                sessions: SavedSessionProviding? = nil, sessionTransport: HTTPTransport? = nil,
                harvester: SavedMediaHarvesting? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.transport = transport
        self.downloader = downloader
        self.youtube = youtube
        self.muxer = muxer
        self.renderer = renderer
        self.resolver = resolver
        self.sessions = sessions
        self.sessionTransport = sessionTransport
        self.harvester = harvester
        self.now = now
    }

    /// Called with an item id and 0…1 while its big files download.
    public func setProgressHandler(_ handler: (@Sendable (String, Double) -> Void)?) {
        progress = handler
    }

    // MARK: Adding

    /// The title an item has before its page is read: the site and the path.
    public static func placeholderTitle(_ url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let path = url.path == "/" ? "" : url.path
        let text = host + path
        return text.isEmpty ? url.absoluteString : String(text.prefix(100))
    }

    /// Saves a link at once (queued); `archive` downloads it. The same address again returns the existing item,
    /// with the new tags added.
    public func add(url: URL, title: String?, tags: [String], origin: SavedOrigin) async throws -> SavedItem {
        if let existing = await store.item(url: url.absoluteString) {
            let merged = existing.tags + tags.filter { t in !existing.tags.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
            if merged != existing.tags, let updated = try await store.update(existing.id, { $0.tags = merged }) { return updated }
            return existing
        }
        let given = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var item = SavedItem(id: SavedItem.makeID(at: now()), url: url.absoluteString, kind: SavedSource.classify(url).kind,
                             title: (given?.isEmpty == false ? given! : Self.placeholderTitle(url)), savedAt: now())
        item.tags = tags
        item.origin = origin
        // a link from Claude waits for Andrea's tap before anything is fetched
        if origin == .claude { item.state = .awaitingApproval }
        try await store.upsert(item)
        return item
    }

    /// Andrea accepted a link Claude sent: it is queued for `archive`.
    @discardableResult
    public func approve(_ id: String) async throws -> SavedItem? {
        try await store.update(id) { if $0.state == .awaitingApproval { $0.state = .queued } }
    }

    /// Keeps a shared file (copied; the original stays). `awaitingApproval`: a file Claude sent waits for Andrea's tap
    /// (Save or Ignore), like Claude's links.
    public func importFile(at source: URL, kind: SavedKind, title: String?, origin: SavedOrigin,
                           awaitingApproval: Bool = false) async throws -> SavedItem {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let name = SavedFileName.safe(source.lastPathComponent, fallbackExt: ext)
        let given = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var item = SavedItem(id: SavedItem.makeID(at: now()), url: nil, kind: kind,
                             title: given?.isEmpty == false ? given! : (name as NSString).deletingPathExtension, savedAt: now())
        let folder = store.folder(for: item.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: target)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue ?? 0
        let role: SavedFileRole = kind == .image ? .image : kind == .video ? .video : .document
        item.files = [SavedFile(path: name, role: role, mime: SavedFileName.mime(forExt: (name as NSString).pathExtension), bytes: bytes)]
        item.state = awaitingApproval ? .awaitingApproval : .ready
        item.origin = origin
        do {
            try await store.upsert(item)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return item
    }

    // MARK: Archiving

    struct HTTPStatus: Error { let status: Int }

    /// A step that failed for a reason worth reading in the diagnostics.
    struct StepError: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// What one run found; applied to the item at the end (the owner's tags, read and favourite marks stay).
    private struct Draft {
        var kind: SavedKind?
        var title: String?
        var author: String?
        var site: String?
        var published: Date?
        var excerpt: String?
        var duration: Double?
        var files: [SavedFile] = []
        var mediaMissing = false
        /// The item's diagnostics: one line per step.
        var steps: [String] = []
        /// Why media is missing, in a line (becomes the item's problem).
        var reason: String?

        mutating func note(_ line: String) {
            guard steps.count < SavedDiagnostics.maxSteps else { return }
            steps.append(SavedDiagnostics.clip(SavedDiagnostics.redact(line)))
        }

        mutating func missing(_ why: String) {
            mediaMissing = true
            if reason == nil { reason = why }
        }
    }

    /// Downloads the item; returns it as it ends up (ready, partial, failed, or queued while offline).
    @discardableResult
    public func archive(_ id: String) async -> SavedItem? {
        if let current = await store.item(id), current.state == .awaitingApproval { return current }
        guard let start = try? await store.update(id, {
            $0.attempts += 1
            $0.state = .downloading
            $0.problem = nil
        }) else { return await store.item(id) }
        guard let link = start.link else {
            return try? await store.update(id) { $0.state = $0.files.isEmpty ? .failed : .ready }
        }
        try? await store.clearFiles(of: id)
        var draft = Draft()
        let autoTitle = start.title == Self.placeholderTitle(link)
        let trusted = start.origin == .claude ? nil : link.host?.lowercased()
        let source = SavedSource.classify(link)
        draft.note("Saving \(SavedDiagnostics.address(link)) as \(source.kind.title)")
        do {
          try await Self.$trustedHost.withValue(trusted) {
            switch source {
            case .youtube(let videoId): try await youtube(videoId, link, id, &draft)
            case .reddit: try await reddit(link, id, &draft)
            case .x(let status?): try await xPost(status, link, id, &draft)
            case .tiktok: try await tiktok(link, id, &draft)
            case .instagram(let code?): try await instagram(code, link, id, &draft)
            case .instagram(nil): try await instagramLink(link, id, autoTitle ? nil : start.title, &draft)
            case .pdf, .image, .video, .file: try await directFile(link, id, autoTitle ? nil : start.title, &draft)
            case .web, .x(nil): try await webPage(link, id, autoTitle ? nil : start.title, &draft)
            }
          }
        } catch let error {
            try? await store.clearFiles(of: id)
            let offline = (error as? APIError) == .offline
            let problem: String
            if offline {
                problem = Self.offlineProblem
            } else if let s = error as? HTTPStatus {
                problem = "Only the link was saved: the page answered \(s.status)"
            } else if let d = error as? SavedDownloadError {
                problem = d.localizedDescription
            } else {
                problem = (error as? LocalizedError)?.errorDescription ?? "Could not be saved"
            }
            draft.note("Stopped: \(SavedDiagnostics.describe(error))")
            let steps = draft.steps
            let blocked = error is SavedNetworkGuard.Blocked
            return try? await store.update(id) {
                // The link itself is saved whatever the page does: it opens, and Retry tries the copy again. An address
                // in the private network is refused, not saved.
                $0.state = offline ? .queued : blocked ? .failed : .partial
                $0.problem = problem
                $0.files = []
                $0.diagnostics = steps
            }
        }
        if draft.mediaMissing { draft.note("Result: partial — \(draft.reason ?? Self.mediaProblem)") } else { draft.note("Result: complete") }
        let final = draft
        return try? await store.update(id) { item in
            if let k = final.kind { item.kind = k }
            if let t = final.title, !t.isEmpty, autoTitle || item.title.isEmpty { item.title = t }
            item.author = final.author ?? item.author
            item.site = final.site ?? item.site
            item.publishedAt = final.published ?? item.publishedAt
            item.excerpt = final.excerpt ?? item.excerpt
            item.durationSeconds = final.duration ?? item.durationSeconds
            item.files = final.files
            item.state = final.mediaMissing ? .partial : .ready
            item.problem = final.mediaMissing ? (final.reason ?? Self.mediaProblem) : nil
            item.diagnostics = final.steps
        }
    }

    // MARK: Files

    private func folder(_ id: String) -> URL { store.folder(for: id) }

    private func write(_ data: Data, _ name: String, _ role: SavedFileRole, _ mime: String?, _ id: String,
                       lang: String? = nil, into draft: inout Draft) async throws {
        try await store.write(data, name: name, for: id)
        draft.files.append(SavedFile(path: name, role: role, mime: mime, bytes: data.count, lang: lang))
    }

    /// Downloads one file; a missing extension comes from the answer's Content-Type.
    private func fetch(_ url: URL, stem: String, role: SavedFileRole, headers: [String: String] = [:], _ id: String,
                       defaultExt: String, into draft: inout Draft) async throws {
        let ext = url.pathExtension.isEmpty || url.pathExtension.count > 5 ? defaultExt : url.pathExtension.lowercased()
        var name = SavedFileName.safe(stem + "." + ext, fallbackExt: defaultExt)
        let target = folder(id).appendingPathComponent(name)
        var request = HTTPRequest(method: "GET", url: url, headers: headers)
        if request.headers["User-Agent"] == nil { request.headers["User-Agent"] = Self.browserAgent }
        let result = try await guardedDownload(request, to: target)
        if url.pathExtension.isEmpty, let real = SavedFileName.ext(for: result.mime), real != ext {
            let renamed = SavedFileName.safe(stem + "." + real, fallbackExt: real)
            try? FileManager.default.moveItem(at: target, to: folder(id).appendingPathComponent(renamed))
            name = renamed
        }
        draft.files.append(SavedFile(path: name, role: role, mime: result.mime ?? SavedFileName.mime(forExt: (name as NSString).pathExtension),
                                     bytes: result.bytes))
    }

    /// A big file in Range parts when its length is known (YouTube), else in one request. Each part must come back
    /// whole (a short or refused part is asked again once); a server that ignores Range and sends the whole file at
    /// once is accepted.
    private func ranged(_ url: URL, length: Int?, to target: URL, id: String, share: (Double, Double)) async throws -> Int {
        let fm = FileManager.default
        let request = HTTPRequest(method: "GET", url: url, headers: ["User-Agent": Self.browserAgent])
        guard let length, length > 0 else {
            return try await guardedDownload(request, to: target).bytes
        }
        let ranges = SavedRanges.ranges(length: length)
        fm.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        var total = 0
        let part = target.appendingPathExtension("part")
        defer { try? fm.removeItem(at: part) }
        for (i, range) in ranges.enumerated() {
            var r = request
            r.headers["Range"] = range
            let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let expected = bounds.count == 2 ? bounds[1] - bounds[0] + 1 : 0
            var attempt = 0
            while true {
                attempt += 1
                do {
                    let got = try await guardedDownload(r, to: part)
                    if i == 0 && ranges.count > 1 && got.bytes == length {
                        // the whole file in one answer (Range ignored)
                        let data = try Data(contentsOf: part)
                        try handle.write(contentsOf: data)
                        progress?(id, share.0 + share.1)
                        return data.count
                    }
                    if expected > 0 && got.bytes != expected {
                        throw SavedDownloadError.incomplete(got: got.bytes, expected: expected)
                    }
                    break
                } catch let error where (error as? APIError) == .offline || error is CancellationError {
                    throw error
                } catch let error where attempt >= 2 {
                    throw StepError(message: "part \(i + 1) of \(ranges.count): \(SavedDiagnostics.describe(error))")
                } catch {
                    continue
                }
            }
            let data = try Data(contentsOf: part)
            try handle.write(contentsOf: data)
            total += data.count
            try? fm.removeItem(at: part)
            progress?(id, share.0 + share.1 * Double(i + 1) / Double(ranges.count))
        }
        return total
    }

    /// Every download goes through the network guard first; the app's downloader checks redirects the same way.
    private func guardedDownload(_ request: HTTPRequest, to target: URL) async throws -> SavedDownload {
        try await allow(request.url)
        return try await downloader.download(request, to: target)
    }

    /// Throws `SavedNetworkGuard.Blocked` for an address on a private network (except the host Andrea saved himself).
    private func allow(_ url: URL) async throws {
        if let trusted = Self.trustedHost, url.host?.lowercased() == trusted,
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { return }
        try await SavedNetworkGuard.check(url, resolver: resolver)
    }

    private func thumbnail(_ url: URL?, _ id: String, into draft: inout Draft, fallback: URL? = nil) async {
        for candidate in [url, fallback].compactMap({ $0 }) {
            do {
                try await fetch(candidate, stem: "thumb", role: .thumbnail, id, defaultExt: "jpg", into: &draft)
                return
            } catch {
                continue
            }
        }
    }

    private func get(_ url: URL, accept: String, agent: String = browserAgent, maxBytes: Int = 15_000_000) async throws -> HTTPResponse {
        // redirects are followed here (the app's transport for Saved does not follow them), each one checked
        var current = url
        for _ in 0..<6 {
            try await allow(current)
            let r = try await transport.send(HTTPRequest(method: "GET", url: current, headers: [
                "User-Agent": agent, "Accept": accept, "Accept-Language": "en,it;q=0.8",
            ], maxBytes: maxBytes))
            if [301, 302, 303, 307, 308].contains(r.status), let location = Self.header(r, "Location"),
               let next = URL(string: location.trimmingCharacters(in: .whitespaces), relativeTo: current)?.absoluteURL {
                current = next
                continue
            }
            guard (200..<300).contains(r.status) else { throw HTTPStatus(status: r.status) }
            return r
        }
        throw HTTPStatus(status: 310)
    }

    /// A request carrying Andrea's cookies for a site: through the session that adds and keeps no cookies of its own,
    /// never redirected (a redirect to the login page means the login is gone).
    private func signedIn(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await allow(request.url)
        var r = request
        if r.headers["User-Agent"] == nil { r.headers["User-Agent"] = Self.browserAgent }
        if r.maxBytes == nil { r.maxBytes = 8_000_000 }
        return try await (sessionTransport ?? transport).send(r)
    }

    private static func header(_ r: HTTPResponse, _ name: String) -> String? {
        r.headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func decode(_ data: Data, contentType: String?) -> String {
        let charset = contentType?.lowercased().components(separatedBy: "charset=").dropFirst().first?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ;"))
        if let charset, charset.contains("8859") || charset.contains("1252") || charset == "latin1" {
            return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: Web pages

    private func webPage(_ link: URL, _ id: String, _ givenTitle: String?, _ draft: inout Draft) async throws {
        let response = try await get(link, accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
        let type = Self.header(response, "Content-Type")?.lowercased() ?? ""
        let sniff = String(decoding: response.body.prefix(512), as: UTF8.self).lowercased()
        let isHTML = type.contains("html") || type.contains("xml") || (type.isEmpty || type.hasPrefix("text/plain")) && sniff.contains("<html")
        if !isHTML && !type.hasPrefix("text/") {
            // a file served at a page's address
            let ext = SavedFileName.ext(for: type) ?? (link.pathExtension.isEmpty ? "dat" : link.pathExtension)
            let kind: SavedKind = type.hasPrefix("application/pdf") ? .pdf : type.hasPrefix("image/") ? .image : type.hasPrefix("video/") ? .video : .file
            let stem = givenTitle ?? (link.lastPathComponent.isEmpty ? "file" : (link.lastPathComponent as NSString).deletingPathExtension)
            let name = SavedFileName.safe(stem + "." + ext, fallbackExt: ext)
            let role: SavedFileRole = kind == .image ? .image : kind == .video ? .video : .document
            try await write(response.body, name, role, type.split(separator: ";").first.map(String.init), id, into: &draft)
            draft.kind = kind
            draft.title = stem
            return
        }
        var html = Self.decode(response.body, contentType: type)
        var meta = PageMetadata.parse(html, url: link)
        var article = Readability.extract(html, url: link, title: meta.title)
        if article.map({ $0.text.count < 500 }) ?? true, let renderer, (try? await allow(link)) != nil,
           let rendered = try? await renderer.html(for: link) {
            let better = Readability.extract(rendered, url: link, title: meta.title)
            if let better, better.text.count > (article?.text.count ?? 0) {
                article = better
                html = rendered
                let m2 = PageMetadata.parse(rendered, url: link)
                meta.title = meta.title ?? m2.title
                meta.author = meta.author ?? m2.author
                meta.published = meta.published ?? m2.published
                meta.image = meta.image ?? m2.image
                meta.description = meta.description ?? m2.description
            }
        }
        draft.kind = .article
        draft.title = meta.title
        draft.author = meta.author
        draft.site = meta.siteName
        draft.published = meta.published
        draft.excerpt = meta.description
        let title = givenTitle ?? meta.title ?? Self.placeholderTitle(link)

        // article images: kept as files for the reader, and embedded in the snapshot
        var resources: [URL: SavedSnapshot.Resource] = [:]
        var budget = 40_000_000
        var local: [URL: String] = [:]
        for (i, url) in (article?.images ?? []).prefix(40).enumerated() {
            guard let r = try? await get(url, accept: "image/*,*/*;q=0.8", maxBytes: 8_000_000) else { continue }
            let type = Self.header(r, "Content-Type")
            guard type?.lowercased().hasPrefix("image/") ?? true, !r.body.isEmpty else { continue }
            let ext = SavedFileName.ext(for: type) ?? (url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased())
            let clean = String(ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(5))
            let name = "images/\(i + 1).\(clean.isEmpty ? "jpg" : clean)"
            try await write(r.body, name, .image, type, id, into: &draft)
            local[url] = name
            if budget >= r.body.count {
                budget -= r.body.count
                resources[url] = SavedSnapshot.Resource(mime: type ?? SavedFileName.mime(forExt: ext) ?? "image/jpeg", data: r.body)
            }
        }
        if let article {
            let page = SavedReaderPage.html(title: title, byline: meta.author, site: meta.siteName, date: meta.published,
                                            source: link, body: SavedReaderPage.localizeImages(article.html, local))
            try await write(Data(page.utf8), "reader.html", .reader, "text/html", id, into: &draft)
        }

        // the full page in one file
        let needed = SavedSnapshot.resources(in: html, base: link)
        var sheets: [URL: String] = [:]
        for url in needed.stylesheets.prefix(10) {
            if let r = try? await get(url, accept: "text/css,*/*;q=0.1", maxBytes: 3_000_000) {
                sheets[url] = Self.decode(r.body, contentType: Self.header(r, "Content-Type"))
            }
        }
        for url in needed.images.prefix(60) where resources[url] == nil && budget > 0 {
            guard let r = try? await get(url, accept: "image/*,*/*;q=0.8", maxBytes: 3_000_000), r.body.count <= budget else { continue }
            let type = Self.header(r, "Content-Type")
            guard type?.lowercased().hasPrefix("image/") ?? true else { continue }
            budget -= r.body.count
            resources[url] = SavedSnapshot.Resource(mime: type ?? SavedFileName.mime(forExt: url.pathExtension) ?? "image/jpeg", data: r.body)
        }
        let snapshot = SavedSnapshot.build(html, base: link, savedAt: now(), images: resources, stylesheets: sheets)
        try await write(Data(snapshot.utf8), "snapshot.html", .snapshot, "text/html", id, into: &draft)

        let body = article?.text ?? HTMLText.plainText(html)
        try await write(Data((title + "\n\n" + body).utf8), "text.txt", .text, "text/plain", id, into: &draft)
        await thumbnail(meta.image ?? article?.images.first, id, into: &draft)
    }

    private func directFile(_ link: URL, _ id: String, _ givenTitle: String?, _ draft: inout Draft) async throws {
        let source = SavedSource.classify(link)
        let last = link.lastPathComponent.removingPercentEncoding ?? link.lastPathComponent
        let ext = link.pathExtension.isEmpty ? "dat" : link.pathExtension.lowercased()
        let name = SavedFileName.safe(last, fallbackExt: ext)
        let target = folder(id).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let bytes = try await ranged(link, length: nil, to: target, id: id, share: (0, 1))
        let role: SavedFileRole = source == .image ? .image : source == .video ? .video : .document
        draft.files.append(SavedFile(path: name, role: role, mime: SavedFileName.mime(forExt: ext), bytes: bytes))
        draft.kind = source.kind
        draft.title = givenTitle ?? (name as NSString).deletingPathExtension
        draft.site = link.host?.replacingOccurrences(of: "www.", with: "")
    }

    // MARK: Social

    /// Downloads a post's media in order (photos and videos mixed, as in a carousel), its preview and its text.
    /// `hiddenVideos`: videos the source showed only as a still.
    private func finish(_ post: SavedPost, expectMedia: Bool, _ id: String, _ draft: inout Draft,
                        hiddenVideos: Int = 0, hiddenReason: String? = nil) async throws {
        draft.title = post.displayTitle
        draft.author = post.author
        draft.site = post.site
        draft.excerpt = post.caption
        draft.published = post.published
        if expectMedia && post.media.isEmpty { draft.missing("\(post.site): no photo or video found") }
        var failed = 0
        for (i, m) in post.media.prefix(30).enumerated() {
            let stem = "media-\(i + 1)"
            let defaultExt = m.kind == .video ? "mp4" : "jpg"
            do {
                if m.kind == .video && !m.audioCandidates.isEmpty, let muxer {
                    let videoPart = folder(id).appendingPathComponent("\(stem)-video.mp4")
                    let out = folder(id).appendingPathComponent("\(stem).mp4")
                    try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
                    _ = try await guardedDownload(HTTPRequest(method: "GET", url: m.url, headers: m.headers.merging(["User-Agent": Self.browserAgent]) { a, _ in a }), to: videoPart)
                    var audioPart: URL?
                    for candidate in m.audioCandidates {
                        let part = folder(id).appendingPathComponent("\(stem)-audio.mp4")
                        if (try? await guardedDownload(HTTPRequest(method: "GET", url: candidate, headers: ["User-Agent": Self.browserAgent]), to: part)) != nil {
                            audioPart = part
                            break
                        }
                    }
                    if let audioPart, (try? await muxer.mux(video: videoPart, audio: audioPart, into: out)) != nil {
                        try? FileManager.default.removeItem(at: videoPart)
                    } else {
                        draft.note("\(post.site) media \(i + 1): kept without its sound (\(audioPart == nil ? "no sound track" : "joining failed"))")
                        try? FileManager.default.removeItem(at: out)
                        try FileManager.default.moveItem(at: videoPart, to: out)
                    }
                    if let audioPart { try? FileManager.default.removeItem(at: audioPart) }
                    let bytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
                    draft.files.append(SavedFile(path: "\(stem).mp4", role: .video, mime: "video/mp4", bytes: bytes))
                } else {
                    try await fetch(m.url, stem: stem, role: m.kind == .video ? .video : .image, headers: m.headers, id,
                                    defaultExt: defaultExt, into: &draft)
                }
            } catch let error where (error as? APIError) == .offline {
                throw error
            } catch {
                failed += 1
                draft.note("\(post.site) media \(i + 1) (\(m.kind.rawValue), \(m.url.host ?? "?")): \(SavedDiagnostics.describe(error))")
            }
        }
        if !post.media.isEmpty {
            let kinds = post.media.map { $0.kind == .video ? "video" : "photo" }
            draft.note("\(post.site): \(post.media.count - failed) of \(post.media.count) downloaded (\(kinds.joined(separator: ", ")))")
        }
        if failed > 0 { draft.missing("\(post.site): \(failed) of \(post.media.count) photos or videos could not be downloaded") }
        if hiddenVideos > 0 {
            draft.missing(hiddenReason ?? "\(post.site): \(hiddenVideos == 1 ? "a video was" : "\(hiddenVideos) videos were") kept only as a still")
        }
        await thumbnail(post.thumbnail, id, into: &draft)
        let text = [post.displayTitle, post.author, post.caption].compactMap { $0 }.joined(separator: "\n\n")
        try await write(Data(text.utf8), "text.txt", .text, "text/plain", id, into: &draft)
    }

    /// Open Graph tags of the post's page: caption, author and a preview, without the media.
    private func openGraphPost(_ link: URL, site: String) async throws -> SavedPost {
        let r = try await get(link, accept: "text/html,*/*;q=0.8")
        return SavedPost.fromOpenGraph(MetaTags.parse(Self.decode(r.body, contentType: Self.header(r, "Content-Type"))), site: site, base: link)
    }

    private func reddit(_ link: URL, _ id: String, _ draft: inout Draft) async throws {
        var json = RedditPost.jsonURL(link)
        if json == nil, let page = try? await get(link, accept: "text/html") {
            let meta = PageMetadata.parse(Self.decode(page.body, contentType: Self.header(page, "Content-Type")), url: link)
            json = meta.canonical.flatMap(RedditPost.jsonURL)
        }
        if let json {
            do {
                let r = try await get(json, accept: "application/json", agent: Self.apiAgent, maxBytes: 8_000_000)
                if let post = RedditPost.parse(r.body) {
                    draft.note("Reddit JSON: \(post.media.count) media")
                    try await finish(post, expectMedia: false, id, &draft)
                    return
                }
                draft.note("Reddit JSON: not a post")
            } catch let error where (error as? APIError) == .offline {
                throw error
            } catch {
                draft.note("Reddit JSON: \(SavedDiagnostics.describe(error))")
            }
        } else {
            draft.note("Reddit: no JSON address for this link")
        }
        try await redditEmbed(link, id, &draft)
    }

    /// The post from Reddit's public embeds. Whatever Reddit refuses, the link stays with the best title there is.
    private func redditEmbed(_ link: URL, _ id: String, _ draft: inout Draft) async throws {
        var post = SavedPost(site: "Reddit")
        var permalink = link
        var answered = false
        do {
            let r = try await get(RedditPost.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
            if let found = RedditPost.parseOEmbed(r.body) {
                post = found.post
                permalink = found.permalink ?? link
                answered = true
            }
            draft.note("Reddit oEmbed: \(answered ? "found" : "no post in the answer")")
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            draft.note("Reddit oEmbed: \(SavedDiagnostics.describe(error))")
        }
        var promised = false
        if let page = RedditPost.embedURL(permalink) {
            do {
                let r = try await get(page, accept: "text/html,*/*;q=0.8")
                let embed = RedditPost.parseEmbed(Self.decode(r.body, contentType: Self.header(r, "Content-Type")))
                post.caption = embed.caption
                post.published = embed.published
                post.media = embed.media
                post.thumbnail = embed.thumbnail
                promised = embed.promisesMedia
                answered = answered || embed.type != nil
                draft.note("Reddit embed: \(embed.type ?? "unknown type"), \(embed.media.count) media")
            } catch let error where (error as? APIError) == .offline {
                throw error
            } catch {
                draft.note("Reddit embed: \(SavedDiagnostics.describe(error))")
            }
        }
        if post.title == nil { post.title = RedditPost.titleFromAddress(permalink) }
        if !answered { draft.missing("Only the link was saved: Reddit didn't show the post") }
        try await finish(post, expectMedia: promised, id, &draft)
    }

    private func xPost(_ status: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        do {
            let r = try await get(XPost.syndicationURL(id: status), accept: "application/json", maxBytes: 4_000_000)
            if let post = XPost.parse(r.body) {
                draft.note("X embed data: \(post.media.count) media")
                try await finish(post, expectMedia: false, id, &draft)
                return
            }
            draft.note("X embed data: no post in the answer")
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            draft.note("X embed data: \(SavedDiagnostics.describe(error))")
        }
        let r = try await get(XPost.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
        guard let post = XPost.parseOEmbed(r.body) else { throw HTTPStatus(status: 404) }
        draft.note("X oEmbed: text only")
        // A post of words alone is complete; one with a photo or a video carries its short link.
        let hasMedia = String(decoding: r.body, as: UTF8.self).contains("pic.twitter.com")
        try await finish(post, expectMedia: hasMedia, id, &draft)
    }

    private func tiktok(_ link: URL, _ id: String, _ draft: inout Draft) async throws {
        do {
            let r = try await get(link, accept: "text/html")
            if let post = TikTokPost.parse(html: Self.decode(r.body, contentType: Self.header(r, "Content-Type"))) {
                draft.note("TikTok page data: \(post.media.count) media")
                try await finish(post, expectMedia: true, id, &draft)
                return
            }
            draft.note("TikTok page: no post data")
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            draft.note("TikTok page: \(SavedDiagnostics.describe(error))")
        }
        let r = try await get(TikTokPost.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
        guard let post = TikTokPost.parseOEmbed(r.body) else { throw HTTPStatus(status: 404) }
        draft.note("TikTok oEmbed: caption and preview only")
        try await finish(post, expectMedia: true, id, &draft)
    }

    // MARK: Instagram

    public static let instagramSignInHint = "sign in to Instagram in Saved Settings"

    /// An Instagram link without a post code (`/share/…`, a profile): a share link is followed once to its post.
    private func instagramLink(_ link: URL, _ id: String, _ givenTitle: String?, _ draft: inout Draft) async throws {
        if let story = InstagramStory(link) { return try await instagramStory(story, link, id, &draft) }
        if link.path.split(separator: "/").first == "share" {
            try await allow(link)
            let r = try await transport.send(HTTPRequest(method: "GET", url: link, headers: ["User-Agent": Self.browserAgent, "Accept": "text/html"],
                                                         maxBytes: 2_000_000))
            if let location = Self.header(r, "Location"),
               let next = URL(string: location.trimmingCharacters(in: .whitespaces), relativeTo: link)?.absoluteURL {
                if case .instagram(let code?) = SavedSource.classify(next) {
                    draft.note("Instagram share link → post \(code)")
                    try await instagram(code, next, id, &draft)
                    return
                }
                if let story = InstagramStory(next) {
                    draft.note("Instagram share link → story")
                    try await instagramStory(story, next, id, &draft)
                    return
                }
            }
            draft.note("Instagram share link: HTTP \(r.status), no post address")
        }
        try await webPage(link, id, givenTitle, &draft)
    }

    /// A story, all the stories a user has up, or a highlight: only with Andrea's sign-in. When nothing comes the link
    /// stays with the reason, never a copy of Instagram's login page.
    private func instagramStory(_ story: InstagramStory, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        draft.site = "Instagram"
        draft.author = story.user.map { "@" + $0 }
        draft.title = story.highlight != nil ? "Instagram highlight" : story.user.map { "@\($0): story" } ?? "Instagram story"
        guard let cookies = await sessions?.cookies(for: .instagram), cookies["sessionid"] != nil else {
            draft.note("Instagram story: skipped, not signed in")
            draft.missing("Instagram shows stories only to signed-in people: \(Self.instagramSignInHint), then Retry")
            return
        }
        var h = InstagramPost.apiHeaders(shortcode: "", cookies: cookies)
        h["Referer"] = SavedDiagnostics.address(link)
        let headers = h

        var post: SavedPost?
        if let media = story.mediaID {
            post = try await askInstagram("story", InstagramPost.infoURL(mediaID: media), headers, &draft).flatMap(InstagramPost.parseInfo)
        }
        if post == nil {
            var reel = story.highlight.map { "highlight:" + $0 }
            if reel == nil, let user = story.user {
                reel = try await askInstagram("profile", InstagramStory.userURL(user), headers, &draft).flatMap(InstagramStory.parseUserID)
            }
            if let reel {
                post = try await askInstagram("stories", InstagramStory.feedURL(reel: reel), headers, &draft)
                    .flatMap { InstagramStory.parseFeed($0, mediaID: story.mediaID) }
            }
        }
        guard var post else {
            draft.missing(draft.steps.contains { $0.contains("login expired") } ? "Instagram: the sign-in expired; \(Self.instagramSignInHint), then Retry"
                : story.highlight != nil ? "Instagram: the highlight was not found, or only its followers can see it"
                : "Instagram: the story is gone (they last 24 hours), or only its followers can see it")
            return
        }
        if post.author == nil { post.author = draft.author }
        if post.title == nil, post.caption == nil { post.title = post.author.map { "\($0): story" } ?? draft.title }
        try await finish(post, expectMedia: true, id, &draft)
    }

    /// A signed-in question to Instagram: the answer's body, nil when it refuses (noted).
    private func askInstagram(_ what: String, _ url: URL, _ headers: [String: String], _ draft: inout Draft) async throws -> Data? {
        do {
            let r = try await signedIn(HTTPRequest(method: "GET", url: url, headers: headers))
            draft.note("Instagram \(what): HTTP \(r.status)\(Self.loginHint(r))")
            return (200..<300).contains(r.status) ? r.body : nil
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            draft.note("Instagram \(what): \(SavedDiagnostics.describe(error))")
            return nil
        }
    }

    /// The public embed, then (signed in) the API and the post's GraphQL query, then the page rendered in a web view,
    /// then the page's preview tags. Every step leaves a line in the diagnostics.
    private func instagram(_ code: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        var embed: InstagramEmbed?
        do {
            let r = try await get(InstagramPost.embedURL(shortcode: code), accept: "text/html")
            let html = Self.decode(r.body, contentType: Self.header(r, "Content-Type"))
            embed = InstagramPost.embed(html: html)
            if let e = embed {
                draft.note("Instagram embed (\(e.source)): \(e.post.media.count) item\(e.post.media.count == 1 ? "" : "s")"
                           + (e.hiddenVideos > 0 ? ", \(e.hiddenVideos) video\(e.hiddenVideos == 1 ? "" : "s") without address" : ""))
            } else {
                let login = html.contains("/accounts/login") || html.lowercased().contains("log in")
                draft.note("Instagram embed: HTTP \(r.status), \(r.body.count) bytes, no post data\(login ? " (login page)" : "")")
            }
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            draft.note("Instagram embed: \(SavedDiagnostics.describe(error))")
        }
        if let e = embed, !e.post.media.isEmpty, e.hiddenVideos == 0 {
            try await finish(e.post, expectMedia: true, id, &draft)
            return
        }

        // signed in: the API by media id, then the post page's query by shortcode
        let cookies = await sessions?.cookies(for: .instagram)
        if let cookies, cookies["sessionid"] != nil {
            if let post = await instagramSignedIn(code, mediaID: embed?.mediaID, cookies: cookies, &draft) {
                var merged = post
                if merged.caption == nil { merged.caption = embed?.post.caption }
                if merged.author == nil { merged.author = embed?.post.author }
                try await finish(merged, expectMedia: true, id, &draft)
                return
            }
        } else {
            draft.note("Instagram API: skipped, not signed in")
        }

        // the page in a web view (signed in when possible): its <img> and <video> addresses
        if let harvester {
            do {
                let h = try await harvester.harvest(link, signedInTo: cookies?["sessionid"] != nil ? .instagram : nil)
                let media = InstagramPost.media(fromHarvest: h)
                draft.note("Instagram page in a web view: \(media.filter { $0.kind == .image }.count) photos, "
                           + "\(media.filter { $0.kind == .video }.count) videos"
                           + (h.blobVideos > 0 ? ", \(h.blobVideos) streamed from blob: (cannot be downloaded)" : "")
                           + (h.loginWall ? ", login wall" : ""))
                let embedCount = embed?.post.media.count ?? 0
                let harvestedVideos = media.filter { $0.kind == .video }.count
                // the page replaces the embed when the embed had nothing, or when it adds the videos the embed hid
                // without losing items
                let useHarvest = embedCount == 0 ? !media.isEmpty : (harvestedVideos > 0 && media.count >= embedCount)
                if useHarvest {
                    var post = embed?.post ?? SavedPost(site: "Instagram")
                    post.media = media
                    if post.thumbnail == nil { post.thumbnail = media.first { $0.kind == .image }?.url }
                    let stillHidden = max(0, (embed?.hiddenVideos ?? 0) - harvestedVideos) + (harvestedVideos == 0 ? h.blobVideos : 0)
                    try await finish(post, expectMedia: true, id, &draft, hiddenVideos: stillHidden,
                                     hiddenReason: "Instagram: the video plays only as a stream (blob:) here; \(Self.instagramSignInHint)")
                    return
                }
            } catch let error where (error as? APIError) == .offline {
                throw error
            } catch {
                draft.note("Instagram page in a web view: \(SavedDiagnostics.describe(error))")
            }
        }

        let signedIn = cookies?["sessionid"] != nil
        if let e = embed, !e.post.media.isEmpty {
            // the embed's photos, and the reel's still in place of its video
            let why = signedIn ? "Instagram: the video's address was not found even signed in"
                               : "Instagram: the embed shows the video only as a still; \(Self.instagramSignInHint)"
            try await finish(e.post, expectMedia: true, id, &draft, hiddenVideos: e.hiddenVideos, hiddenReason: why)
            return
        }
        let post = try await openGraphPost(link, site: "Instagram")
        draft.note("Instagram page tags: caption \(post.caption == nil ? "missing" : "found"), preview \(post.thumbnail == nil ? "missing" : "found")")
        try await finish(post, expectMedia: true, id, &draft)
        if draft.reason?.hasPrefix("Instagram: no photo") == true || draft.reason == nil {
            draft.reason = signedIn ? "Instagram: no media found, even signed in" : "Instagram: embed had no media; login required — \(Self.instagramSignInHint)"
        }
    }

    /// `/api/v1/media/<id>/info/`, then the GraphQL query, with Andrea's cookies. Nil when both fail (each noted).
    private func instagramSignedIn(_ code: String, mediaID: String?, cookies: [String: String], _ draft: inout Draft) async -> SavedPost? {
        let headers = InstagramPost.apiHeaders(shortcode: code, cookies: cookies)
        if let mediaID = mediaID ?? InstagramPost.mediaID(shortcode: code) {
            do {
                let r = try await signedIn(HTTPRequest(method: "GET", url: InstagramPost.infoURL(mediaID: mediaID), headers: headers))
                if (200..<300).contains(r.status), let post = InstagramPost.parseInfo(r.body) {
                    draft.note("Instagram API (signed in): \(post.media.count) item\(post.media.count == 1 ? "" : "s")")
                    return post
                }
                draft.note("Instagram API (signed in): HTTP \(r.status)\(Self.loginHint(r))")
            } catch {
                draft.note("Instagram API (signed in): \(SavedDiagnostics.describe(error))")
            }
        }
        do {
            var h = headers
            h["Content-Type"] = "application/x-www-form-urlencoded"
            h["X-FB-Friendly-Name"] = "PolarisPostActionLoadPostQueryQuery"
            let r = try await signedIn(HTTPRequest(method: "POST", url: InstagramPost.graphQLURL, headers: h,
                                                   body: InstagramPost.graphQLBody(shortcode: code)))
            if (200..<300).contains(r.status), let parsed = InstagramPost.parseGraphQL(r.body), !parsed.post.media.isEmpty, parsed.hidden == 0 {
                draft.note("Instagram GraphQL (signed in): \(parsed.post.media.count) item\(parsed.post.media.count == 1 ? "" : "s")")
                return parsed.post
            }
            draft.note("Instagram GraphQL (signed in): HTTP \(r.status)\(Self.loginHint(r))")
        } catch {
            draft.note("Instagram GraphQL (signed in): \(SavedDiagnostics.describe(error))")
        }
        return nil
    }

    /// ", login expired" when Instagram answers like it does without a session.
    private static func loginHint(_ r: HTTPResponse) -> String {
        if [301, 302].contains(r.status), Self.header(r, "Location")?.contains("login") == true { return ", login expired: sign in again" }
        let text = String(decoding: r.body.prefix(400), as: UTF8.self)
        if text.contains("require_login") || text.contains("login_required") { return ", login expired: sign in again" }
        if text.contains("Please wait a few minutes") { return ", rate limited" }
        return ""
    }

    // MARK: YouTube

    private func youtube(_ videoId: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        let fallbackThumb = URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
        let video: SavedYouTubeVideo
        do {
            guard let youtube else { throw StepError(message: "no YouTube engine") }
            video = try await youtube.video(videoId)
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            // the link, title and preview stay; the video does not
            let why = SavedDiagnostics.describe(error)
            draft.note("YouTube engine: \(why)")
            let r = try await get(SavedYouTubeVideo.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
            guard let post = SavedPost.parseYouTubeOEmbed(r.body) else { throw HTTPStatus(status: 404) }
            draft.note("YouTube oEmbed: title and preview")
            draft.title = post.title
            draft.author = post.author
            draft.site = "YouTube"
            await thumbnail(post.thumbnail, id, into: &draft, fallback: fallbackThumb)
            let text = [post.title, post.author].compactMap { $0 }.joined(separator: "\n")
            try await write(Data(text.utf8), "text.txt", .text, "text/plain", id, into: &draft)
            draft.missing("YouTube: the engine found no downloadable video (\(why))")
            return
        }
        func describe(_ s: SavedYouTubeVideo.Stream?) -> String {
            guard let s else { return "none" }
            let size = s.contentLength.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "size unknown"
            return "itag \(s.itag)" + (s.height.map { " \($0)p" } ?? "") + " " + size
        }
        draft.note("YouTube engine (\(video.client ?? "?")): video \(describe(video.video)), audio \(describe(video.audio)), muxed \(describe(video.muxed))")
        draft.kind = .youtube
        draft.title = video.title
        draft.author = video.author
        draft.site = "YouTube"
        draft.duration = video.durationSec
        draft.excerpt = video.description.map { String($0.prefix(1000)) }
        draft.published = video.publishDate.flatMap(SavedDates.parse)
        await thumbnail(video.thumbnail ?? fallbackThumb, id, into: &draft, fallback: fallbackThumb)

        let dir = folder(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("video.mp4")
        let videoPart = dir.appendingPathComponent("video-part.mp4")
        let audioPart = dir.appendingPathComponent("audio-part.m4a")
        func cleanUp() {
            for url in [videoPart, audioPart, out] { try? FileManager.default.removeItem(at: url) }
        }
        var saved = false
        var failures: [String] = []
        // 1. the best H.264 and the AAC sound, joined on the phone
        if let v = video.video, let a = video.audio {
            if let muxer {
                do {
                    let total = Double((v.contentLength ?? 0) + (a.contentLength ?? 0))
                    let videoShare = total > 0 ? Double(v.contentLength ?? 0) / total : 0.9
                    _ = try await ranged(v.url, length: v.contentLength, to: videoPart, id: id, share: (0, videoShare))
                    _ = try await ranged(a.url, length: a.contentLength, to: audioPart, id: id, share: (videoShare, 1 - videoShare))
                    do {
                        try await muxer.mux(video: videoPart, audio: audioPart, into: out)
                    } catch {
                        throw StepError(message: "joining video and sound: \(SavedDiagnostics.describe(error))")
                    }
                    try? FileManager.default.removeItem(at: videoPart)
                    try? FileManager.default.removeItem(at: audioPart)
                    saved = true
                    draft.note("YouTube: video and sound downloaded and joined")
                } catch let error where (error as? APIError) == .offline || error is CancellationError {
                    cleanUp()
                    throw error
                } catch {
                    cleanUp()
                    failures.append(SavedDiagnostics.describe(error))
                    draft.note("YouTube video + sound: \(SavedDiagnostics.describe(error))")
                }
            } else {
                draft.note("YouTube: no muxer, separate streams skipped")
            }
        }
        // 2. one stream with both (360p), when there is one
        if !saved, let m = video.muxed {
            do {
                _ = try await ranged(m.url, length: m.contentLength, to: out, id: id, share: (0, 1))
                saved = true
                draft.note("YouTube: single stream itag \(m.itag) downloaded" + (failures.isEmpty ? "" : " (fallback)"))
            } catch let error where (error as? APIError) == .offline || error is CancellationError {
                cleanUp()
                throw error
            } catch {
                cleanUp()
                failures.append(SavedDiagnostics.describe(error))
                draft.note("YouTube single stream: \(SavedDiagnostics.describe(error))")
            }
        }
        if saved {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
            draft.files.append(SavedFile(path: "video.mp4", role: .video, mime: "video/mp4", bytes: bytes))
        } else {
            draft.missing("YouTube: the video could not be downloaded" + (failures.first.map { " (\($0))" } ?? ""))
        }

        // subtitles: the ones written by people, else the automatic one
        let manual = video.captions.filter { !$0.auto }
        var captionText: [String] = []
        for c in (manual.isEmpty ? Array(video.captions.prefix(1)) : Array(manual.prefix(3))) {
            let sep = c.url.query == nil ? "?" : "&"
            guard let url = URL(string: c.url.absoluteString + sep + "fmt=vtt"),
                  let r = try? await get(url, accept: "text/vtt,*/*", maxBytes: 5_000_000) else { continue }
            let vtt = String(decoding: r.body, as: UTF8.self)
            guard vtt.hasPrefix("WEBVTT") else { continue }
            let lang = SavedFileName.safe(c.lang, fallbackExt: "x").replacingOccurrences(of: ".x", with: "")
            try await write(r.body, "captions.\(lang).vtt", .caption, "text/vtt", id, lang: c.lang, into: &draft)
            captionText.append(SavedCaptions.text(fromVTT: vtt))
        }
        let text = ([video.title, video.author ?? "", video.description ?? ""] + captionText).joined(separator: "\n\n")
        try await write(Data(text.utf8), "text.txt", .text, "text/plain", id, into: &draft)
    }
}
