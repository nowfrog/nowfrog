import XCTest
@testable import NowfrogCore

/// Downloads into files in the destination: the body is "<url>|<range>", or an HTTP failure for listed addresses.
/// A Range request reports the length it asked for (the body stays short), unless `partBytes` says otherwise.
final class FakeDownloader: SavedDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    var requests: [HTTPRequest] { lock.withLock { _requests } }
    let failing: @Sendable (URL) -> Int?
    let partBytes: @Sendable (HTTPRequest) -> Int?

    init(failing: @escaping @Sendable (URL) -> Int? = { _ in nil }, partBytes: @escaping @Sendable (HTTPRequest) -> Int? = { _ in nil }) {
        self.failing = failing
        self.partBytes = partBytes
    }

    func download(_ request: HTTPRequest, to destination: URL) async throws -> SavedDownload {
        lock.withLock { _requests.append(request) }
        if let status = failing(request.url) { throw SavedDownloadError.http(status) }
        let body = Data("\(request.url.absoluteString)|\(request.headers["Range"] ?? "")".utf8)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: destination)
        let mime: String? = request.url.pathExtension == "jpg" ? "image/jpeg" : request.url.pathExtension == "mp4" ? "video/mp4" : nil
        var bytes = body.count
        if let range = request.headers["Range"] {
            let b = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            if b.count == 2 { bytes = b[1] - b[0] + 1 }
        }
        return SavedDownload(bytes: partBytes(request) ?? bytes, mime: mime)
    }
}

struct FakeSessions: SavedSessionProviding {
    let cookies: [String: String]?
    func cookies(for site: SavedLoginSite) async -> [String: String]? { cookies }
}

struct FakeHarvester: SavedMediaHarvesting {
    let answer: SavedHarvest
    func harvest(_ url: URL, signedInTo site: SavedLoginSite?) async throws -> SavedHarvest { answer }
}

struct FakeYouTube: SavedYouTubeResolving {
    let answer: Result<SavedYouTubeVideo, Error>
    func video(_ id: String) async throws -> SavedYouTubeVideo { try answer.get() }
}

final class FakeMuxer: SavedMuxing, @unchecked Sendable {
    struct Failed: Error, LocalizedError { var errorDescription: String? { "AVFoundationErrorDomain -11838: Operation Stopped" } }
    private(set) var calls: [(URL, URL)] = []
    var fails = false
    func mux(video: URL, audio: URL, into output: URL) async throws {
        calls.append((video, audio))
        if fails { throw Failed() }
        try Data("muxed".utf8).write(to: output)
    }
}

struct FakeRenderer: SavedPageRendering {
    let html: String
    func html(for url: URL) async throws -> String { html }
}

