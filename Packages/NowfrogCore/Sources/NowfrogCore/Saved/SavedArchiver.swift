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
    public var errorDescription: String? {
        switch self {
        case .http(let status): return "The server answered \(status)"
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
    /// The host of the link being archived when Andrea saved it himself (share sheet, Shortcuts, the app): it may be
    /// on his own network. Everything else is checked by `SavedNetworkGuard`.
    @TaskLocal static var trustedHost: String?
    private let now: @Sendable () -> Date
    private var progress: (@Sendable (String, Double) -> Void)?

    public init(store: SavedStore, transport: HTTPTransport, downloader: SavedDownloading, youtube: SavedYouTubeResolving?,
                muxer: SavedMuxing?, renderer: SavedPageRendering?, resolver: SavedHostResolving? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.transport = transport
        self.downloader = downloader
        self.youtube = youtube
        self.muxer = muxer
        self.renderer = renderer
        self.resolver = resolver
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

    /// Keeps a shared file (copied; the original stays).
    public func importFile(at source: URL, kind: SavedKind, title: String?, origin: SavedOrigin) async throws -> SavedItem {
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
        item.state = .ready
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

    private struct HTTPStatus: Error { let status: Int }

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
        do {
          try await Self.$trustedHost.withValue(trusted) {
            switch SavedSource.classify(link) {
            case .youtube(let videoId): try await youtube(videoId, link, id, &draft)
            case .reddit: try await reddit(link, id, &draft)
            case .x(let status?): try await xPost(status, link, id, &draft)
            case .tiktok: try await tiktok(link, id, &draft)
            case .instagram(let code?): try await instagram(code, link, id, &draft)
            case .pdf, .image, .video, .file: try await directFile(link, id, autoTitle ? nil : start.title, &draft)
            case .web, .x(nil), .instagram(nil): try await webPage(link, id, autoTitle ? nil : start.title, &draft)
            }
          }
        } catch let error {
            try? await store.clearFiles(of: id)
            let offline = (error as? APIError) == .offline
            let problem: String
            if offline {
                problem = Self.offlineProblem
            } else if let s = error as? HTTPStatus {
                problem = "The page answered \(s.status)"
            } else if let d = error as? SavedDownloadError {
                problem = d.localizedDescription
            } else {
                problem = (error as? LocalizedError)?.errorDescription ?? "Could not be saved"
            }
            return try? await store.update(id) {
                $0.state = offline ? .queued : .failed
                $0.problem = problem
                $0.files = []
            }
        }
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
            item.problem = final.mediaMissing ? Self.mediaProblem : nil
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

    /// A big file in Range parts when its length is known (YouTube), else in one request.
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
        for (i, range) in ranges.enumerated() {
            var r = request
            r.headers["Range"] = range
            let part = target.appendingPathExtension("part")
            _ = try await guardedDownload(r, to: part)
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

    private func finish(_ post: SavedPost, expectMedia: Bool, _ id: String, _ draft: inout Draft) async throws {
        draft.title = post.displayTitle
        draft.author = post.author
        draft.site = post.site
        draft.excerpt = post.caption
        draft.published = post.published
        var missing = expectMedia && post.media.isEmpty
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
                missing = true
            }
        }
        await thumbnail(post.thumbnail, id, into: &draft)
        let text = [post.displayTitle, post.author, post.caption].compactMap { $0 }.joined(separator: "\n\n")
        try await write(Data(text.utf8), "text.txt", .text, "text/plain", id, into: &draft)
        draft.mediaMissing = missing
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
        if let json, let r = try? await get(json, accept: "application/json", agent: Self.apiAgent, maxBytes: 8_000_000),
           let post = RedditPost.parse(r.body) {
            try await finish(post, expectMedia: false, id, &draft)
            return
        }
        try await finish(try await openGraphPost(link, site: "Reddit"), expectMedia: true, id, &draft)
    }

    private func xPost(_ status: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        if let r = try? await get(XPost.syndicationURL(id: status), accept: "application/json", maxBytes: 4_000_000),
           let post = XPost.parse(r.body) {
            try await finish(post, expectMedia: false, id, &draft)
            return
        }
        let r = try await get(XPost.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
        guard let post = XPost.parseOEmbed(r.body) else { throw HTTPStatus(status: 404) }
        try await finish(post, expectMedia: true, id, &draft)
    }

    private func tiktok(_ link: URL, _ id: String, _ draft: inout Draft) async throws {
        if let r = try? await get(link, accept: "text/html"),
           let post = TikTokPost.parse(html: Self.decode(r.body, contentType: Self.header(r, "Content-Type"))) {
            try await finish(post, expectMedia: true, id, &draft)
            return
        }
        let r = try await get(TikTokPost.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
        guard let post = TikTokPost.parseOEmbed(r.body) else { throw HTTPStatus(status: 404) }
        try await finish(post, expectMedia: true, id, &draft)
    }

    private func instagram(_ code: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        if let r = try? await get(InstagramPost.embedURL(shortcode: code), accept: "text/html"),
           let post = InstagramPost.parseEmbed(html: Self.decode(r.body, contentType: Self.header(r, "Content-Type"))) {
            try await finish(post, expectMedia: true, id, &draft)
            return
        }
        try await finish(try await openGraphPost(link, site: "Instagram"), expectMedia: true, id, &draft)
    }

    // MARK: YouTube

    private func youtube(_ videoId: String, _ link: URL, _ id: String, _ draft: inout Draft) async throws {
        let fallbackThumb = URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
        let video: SavedYouTubeVideo
        do {
            guard let youtube else { throw HTTPStatus(status: 0) }
            video = try await youtube.video(videoId)
        } catch {
            // the link, title and preview stay; the video does not
            let r = try await get(SavedYouTubeVideo.oembedURL(link), accept: "application/json", maxBytes: 1_000_000)
            guard let post = SavedPost.parseYouTubeOEmbed(r.body) else { throw HTTPStatus(status: 404) }
            draft.title = post.title
            draft.author = post.author
            draft.site = "YouTube"
            await thumbnail(post.thumbnail, id, into: &draft, fallback: fallbackThumb)
            let text = [post.title, post.author].compactMap { $0 }.joined(separator: "\n")
            try await write(Data(text.utf8), "text.txt", .text, "text/plain", id, into: &draft)
            draft.mediaMissing = true
            return
        }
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
        do {
            if let v = video.video, let a = video.audio, let muxer {
                let videoPart = dir.appendingPathComponent("video-part.mp4")
                let audioPart = dir.appendingPathComponent("audio-part.m4a")
                let total = Double((v.contentLength ?? 0) + (a.contentLength ?? 0))
                let videoShare = total > 0 ? Double(v.contentLength ?? 0) / total : 0.9
                _ = try await ranged(v.url, length: v.contentLength, to: videoPart, id: id, share: (0, videoShare))
                _ = try await ranged(a.url, length: a.contentLength, to: audioPart, id: id, share: (videoShare, 1 - videoShare))
                try await muxer.mux(video: videoPart, audio: audioPart, into: out)
                try? FileManager.default.removeItem(at: videoPart)
                try? FileManager.default.removeItem(at: audioPart)
            } else if let m = video.muxed ?? video.video {
                _ = try await ranged(m.url, length: m.contentLength, to: out, id: id, share: (0, 1))
            } else {
                draft.mediaMissing = true
            }
            if !draft.mediaMissing {
                let bytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
                draft.files.append(SavedFile(path: "video.mp4", role: .video, mime: "video/mp4", bytes: bytes))
            }
        } catch let error where (error as? APIError) == .offline {
            throw error
        } catch {
            for name in ["video-part.mp4", "audio-part.m4a", "video.mp4"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
            draft.mediaMissing = true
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