final class SavedArchiverTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_360_800)

    private func setUp(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse,
                       downloader: FakeDownloader = FakeDownloader(),
                       youtube: SavedYouTubeResolving? = nil, renderer: SavedPageRendering? = nil,
                       muxer: FakeMuxer = FakeMuxer(), sessions: SavedSessionProviding? = nil,
                       sessionTransport: HTTPTransport? = nil,
                       harvester: SavedMediaHarvesting? = nil) throws -> (SavedArchiver, SavedStore, URL, MockTransport) {
        let dir = try makeTempDir(self)
        let store = SavedStore(directory: dir)
        let transport = MockTransport(handler)
        let archiver = SavedArchiver(store: store, transport: transport, downloader: downloader, youtube: youtube,
                                     muxer: muxer, renderer: renderer, sessions: sessions, sessionTransport: sessionTransport,
                                     harvester: harvester, now: { [t0] in t0 })
        return (archiver, store, dir, transport)
    }

    private static func html(_ s: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(s.utf8))
    }

    // MARK: Creating

    func testSavingALinkCreatesAQueuedItemAtOnce() async throws {
        let (archiver, store, _, _) = try setUp { _ in throw APIError.offline }
        let item = try await archiver.add(url: URL(string: "https://youtu.be/dQw4w9WgXcQ")!, title: nil, tags: ["music"], origin: .shareSheet)
        XCTAssertEqual(item.kind, .youtube)
        XCTAssertEqual(item.state, .queued)
        XCTAssertEqual(item.title, "youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(item.tags, ["music"])
        XCTAssertEqual(item.origin, .shareSheet)
        XCTAssertEqual(item.savedAt, t0)
        let stored = await store.item(item.id)
        XCTAssertEqual(stored, item)
        // the same address again: the existing item, not a copy
        let again = try await archiver.add(url: URL(string: "https://youtu.be/dQw4w9WgXcQ")!, title: "x", tags: ["more"], origin: .claude)
        XCTAssertEqual(again.id, item.id)
        XCTAssertEqual(again.tags, ["music", "more"])
        let all = try await store.load()
        XCTAssertEqual(all.count, 1)
    }

    func testImportingAFileKeepsIt() async throws {
        let (archiver, store, dir, _) = try setUp { _ in throw APIError.offline }
        let src = try makeTempDir(self).appendingPathComponent("Quarterly report.pdf")
        try Data("%PDF-1.7".utf8).write(to: src)
        let item = try await archiver.importFile(at: src, kind: .pdf, title: nil, origin: .shareSheet)
        XCTAssertEqual(item.kind, .pdf)
        XCTAssertEqual(item.state, .ready)
        XCTAssertEqual(item.title, "Quarterly report")
        XCTAssertEqual(item.files, [SavedFile(path: "Quarterly report.pdf", role: .document, mime: "application/pdf", bytes: 8)])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("\(item.id)/Quarterly report.pdf")))
        XCTAssertTrue(fileExists(src), "the original stays where it was")
        let image = try makeTempDir(self).appendingPathComponent("IMG_1.HEIC")
        try Data([1, 2]).write(to: image)
        let photo = try await archiver.importFile(at: image, kind: .image, title: nil, origin: .shortcuts)
        XCTAssertEqual(photo.files.first?.role, .image)
        let count = try await store.load().count
        XCTAssertEqual(count, 2)
    }

    func testAFileClaudeSentWaitsForApproval() async throws {
        let (archiver, _, _, _) = try setUp { _ in throw APIError.offline }
        let src = try makeTempDir(self).appendingPathComponent("notes.md")
        try Data("# Hi".utf8).write(to: src)
        let item = try await archiver.importFile(at: src, kind: .file, title: "Meeting notes", origin: .claude, awaitingApproval: true)
        XCTAssertEqual(item.state, .awaitingApproval)
        XCTAssertEqual(item.origin, .claude)
        XCTAssertEqual(item.title, "Meeting notes")
        _ = try await archiver.approve(item.id)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready, "a kept file has nothing to download once approved")
        XCTAssertEqual(done.files.map(\.path), ["notes.md"])
    }

    func testAFileLinkFromClaudeBecomesAFileOnceApproved() async throws {
        // save_link with a direct file address (Word document)
        let (archiver, _, dir, _) = try setUp { _ in HTTPResponse(status: 404) }
        let item = try await archiver.add(url: URL(string: "https://example.com/docs/Plan%202027.docx")!, title: nil, tags: [], origin: .claude)
        XCTAssertEqual(item.state, .awaitingApproval)
        XCTAssertEqual(item.kind, .file)
        _ = try await archiver.approve(item.id)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.kind, .file)
        XCTAssertEqual(done.files.map(\.path), ["Plan 2027.docx"])
        XCTAssertEqual(done.files.first?.role, .document)
        XCTAssertTrue(fileExists(dir.appendingPathComponent("\(item.id)/Plan 2027.docx")))
    }

    // MARK: Web pages

    func testAWebPageIsSavedForReadingOffline() async throws {
        let page = SavedExtractTests.articlePage
        let (archiver, store, dir, transport) = try setUp { r in
            switch r.url.absoluteString {
            case "https://news.example.com/2025/12/10/frogs-return": return Self.html(page)
            case "https://news.example.com/css/site.css": return HTTPResponse(status: 200, headers: ["Content-Type": "text/css"], body: Data("h1{}".utf8))
            case "https://news.example.com/img/frog-1-large.jpg": return HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([1, 2, 3]))
            default: return HTTPResponse(status: 404)
            }
        }
        let item = try await archiver.add(url: SavedExtractTests.base, title: nil, tags: [], origin: .shareSheet)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertNil(done.problem)
        XCTAssertEqual(done.kind, .article)
        XCTAssertEqual(done.title, "The frogs are back in the pond")
        XCTAssertEqual(done.author, "Grace Hopper")
        XCTAssertEqual(done.site, "Example News")
        XCTAssertEqual(done.excerpt, "After ten years, the frogs came back.")
        XCTAssertNotNil(done.publishedAt)
        let folder = dir.appendingPathComponent(item.id)
        XCTAssertEqual(Set(done.files.map(\.role)), [.reader, .snapshot, .text, .image, .thumbnail])
        let reader = try String(contentsOf: folder.appendingPathComponent("reader.html"), encoding: .utf8)
        XCTAssertTrue(reader.contains(#"src="images/1.jpg""#), "article images point at the local copies")
        XCTAssertTrue(fileExists(folder.appendingPathComponent("images/1.jpg")))
        let snapshot = try String(contentsOf: folder.appendingPathComponent("snapshot.html"), encoding: .utf8)
        XCTAssertTrue(snapshot.contains("data:image/jpeg;base64,AQID"))
        XCTAssertTrue(snapshot.contains("h1{}"))
        let text = try String(contentsOf: folder.appendingPathComponent("text.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("The council plans to protect the area"))
        XCTAssertEqual(done.file(.thumbnail)?.path, "thumb.jpg")
        let stored = await store.item(item.id)
        XCTAssertEqual(stored, done)
        XCTAssertTrue(transport.requests.first?.headers["User-Agent"]?.contains("Mozilla") ?? false)
    }

    func testAScriptOnlyPageIsRenderedFirst() async throws {
        let shell = "<html><head><title>App</title></head><body><div id=root></div><script src=app.js></script></body></html>"
        let rendered = "<html><head><title>Rendered</title></head><body>" + SavedExtractTests.articlePage.components(separatedBy: "<body>")[1]
        let (archiver, _, _, _) = try setUp({ r in
            r.url.host == "spa.test" ? Self.html(shell) : HTTPResponse(status: 404)
        }, renderer: FakeRenderer(html: rendered))
        let item = try await archiver.add(url: URL(string: "https://spa.test/a")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertNotNil(done.file(.reader))
    }

    func testAPDFLinkKeepsTheFile() async throws {
        let (archiver, _, dir, _) = try setUp { _ in HTTPResponse(status: 404) }
        let item = try await archiver.add(url: URL(string: "https://example.com/files/annual%20report.pdf")!, title: nil, tags: [], origin: .app)
        XCTAssertEqual(item.kind, .pdf)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.title, "annual report")
        XCTAssertEqual(done.files.map(\.path), ["annual report.pdf"])
        XCTAssertEqual(done.files.first?.role, .document)
        XCTAssertTrue(fileExists(dir.appendingPathComponent("\(item.id)/annual report.pdf")))
    }

    func testAPageThatIsReallyAPDFIsKeptAsOne() async throws {
        let (archiver, _, _, _) = try setUp { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "application/pdf"], body: Data("%PDF".utf8))
        }
        let item = try await archiver.add(url: URL(string: "https://example.com/download?id=3")!, title: "Paper", tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.kind, .pdf)
        XCTAssertEqual(done.files.first?.path, "Paper.pdf")
        XCTAssertEqual(done.state, .ready)
    }

    func testOfflineWaitsAndAGonePageFails() async throws {
        let (archiver, _, _, _) = try setUp { _ in throw APIError.offline }
        let item = try await archiver.add(url: URL(string: "https://example.com/a")!, title: nil, tags: [], origin: .app)
        let waitingValue = await archiver.archive(item.id)
        let waiting = try XCTUnwrap(waitingValue)
        XCTAssertEqual(waiting.state, .queued)
        XCTAssertEqual(waiting.problem, "Waiting for a connection")
        XCTAssertEqual(waiting.attempts, 1)

        let (gone, _, _, _) = try setUp { _ in HTTPResponse(status: 404) }
        let other = try await gone.add(url: URL(string: "https://example.com/b")!, title: nil, tags: [], origin: .app)
        let failedValue = await gone.archive(other.id)
        let failed = try XCTUnwrap(failedValue)
        XCTAssertEqual(failed.state, .partial, "the link is kept")
        XCTAssertEqual(failed.problem, "Only the link was saved: the page answered 404")
        XCTAssertEqual(failed.link, URL(string: "https://example.com/b"))
    }

    // MARK: Social

    func testARedditPostDownloadsItsMedia() async throws {
        let (archiver, _, dir, transport) = try setUp { r in
            r.url.absoluteString.hasPrefix("https://www.reddit.com/r/pics/comments/xyz/sunset.json")
                ? MockTransport.json(200, SavedSocialTests.redditImage) : HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://www.reddit.com/r/pics/comments/xyz/sunset/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.title, "Sunset over the lake")
        XCTAssertEqual(done.author, "u/froggy · r/pics")
        XCTAssertEqual(done.site, "Reddit")
        XCTAssertEqual(done.excerpt, "Taken last night.")
        XCTAssertEqual(done.files(.image).map(\.path), ["media-1.jpg"])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("\(item.id)/media-1.jpg")))
        XCTAssertNotNil(done.file(.thumbnail))
        XCTAssertEqual(transport.requests.first?.headers["Accept"], "application/json")
    }

    private static let redditOEmbed = #"{"author_name":"froggy","title":"Why frogs?","html":"<blockquote><a href=\"https://www.reddit.com/r/frogs/comments/abc1/why_frogs/\">Why frogs?</a> by <a href=\"https://www.reddit.com/user/froggy/\">u/froggy</a> in <a href=\"https://www.reddit.com/r/frogs/\">frogs</a></blockquote>"}"#

    private static func redditEmbed(_ type: String, _ body: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("""
        <shreddit-screenview-data data="{&quot;post&quot;:{&quot;type&quot;:&quot;\(type)&quot;,&quot;created_timestamp&quot;:1591383887171}}"></shreddit-screenview-data>
        <div id="embed-container" class="flex"><img src="https://b.thumbs.redditmedia.com/icon.png">\(body)</div>
        """.utf8))
    }

    /// Reddit refuses its JSON (403): a post of words alone is saved whole, with nothing reported missing.
    func testARedditTextPostIsSavedFromTheEmbed() async throws {
        let (archiver, _, _, _) = try setUp { r in
            if r.url.path == "/oembed" { return MockTransport.json(200, Self.redditOEmbed) }
            if r.url.absoluteString == "https://embed.reddit.com/r/frogs/comments/abc1/why_frogs/" {
                return Self.redditEmbed("text", #"<div id="t3_abc1-post-rtjson-content" class="md"> <p><strong>Because</strong> they&#39;re green.</p> </div>"#)
            }
            return HTTPResponse(status: 403)
        }
        let item = try await archiver.add(url: URL(string: "https://www.reddit.com/r/frogs/s/Ab12Cd")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertNil(done.problem)
        XCTAssertEqual(done.title, "Why frogs?")
        XCTAssertEqual(done.author, "u/froggy · r/frogs")
        XCTAssertEqual(done.excerpt, "Because they're green.")
        XCTAssertEqual(done.publishedAt?.timeIntervalSince1970 ?? 0, 1_591_383_887, accuracy: 1)
    }

    func testARedditPhotoIsSavedFromTheEmbed() async throws {
        let (archiver, _, _, _) = try setUp { r in
            if r.url.path == "/oembed" { return MockTransport.json(200, Self.redditOEmbed) }
            if r.url.host == "embed.reddit.com" {
                return Self.redditEmbed("image", #"<a href="https://i.redd.it/f58v.jpg"><img src="https://preview.redd.it/why-frogs-v0-f58v.jpg?width=640&amp;s=1"></a>"#)
            }
            return HTTPResponse(status: 403)
        }
        let item = try await archiver.add(url: URL(string: "https://www.reddit.com/r/frogs/comments/abc1/why_frogs/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertEqual(done.files(.image).count, 1, "the preview is the same photo")
    }

    /// Nothing answers: the link is there, named after its address.
    func testARedditPostThatCannotBeReadKeepsItsLink() async throws {
        let (archiver, _, _, _) = try setUp { _ in HTTPResponse(status: 403) }
        let item = try await archiver.add(url: URL(string: "https://www.reddit.com/r/frogs/comments/abc1/why_frogs/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertEqual(done.title, "Why frogs")
        XCTAssertEqual(done.problem, "Only the link was saved: Reddit didn't show the post")
        XCTAssertNotNil(done.link)
    }

    func testARedditVideoGetsItsSoundMuxedIn() async throws {
        let json = """
        [{"data":{"children":[{"data":{"title":"Clip","author":"a","subreddit_name_prefixed":"r/v","created_utc":1,"is_video":true,
          "secure_media":{"reddit_video":{"fallback_url":"https://v.redd.it/vid42/DASH_720.mp4?source=fallback","has_audio":true}}}}]}}]
        """
        // the newest audio name is missing: the next one is tried
        let downloader = FakeDownloader(failing: { $0.lastPathComponent == "DASH_AUDIO_128.mp4" ? 403 : nil })
        let muxer = FakeMuxer()
        let (archiver, _, dir, _) = try setUp({ r in
            r.url.path.hasSuffix(".json") ? MockTransport.json(200, json) : HTTPResponse(status: 404)
        }, downloader: downloader, muxer: muxer)
        let item = try await archiver.add(url: URL(string: "https://www.reddit.com/r/v/comments/1/clip/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.files(.video).map(\.path), ["media-1.mp4"])
        XCTAssertEqual(muxer.calls.count, 1)
        XCTAssertEqual(muxer.calls.first?.1.lastPathComponent, "media-1-audio.mp4")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("\(item.id)/media-1.mp4"), encoding: .utf8), "muxed")
        XCTAssertFalse(fileExists(dir.appendingPathComponent("\(item.id)/media-1-audio.mp4")), "parts removed after muxing")
    }

    func testAnXPostUsesTheEmbedData() async throws {
        let json = """
        {"created_at":"2025-12-01T10:00:00.000Z","text":"Frog","user":{"name":"Frog Fan","screen_name":"frogfan"},
         "mediaDetails":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/AAA.jpg"}]}
        """
        let (archiver, _, _, transport) = try setUp { r in
            r.url.host == "cdn.syndication.twimg.com" ? MockTransport.json(200, json) : HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://x.com/frogfan/status/20")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.title, "Frog Fan (@frogfan): Frog")
        XCTAssertEqual(done.files(.image).count, 1)
        XCTAssertEqual(transport.requests.first?.url.query, "id=20&lang=en&token=6dq1a2xwd93")
    }

    func testBlockedSocialMediaKeepsLinkCaptionAndPreview() async throws {
        let page = """
        <meta property="og:description" content="12 likes, 1 comments - froglover on December 1, 2025: &quot;Pond day&quot;.">
        <meta property="og:image" content="https://scontent.test/preview.jpg">
        """
        let (archiver, _, _, _) = try setUp { r in
            // the embed page asks for a login; the post page still has its tags
            if r.url.absoluteString.hasSuffix("/embed/captioned/") { return Self.html("<html>Log in</html>") }
            if r.url.host == "www.instagram.com" { return Self.html(page) }
            return HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/p/C1a2B3c4D5e/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertEqual(done.problem, "Instagram: embed had no media; login required — sign in to Instagram in Saved Settings")
        XCTAssertTrue(done.diagnostics.contains { $0.hasPrefix("Instagram embed: HTTP 200") && $0.contains("login page") }, "\(done.diagnostics)")
        XCTAssertTrue(done.diagnostics.contains("Instagram API: skipped, not signed in"))
        XCTAssertEqual(done.excerpt, "Pond day")
        XCTAssertEqual(done.author, "@froglover")
        XCTAssertEqual(done.title, "@froglover: Pond day")
        XCTAssertNotNil(done.file(.thumbnail))
        XCTAssertTrue(done.files(.image).isEmpty)
    }

    func testAFailedMediaDownloadIsPartialAndRetryStartsClean() async throws {
        let json = """
        {"created_at":"2025-12-01T10:00:00.000Z","text":"Frog","user":{"name":"F","screen_name":"f"},
         "mediaDetails":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/AAA.jpg"}]}
        """
        let downloader = FakeDownloader(failing: { $0.host == "pbs.twimg.com" && $0.query == "name=orig" ? 403 : nil })
        let (archiver, store, dir, _) = try setUp({ r in
            r.url.host == "cdn.syndication.twimg.com" ? MockTransport.json(200, json) : HTTPResponse(status: 404)
        }, downloader: downloader)
        let item = try await archiver.add(url: URL(string: "https://x.com/f/status/20")!, title: nil, tags: [], origin: .app)
        let partialValue = await archiver.archive(item.id)
        let partial = try XCTUnwrap(partialValue)
        XCTAssertEqual(partial.state, .partial)
        XCTAssertEqual(partial.problem, "X: 1 of 1 photos or videos could not be downloaded")
        XCTAssertTrue(partial.diagnostics.contains { $0.hasPrefix("X media 1 (image, pbs.twimg.com): HTTP 403") }, "\(partial.diagnostics)")
        // a stray file from the last attempt does not survive a retry
        try Data("old".utf8).write(to: dir.appendingPathComponent("\(item.id)/media-9.jpg"))
        _ = try await store.update(item.id) { $0.isFavorite = true }
        let againValue = await archiver.archive(item.id)
        let again = try XCTUnwrap(againValue)
        XCTAssertFalse(fileExists(dir.appendingPathComponent("\(item.id)/media-9.jpg")))
        XCTAssertTrue(again.isFavorite, "what the owner set survives a retry")
        XCTAssertEqual(again.attempts, 2)
    }

    // MARK: YouTube

    private func video(separate: Bool) -> SavedYouTubeVideo {
        let v = SavedYouTubeVideo.Stream(url: URL(string: "https://rr.test/v?itag=299")!, mimeType: "video/mp4", itag: 299, height: 1080, contentLength: 25 * 1_048_576)
        let a = SavedYouTubeVideo.Stream(url: URL(string: "https://rr.test/a?itag=140")!, mimeType: "audio/mp4", itag: 140, height: nil, contentLength: 1000)
        let m = SavedYouTubeVideo.Stream(url: URL(string: "https://rr.test/m?itag=18")!, mimeType: "video/mp4", itag: 18, height: 360, contentLength: nil)
        return SavedYouTubeVideo(id: "aqz-KE-bpKQ", title: "Big Buck Bunny", author: "Blender", channelId: "UC1", durationSec: 635,
                                 description: "A short film.", publishDate: nil,
                                 thumbnail: URL(string: "https://i.ytimg.com/vi/aqz-KE-bpKQ/maxresdefault.jpg"),
                                 captions: [.init(lang: "en", name: "English", url: URL(string: "https://www.youtube.com/api/timedtext?v=aqz")!, auto: true)],
                                 video: separate ? v : nil, audio: separate ? a : nil, muxed: separate ? nil : m, client: "VISIONOS")
    }

    func testAYouTubeVideoIsDownloadedInPartsAndMuxed() async throws {
        let downloader = FakeDownloader()
        let muxer = FakeMuxer()
        let vtt = "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello bunny\n"
        let (archiver, _, dir, transport) = try setUp({ r in
            r.url.path == "/api/timedtext" ? HTTPResponse(status: 200, body: Data(vtt.utf8)) : HTTPResponse(status: 404)
        }, downloader: downloader, youtube: FakeYouTube(answer: .success(video(separate: true))), muxer: muxer)
        let item = try await archiver.add(url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.title, "Big Buck Bunny")
        XCTAssertEqual(done.author, "Blender")
        XCTAssertEqual(done.site, "YouTube")
        XCTAssertEqual(done.durationSeconds, 635)
        XCTAssertEqual(done.excerpt, "A short film.")
        XCTAssertEqual(done.files(.video).map(\.path), ["video.mp4"])
        XCTAssertEqual(done.files(.caption).map(\.path), ["captions.en.vtt"])
        XCTAssertEqual(done.files(.caption).first?.lang, "en")
        XCTAssertNotNil(done.file(.thumbnail))
        XCTAssertEqual(muxer.calls.count, 1)
        // 25 MiB in 10 MiB parts, then the audio in one
        let ranges = downloader.requests.filter { $0.url.host == "rr.test" }.map { $0.headers["Range"] ?? "" }
        XCTAssertEqual(ranges, ["bytes=0-10485759", "bytes=10485760-20971519", "bytes=20971520-26214399", "bytes=0-999"])
        let folder = dir.appendingPathComponent(item.id)
        XCTAssertFalse(fileExists(folder.appendingPathComponent("video-part.mp4")))
        XCTAssertFalse(fileExists(folder.appendingPathComponent("audio-part.m4a")))
        XCTAssertTrue(transport.requests.contains { $0.url.query?.contains("fmt=vtt") == true })
        let text = try String(contentsOf: folder.appendingPathComponent("text.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("Hello bunny"), "captions are searchable")
    }

    func testAMuxedStreamNeedsNoMuxing() async throws {
        let muxer = FakeMuxer()
        let downloader = FakeDownloader()
        let (archiver, _, _, _) = try setUp({ _ in HTTPResponse(status: 404) }, downloader: downloader,
                                            youtube: FakeYouTube(answer: .success(video(separate: false))), muxer: muxer)
        let item = try await archiver.add(url: URL(string: "https://youtu.be/aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.files(.video).map(\.path), ["video.mp4"])
        XCTAssertTrue(muxer.calls.isEmpty)
        XCTAssertTrue(done.files(.caption).isEmpty, "captions that fail are skipped")
        XCTAssertEqual(downloader.requests.filter { $0.url.host == "rr.test" }.first?.headers["Range"], nil, "unknown length: one request")
    }

    func testWhenTheEngineFailsTheLinkAndPreviewStay() async throws {
        let oembed = #"{"title":"Big Buck Bunny","author_name":"Blender","thumbnail_url":"https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg"}"#
        struct Blocked: Error {}
        let (archiver, _, _, _) = try setUp({ r in
            r.url.path == "/oembed" ? MockTransport.json(200, oembed) : HTTPResponse(status: 404)
        }, youtube: FakeYouTube(answer: .failure(Blocked())))
        let item = try await archiver.add(url: URL(string: "https://youtu.be/aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertTrue(done.problem?.hasPrefix("YouTube: the engine found no downloadable video") ?? false, done.problem ?? "")
        XCTAssertTrue(done.diagnostics.contains { $0.hasPrefix("YouTube engine: ") }, "\(done.diagnostics)")
        XCTAssertEqual(done.title, "Big Buck Bunny")
        XCTAssertNotNil(done.file(.thumbnail))
    }

    func testWhenJoiningFailsTheSingleStreamIsKept() async throws {
        let muxer = FakeMuxer()
        muxer.fails = true
        var both = video(separate: true)
        both.muxed = video(separate: false).muxed
        let (archiver, _, dir, _) = try setUp({ _ in HTTPResponse(status: 404) },
                                              youtube: FakeYouTube(answer: .success(both)), muxer: muxer)
        let item = try await archiver.add(url: URL(string: "https://www.youtube.com/shorts/aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.files(.video).map(\.path), ["video.mp4"])
        XCTAssertEqual(muxer.calls.count, 1)
        XCTAssertTrue(done.diagnostics.contains { $0.contains("joining video and sound: AVFoundationErrorDomain -11838") }, "\(done.diagnostics)")
        XCTAssertTrue(done.diagnostics.contains("YouTube: single stream itag 18 downloaded (fallback)"))
        let folder = dir.appendingPathComponent(item.id)
        XCTAssertFalse(fileExists(folder.appendingPathComponent("video-part.mp4")))
        XCTAssertFalse(fileExists(folder.appendingPathComponent("audio-part.m4a")))
    }

    func testAShortPartIsAskedAgainThenReported() async throws {
        // the second part always comes back short
        let downloader = FakeDownloader(partBytes: { $0.headers["Range"] == "bytes=10485760-20971519" ? 5 : nil })
        let (archiver, _, _, _) = try setUp({ _ in HTTPResponse(status: 404) }, downloader: downloader,
                                            youtube: FakeYouTube(answer: .success(video(separate: true))))
        let item = try await archiver.add(url: URL(string: "https://youtu.be/aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertEqual(done.problem, "YouTube: the video could not be downloaded (part 2 of 3: got 5 of 10485760 bytes)")
        let asked = downloader.requests.filter { $0.headers["Range"] == "bytes=10485760-20971519" }.count
        XCTAssertEqual(asked, 2, "asked once more")
        XCTAssertTrue(done.files(.video).isEmpty)
    }

    func testAServerThatIgnoresRangeSendsTheWholeFileOnce() async throws {
        let downloader = FakeDownloader(partBytes: { $0.headers["Range"] == "bytes=0-10485759" ? 25 * 1_048_576 : nil })
        let (archiver, _, _, _) = try setUp({ _ in HTTPResponse(status: 404) }, downloader: downloader,
                                            youtube: FakeYouTube(answer: .success(video(separate: true))))
        let item = try await archiver.add(url: URL(string: "https://youtu.be/aqz-KE-bpKQ")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        XCTAssertEqual(doneValue?.state, .ready)
        let videoRanges = downloader.requests.filter { $0.url.path == "/v" }.map { $0.headers["Range"] ?? "" }
        XCTAssertEqual(videoRanges, ["bytes=0-10485759"])
    }

    // MARK: Instagram

    private static func embed(_ media: [String: Any]?) -> HTTPResponse { html(SavedInstagramTests.embedPage(media)) }

    func testAnInstagramCarouselKeepsPhotosAndVideosInOrder() async throws {
        let (archiver, _, dir, _) = try setUp { r in
            r.url.absoluteString.hasSuffix("/p/C1a2B3c4D5e/embed/captioned/") ? Self.embed(SavedInstagramTests.carousel) : HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/p/C1a2B3c4D5e/?igsh=abc")!, title: nil, tags: [], origin: .shareSheet)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.title, "@froglover: Pond day 🐸")
        XCTAssertEqual(done.files.filter { $0.role == .image || $0.role == .video }.map(\.path), ["media-1.jpg", "media-2.mp4", "media-3.jpg"])
        XCTAssertEqual(done.files(.video).first?.mime, "video/mp4")
        XCTAssertTrue(fileExists(dir.appendingPathComponent("\(item.id)/media-2.mp4")))
        XCTAssertTrue(done.diagnostics.contains("Instagram embed (data): 3 items"), "\(done.diagnostics)")
        XCTAssertTrue(done.diagnostics.contains("Instagram: 3 of 3 downloaded (photo, video, photo)"))
        XCTAssertFalse(done.diagnostics.joined().contains("igsh=abc"), "share ids are not in the diagnostics")
    }

    func testAReelHiddenByTheEmbedComesFromTheSignedInAPI() async throws {
        let reel = #"{"items":[{"media_type":2,"user":{"username":"froglover"},"video_versions":[{"width":1080,"height":1920,"url":"https://scontent-xx.cdninstagram.com/o1/reel.mp4"}],"image_versions2":{"candidates":[{"width":1080,"height":1920,"url":"https://scontent-xx.cdninstagram.com/reel.jpg"}]}}]}"#
        let signed = MockTransport { r in
            r.url.absoluteString.hasSuffix("/api/v1/media/3000000000000000002/info/") ? MockTransport.json(200, reel) : HTTPResponse(status: 404)
        }
        let (archiver, _, _, transport) = try setUp({ r in
            r.url.absoluteString.hasSuffix("/embed/captioned/") ? Self.embed(SavedInstagramTests.reelWithoutAddress) : HTTPResponse(status: 404)
        }, sessions: FakeSessions(cookies: ["sessionid": "sess-1", "csrftoken": "csrf1", "ds_user_id": "7"]),
           sessionTransport: signed)
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/reel/C1a2B3c4D5e/")!, title: nil, tags: [], origin: .shareSheet)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertEqual(done.files(.video).map(\.path), ["media-1.mp4"])
        XCTAssertEqual(done.excerpt, "Jump!", "the embed's caption fills what the API left out")
        let api = try XCTUnwrap(signed.requests.first)
        XCTAssertEqual(api.headers["X-IG-App-ID"], "936619743392459")
        XCTAssertEqual(api.headers["X-CSRFToken"], "csrf1")
        XCTAssertTrue(api.headers["Cookie"]?.contains("sessionid=sess-1") ?? false)
        XCTAssertFalse(transport.requests.contains { $0.headers["Cookie"] != nil }, "cookies only go through the signed-in session")
        let report = SavedDiagnostics.report(done, app: "1.0", system: "iOS 26")
        XCTAssertFalse(report.contains("sess-1") || report.contains("csrf1"), report)
        XCTAssertTrue(report.contains("Instagram API (signed in): 1 item"), report)
    }

    func testAReelHiddenByTheEmbedWithoutLoginKeepsTheStillAndSaysWhy() async throws {
        let (archiver, _, _, _) = try setUp { r in
            r.url.absoluteString.hasSuffix("/embed/captioned/") ? Self.embed(SavedInstagramTests.reelWithoutAddress) : HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/reel/C1a2B3c4D5e/")!, title: nil, tags: [], origin: .shareSheet)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertEqual(done.problem, "Instagram: the embed shows the video only as a still; sign in to Instagram in Saved Settings")
        XCTAssertEqual(done.files(.image).map(\.path), ["media-1.jpg"])
        XCTAssertEqual(Array(done.diagnostics.prefix(3)), [
            "Saving https://www.instagram.com/reel/C1a2B3c4D5e/ as Instagram",
            "Instagram embed (data): 1 item, 1 video without address",
            "Instagram API: skipped, not signed in",
        ])
    }

    func testTheWebViewFindsTheMediaWhenTheEmbedHasNone() async throws {
        let harvest = SavedHarvest(items: [
            .init(kind: .video, url: URL(string: "https://scontent-xx.cdninstagram.com/o1/v/reel.mp4")!),
            .init(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/t51.2885-19/me.jpg")!),
        ])
        let (archiver, _, _, _) = try setUp({ r in
            r.url.absoluteString.hasSuffix("/embed/captioned/") ? Self.html("<html>Log in</html>") : HTTPResponse(status: 404)
        }, harvester: FakeHarvester(answer: harvest))
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/p/C1a2B3c4D5e/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertEqual(done.files(.video).map(\.path), ["media-1.mp4"])
        XCTAssertTrue(done.diagnostics.contains("Instagram page in a web view: 0 photos, 1 videos"))
    }

    func testABlobVideoInTheWebViewIsReported() async throws {
        let (archiver, _, _, _) = try setUp({ r in
            r.url.absoluteString.hasSuffix("/embed/captioned/") ? Self.embed(SavedInstagramTests.reelWithoutAddress) : HTTPResponse(status: 404)
        }, harvester: FakeHarvester(answer: SavedHarvest(items: [], blobVideos: 1)))
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/reel/C1a2B3c4D5e/")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .partial)
        XCTAssertTrue(done.diagnostics.contains("Instagram page in a web view: 0 photos, 0 videos, 1 streamed from blob: (cannot be downloaded)"),
                      "\(done.diagnostics)")
        XCTAssertEqual(done.files(.image).count, 1, "the embed's still stays")
    }

    func testAShareLinkIsFollowedToItsPost() async throws {
        let (archiver, _, _, _) = try setUp { r in
            if r.url.path == "/share/reel/BAxyz" { return HTTPResponse(status: 302, headers: ["Location": "https://www.instagram.com/reel/C1a2B3c4D5e/?igsh=1"]) }
            if r.url.absoluteString.hasSuffix("/p/C1a2B3c4D5e/embed/captioned/") { return Self.embed(SavedInstagramTests.carousel) }
            return HTTPResponse(status: 404)
        }
        let item = try await archiver.add(url: URL(string: "https://www.instagram.com/share/reel/BAxyz")!, title: nil, tags: [], origin: .app)
        let doneValue = await archiver.archive(item.id)
        let done = try XCTUnwrap(doneValue)
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.files.filter { $0.role == .image || $0.role == .video }.count, 3)
        XCTAssertTrue(done.diagnostics.contains("Instagram share link → post C1a2B3c4D5e"))
    }

    // MARK: Instagram stories

    private static let signedInCookies = FakeSessions(cookies: ["sessionid": "sess-1", "csrftoken": "csrf1"])

    private static func storyItem(_ pk: String, video: Bool) -> String {
        let image = #""image_versions2":{"candidates":[{"width":1080,"height":1920,"url":"https://scontent-xx.cdninstagram.com/\#(pk).jpg"}]}"#
        let film = #""video_versions":[{"width":720,"height":1280,"url":"https://scontent-xx.cdninstagram.com/o1/\#(pk).mp4"}],"#
        return #"{"pk":"\#(pk)","id":"\#(pk)_7","taken_at":1765000000,"user":{"username":"froglover"},\#(video ? film : "")\#(image)}"#
    }

    private func archiveStory(_ link: String, sessions: FakeSessions?, signed: MockTransport) async throws -> (SavedItem, MockTransport) {
        let (archiver, _, _, transport) = try setUp({ r in
            r.url.host == "www.instagram.com" ? Self.html("<html><body><a href='/accounts/login/'>Log in</a></body></html>") : HTTPResponse(status: 404)
        }, sessions: sessions, sessionTransport: signed)
        let item = try await archiver.add(url: URL(string: link)!, title: nil, tags: [], origin: .shareSheet)
        let done = await archiver.archive(item.id)
        return (try XCTUnwrap(done), transport)
    }

    func testAStoryComesFromTheSignedInAPI() async throws {
        let signed = MockTransport { r in
            r.url.path.hasPrefix("/api/v1/media/3512345678901234567/info") ? MockTransport.json(200, #"{"items":[\#(Self.storyItem("3512345678901234567", video: true))]}"#)
                : HTTPResponse(status: 404)
        }
        let (done, transport) = try await archiveStory("https://www.instagram.com/stories/froglover/3512345678901234567?utm_source=ig_story_item_share&igsh=abc",
                                                       sessions: Self.signedInCookies, signed: signed)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertEqual(done.files(.video).map(\.path), ["media-1.mp4"])
        XCTAssertEqual(done.title, "@froglover: story")
        XCTAssertFalse(transport.requests.contains { $0.headers["Cookie"] != nil })
        XCTAssertFalse(transport.requests.contains { $0.url.host == "www.instagram.com" }, "the login page is never fetched")
    }

    func testAUsersStoriesAreAllKept() async throws {
        let signed = MockTransport { r in
            if r.url.path.contains("web_profile_info") { return MockTransport.json(200, #"{"data":{"user":{"id":"7"}}}"#) }
            guard r.url.path.contains("reels_media"), r.url.query == "reel_ids=7" else { return HTTPResponse(status: 404) }
            return MockTransport.json(200, #"{"reels_media":[{"user":{"username":"froglover"},"items":[\#(Self.storyItem("1", video: false)),\#(Self.storyItem("2", video: true))]}]}"#)
        }
        let (done, _) = try await archiveStory("https://www.instagram.com/stories/froglover/", sessions: Self.signedInCookies, signed: signed)
        XCTAssertEqual(done.state, .ready, "\(done.diagnostics)")
        XCTAssertEqual(done.files.filter { $0.role == .image || $0.role == .video }.map(\.path), ["media-1.jpg", "media-2.mp4"])
    }

    func testAStoryWithoutLoginKeepsTheLinkAndSaysWhy() async throws {
        let (done, _) = try await archiveStory("https://www.instagram.com/stories/froglover/3512345678901234567/", sessions: nil,
                                               signed: MockTransport { _ in HTTPResponse(status: 500) })
        XCTAssertEqual(done.state, .partial)
        XCTAssertEqual(done.files, [], "not a copy of the login page")
        XCTAssertEqual(done.problem, "Instagram shows stories only to signed-in people: sign in to Instagram in Saved Settings, then Retry")
    }

    func testAnExpiredStorySaysSo() async throws {
        let (done, _) = try await archiveStory("https://www.instagram.com/stories/froglover/3512345678901234567/", sessions: Self.signedInCookies,
                                               signed: MockTransport { r in
            r.url.path.contains("web_profile_info") ? MockTransport.json(200, #"{"data":{"user":{"id":"7"}}}"#)
                : r.url.path.contains("reels_media") ? MockTransport.json(200, #"{"reels_media":[],"reels":{}}"#) : HTTPResponse(status: 404)
        })
        XCTAssertEqual(done.state, .partial)
        XCTAssertTrue(done.problem?.contains("24 hours") ?? false, done.problem ?? "")
    }

    func testStoryLinks() {
        func story(_ s: String) -> InstagramStory? { InstagramStory(URL(string: s)!) }
        XCTAssertEqual(story("https://www.instagram.com/stories/frog.lover_1/351_7/?igsh=1"), InstagramStory(user: "frog.lover_1", mediaID: "351"))
        XCTAssertEqual(story("https://instagram.com/stories/froglover"), InstagramStory(user: "froglover"))
        XCTAssertEqual(story("https://www.instagram.com/stories/highlights/179/"), InstagramStory(highlight: "179"))
        // base64 of "highlight:17912345678901234"
        XCTAssertEqual(story("https://www.instagram.com/s/aGlnaGxpZ2h0OjE3OTEyMzQ1Njc4OTAxMjM0?story_media_id=351_7&igsh=1"),
                       InstagramStory(mediaID: "351", highlight: "17912345678901234"))
        XCTAssertNil(story("https://www.instagram.com/froglover/"))
        XCTAssertNil(story("https://www.instagram.com/p/C1a2B3c4D5e/"))
        XCTAssertNil(story("https://example.com/stories/froglover/1/"))
    }

    // MARK: Diagnostics

    func testDiagnosticsReportHasNoSecrets() {
        var item = SavedItem(id: "20261211-101500-abcd", url: "https://www.instagram.com/reel/C1/?igsh=SHAREID", kind: .instagram, title: "x", savedAt: t0)
        item.state = .partial
        item.attempts = 2
        item.problem = "Instagram: no media"
        item.diagnostics = ["fetched https://scontent.cdninstagram.com/v/a.mp4?oh=SIGNATURE&oe=1", "Cookie: sessionid=SECRET; csrftoken=TOKEN"]
        let report = SavedDiagnostics.report(item, app: "1.0 (7)", system: "iOS 26.1")
        XCTAssertTrue(report.contains("Item 20261211-101500-abcd · Instagram · partial · attempt 2"))
        XCTAssertTrue(report.contains("Link: https://www.instagram.com/reel/C1/"))
        for secret in ["SHAREID", "SIGNATURE", "SECRET", "TOKEN"] { XCTAssertFalse(report.contains(secret), secret) }
        XCTAssertTrue(report.contains("https://scontent.cdninstagram.com/v/a.mp4?…"))
        XCTAssertEqual(SavedDiagnostics.describe(SavedDownloadError.http(403)), "HTTP 403")
        XCTAssertEqual(SavedDiagnostics.describe(APIError.offline), "offline")
        let old = #"{"id":"1","url":"https://a.test","kind":"article","title":"t","savedAt":0}"#
        XCTAssertEqual(try JSONDecoder().decode(SavedItem.self, from: Data(old.utf8)).diagnostics, [], "items saved before keep loading")
    }

    func testRangesForAKnownLength() {
        XCTAssertEqual(SavedRanges.ranges(length: 5, chunk: 2), ["bytes=0-1", "bytes=2-3", "bytes=4-4"])
        XCTAssertEqual(SavedRanges.ranges(length: 0, chunk: 2), [])
        XCTAssertEqual(SavedRanges.ranges(length: 10 * 1_048_576, chunk: SavedRanges.chunk), ["bytes=0-10485759"])
    }

    func testSafeFileNames() {
        XCTAssertEqual(SavedFileName.safe("a/b:c?.pdf", fallbackExt: "pdf"), "a-b-c-.pdf")
        XCTAssertEqual(SavedFileName.safe("", fallbackExt: "pdf"), "file.pdf")
        XCTAssertEqual(SavedFileName.safe(".hidden", fallbackExt: "dat"), "hidden.dat")
        XCTAssertEqual(SavedFileName.safe("item.json", fallbackExt: "json"), "item-file.json", "never the item's own file")
        XCTAssertEqual(SavedFileName.ext(for: "image/png"), "png")
        XCTAssertEqual(SavedFileName.ext(for: "image/jpeg; charset=x"), "jpg")
        XCTAssertEqual(SavedFileName.ext(for: "video/mp4"), "mp4")
        XCTAssertNil(SavedFileName.ext(for: "application/x-unknown"))
    }
}
