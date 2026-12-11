import AVFoundation
import Foundation
import NowfrogCore
import WebKit

// What the Saved archiver (NowfrogCore) needs from the phone: background downloads, the Music YouTube engine,
// AVFoundation muxing, and a web view for pages that only exist after their scripts ran.

/// Big files go straight to disk through their own URLSession (the archive run asks iOS for background time).
/// Not a background session: iOS follows redirects of background tasks without asking, and every redirect must be
/// checked against the private network (`SavedNetworkGuard`) before it is followed.
final class SavedDownloader: NSObject, SavedDownloading, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct Waiter {
        let destination: URL
        let continuation: CheckedContinuation<SavedDownload, Error>
        var result: Result<SavedDownload, Error>?
    }

    private let lock = NSLock()
    private var waiters: [Int: Waiter] = [:]
    private let resolver: SavedHostResolving
    private var session: URLSession!

    init(resolver: SavedHostResolving) {
        self.resolver = resolver
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let original = task.originalRequest?.url?.host?.lowercased()
        let resolver = self.resolver
        Task {
            completionHandler(await SavedRedirects.allowed(request, from: original, resolver: resolver) ? request : nil)
        }
    }

    func download(_ request: HTTPRequest, to destination: URL) async throws -> SavedDownload {
        var r = URLRequest(url: request.url)
        r.httpMethod = request.method
        for (name, value) in request.headers { r.setValue(value, forHTTPHeaderField: name) }
        let session = self.session!
        let task = session.downloadTask(with: r)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<SavedDownload, Error>) in
                lock.withLock { waiters[id] = Waiter(destination: destination, continuation: c) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    // The file handed to didFinishDownloadingTo is deleted when the call returns: it is moved here, at once.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard let destination = lock.withLock({ waiters[id]?.destination }) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let result: Result<SavedDownload, Error>
        if !(200...299).contains(status) {
            result = .failure(SavedDownloadError.http(status))
        } else {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.moveItem(at: location, to: destination)
                let bytes = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0
                result = .success(SavedDownload(bytes: bytes, mime: http?.mimeType))
            } catch {
                result = .failure(error)
            }
        }
        lock.withLock { waiters[id]?.result = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        guard let waiter = lock.withLock({ waiters.removeValue(forKey: id) }) else { return }
        if let error {
            waiter.continuation.resume(throwing: Self.map(error))
        } else if let result = waiter.result {
            waiter.continuation.resume(with: result)
        } else {
            waiter.continuation.resume(throwing: SavedDownloadError.http((task.response as? HTTPURLResponse)?.statusCode ?? 0))
        }
    }

    private static func map(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return APIError.offline
        case .cancelled:
            return CancellationError()
        default:
            return e
        }
    }
}

/// A redirect is followed to the same host, or to a public address.
enum SavedRedirects {
    static func allowed(_ request: URLRequest, from originalHost: String?, resolver: SavedHostResolving) async -> Bool {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        if let originalHost, url.host?.lowercased() == originalHost { return true }
        return (try? await SavedNetworkGuard.check(url, resolver: resolver)) != nil
    }
}

/// The session behind the archiver's page requests: redirects come back as answers, the archiver checks and follows them.
final class SavedNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func transport() -> URLSessionTransport {
        URLSessionTransport(session: URLSession(configuration: .default, delegate: SavedNoRedirects(), delegateQueue: nil))
    }

    /// For requests that carry a signed-in site's cookies (set by the archiver as a header): this session adds no
    /// cookies of its own and keeps none it is sent, so they never mix with the anonymous requests' cookies.
    static func cookielessTransport() -> URLSessionTransport {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSessionTransport(session: URLSession(configuration: config, delegate: SavedNoRedirects(), delegateQueue: nil))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// getaddrinfo, off the main thread.
struct SavedSystemResolver: SavedHostResolving {
    func addresses(of host: String) async -> [String] {
        await Task.detached(priority: .userInitiated) { Self.lookup(host) }.value
    }

    nonisolated static func lookup(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let ai = node {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if !out.contains(text) { out.append(text) }
            }
            node = ai.pointee.ai_next
        }
        return out
    }
}

/// The Music engine (JavaScriptCore), started on first use; Saved shares Music's Innertube session.
struct SavedYouTubeEngine: SavedYouTubeResolving {
    let client: @Sendable () async -> YouTubeClient?

    func video(_ id: String) async throws -> SavedYouTubeVideo {
        guard let yt = await client() else {
            throw YouTubeError(name: "Missing", message: "The YouTube engine could not start")
        }
        return try await yt.video(id)
    }
}

/// Puts the H.264 video and the AAC sound into one MP4 without re-encoding: an export of a composition first (each
/// track's own time range, so an edit list or a sound a little longer than the picture cannot stop it), else the
/// samples copied one by one into a new file. The error says what each way answered, for the item's diagnostics.
struct SavedAVMuxer: SavedMuxing {
    struct Failed: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    func mux(video: URL, audio: URL, into output: URL) async throws {
        var problems: [String] = []
        do {
            try await export(video: video, audio: audio, into: output)
            return
        } catch {
            try? FileManager.default.removeItem(at: output)
            problems.append("export: " + SavedDiagnostics.describe(error))
        }
        do {
            try await rewrite(video: video, audio: audio, into: output)
            return
        } catch {
            try? FileManager.default.removeItem(at: output)
            problems.append("copy: " + SavedDiagnostics.describe(error))
        }
        throw Failed(reason: problems.joined(separator: "; "))
    }

    private func export(video: URL, audio: URL, into output: URL) async throws {
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        let videoAsset = AVURLAsset(url: video, options: options)
        let audioAsset = AVURLAsset(url: audio, options: options)
        guard let v = try await videoAsset.loadTracks(withMediaType: .video).first else { throw Failed(reason: "no picture track in the download") }
        guard let a = try await audioAsset.loadTracks(withMediaType: .audio).first else { throw Failed(reason: "no sound track in the download") }
        let vRange = try await v.load(.timeRange)
        let aRange = try await a.load(.timeRange)
        guard vRange.duration.seconds > 0 else { throw Failed(reason: "the picture track is empty") }
        let composition = AVMutableComposition()
        guard let vTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let aTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failed(reason: "no composition track")
        }
        try vTrack.insertTimeRange(vRange, of: v, at: .zero)
        vTrack.preferredTransform = try await v.load(.preferredTransform)
        let soundLength = CMTimeMinimum(vRange.duration, aRange.duration)
        if soundLength.seconds > 0 {
            try aTrack.insertTimeRange(CMTimeRange(start: aRange.start, duration: soundLength), of: a, at: .zero)
        }
        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failed(reason: "no passthrough export")
        }
        try await session.export(to: output, as: .mp4)
    }

    /// AVAssetReader → AVAssetWriter with no settings: the compressed samples are copied as they are.
    private func rewrite(video: URL, audio: URL, into output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let v = try await videoAsset.loadTracks(withMediaType: .video).first,
              let a = try await audioAsset.loadTracks(withMediaType: .audio).first else { throw Failed(reason: "a track is missing") }
        let vFormat = try await v.load(.formatDescriptions).first
        let aFormat = try await a.load(.formatDescriptions).first
        let transform = try await v.load(.preferredTransform)
        let videoReader = try AVAssetReader(asset: videoAsset)
        let audioReader = try AVAssetReader(asset: audioAsset)
        let videoOut = AVAssetReaderTrackOutput(track: v, outputSettings: nil)
        let audioOut = AVAssetReaderTrackOutput(track: a, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        audioOut.alwaysCopiesSampleData = false
        guard videoReader.canAdd(videoOut), audioReader.canAdd(audioOut) else { throw Failed(reason: "the tracks cannot be read") }
        videoReader.add(videoOut)
        audioReader.add(audioOut)
        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vFormat)
        videoIn.transform = transform
        videoIn.expectsMediaDataInRealTime = false
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: aFormat)
        audioIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn), writer.canAdd(audioIn) else { throw Failed(reason: "the file cannot take these tracks") }
        writer.add(videoIn)
        writer.add(audioIn)
        guard videoReader.startReading(), audioReader.startReading() else {
            throw videoReader.error ?? audioReader.error ?? Failed(reason: "reading did not start")
        }
        guard writer.startWriting() else { throw writer.error ?? Failed(reason: "writing did not start") }
        writer.startSession(atSourceTime: .zero)
        let videoPump = SavedSamplePump(input: videoIn, output: videoOut, label: "nowfrog.saved.mux.video")
        let audioPump = SavedSamplePump(input: audioIn, output: audioOut, label: "nowfrog.saved.mux.audio")
        async let videoDone: Bool = videoPump.run()
        async let audioDone: Bool = audioPump.run()
        let (videoOK, audioOK) = await (videoDone, audioDone)
        guard videoOK, audioOK else {
            writer.cancelWriting()
            throw writer.error ?? videoReader.error ?? audioReader.error ?? Failed(reason: "copying the samples failed")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed(reason: "the new file was not finished") }
    }
}

/// Feeds one writer input from one reader output on its own queue until the samples run out (true) or appending fails.
private final class SavedSamplePump: @unchecked Sendable {
    private let input: AVAssetWriterInput
    private let output: AVAssetReaderTrackOutput
    private let queue: DispatchQueue
    private var finished = false

    init(input: AVAssetWriterInput, output: AVAssetReaderTrackOutput, label: String) {
        self.input = input
        self.output = output
        queue = DispatchQueue(label: label)
    }

    func run() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while !finished && input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer() {
                        if !input.append(buffer) {
                            finished = true
                            input.markAsFinished()
                            c.resume(returning: false)
                        }
                    } else {
                        finished = true
                        input.markAsFinished()
                        c.resume(returning: true)
                    }
                }
            }
        }
    }
}

/// Loads a page off screen with its scripts (a page that is empty without them) and returns the HTML they built.
/// What comes back is only read by the archiver (reader extraction and the sanitised snapshot), never shown as is.
/// Navigations (redirects included) are checked like every other Saved request; a content rule list blocks the
/// page's own requests to address literals and local names.
struct SavedWebRenderer: SavedPageRendering {
    let resolver: SavedHostResolving

    func html(for url: URL) async throws -> String {
        try await SavedWebRenderer.render(url, resolver: resolver)
    }

    @MainActor static func render(_ url: URL, resolver: SavedHostResolving) async throws -> String {
        let loader = SavedPageLoader(resolver: resolver, host: url.host?.lowercased(), dataStore: .nonPersistent(),
                                     script: "return document.documentElement.outerHTML", settle: .seconds(2))
        return try await loader.load(url)
    }

    /// WebKit content rules (no alternation in their regular expressions: one rule per pattern).
    static let blockPrivateRules: String = {
        let prefixes = [#"^[a-z]+://[0-9]+\\.[0-9]+"#, #"^[a-z]+://[0-9]+[:/]"#, #"^[a-z]+://0[xX]"#, #"^[a-z]+://\\["#,
                        #"^[a-z]+://localhost[:/]"#, #"^[a-z]+://[^/:]*\\.local[:/]"#, #"^[a-z]+://[^/:]*\\.lan[:/]"#,
                        #"^[a-z]+://[^/:]*\\.home\\.arpa[:/]"#, #"^[a-z]+://[^/:]*\\.internal[:/]"#,
                        #"^[a-z]+://[^/:]*\\.localhost[:/]"#, #"^[a-z]+://[^/:.]+[:/]"#]
        let rules = prefixes.map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }
        return "[" + rules.joined(separator: ",") + "]"
    }()
}

/// A post page rendered off screen (in the site's signed-in web storage when Andrea signed in from Saved), its
/// photos and videos listed in page order: the largest of each `<img srcset>` (posters of videos left out), each
/// `<video>` address. Videos playing from `blob:` are counted, not listed: they cannot be downloaded.
struct SavedWebHarvester: SavedMediaHarvesting {
    let resolver: SavedHostResolving

    static let script = """
    const items = []; let blob = 0;
    const posters = new Set(Array.from(document.querySelectorAll('video')).map(v => v.poster).filter(Boolean));
    const best = (img) => {
      let url = img.currentSrc || img.src || ''; let width = 0;
      (img.getAttribute('srcset') || '').split(',').forEach(c => {
        const p = c.trim().split(/\\s+/); const w = parseInt((p[1] || '0').replace('w', ''), 10) || 0;
        if (p[0] && w > width) { width = w; url = p[0]; }
      });
      return url;
    };
    const scoped = document.querySelectorAll('main img, main video, article img, article video');
    const nodes = scoped.length ? scoped : document.querySelectorAll('img, video');
    nodes.forEach(el => {
      if (el.tagName === 'VIDEO') {
        const source = el.querySelector('source');
        const src = el.currentSrc || el.getAttribute('src') || (source ? source.src : '') || '';
        if (src.startsWith('blob:')) blob += 1; else if (src.startsWith('https:')) items.push({ kind: 'video', url: src });
      } else {
        const shown = Math.max(el.naturalWidth || 0, el.getBoundingClientRect().width || 0);
        if (shown < 300) return;
        const url = best(el);
        if (url.startsWith('https:') && !posters.has(url)) items.push({ kind: 'image', url: url });
      }
    });
    const login = !!document.querySelector('input[name="password"]');
    return JSON.stringify({ items: items, blob: blob, login: login });
    """

    private struct Answer: Decodable {
        struct Item: Decodable { let kind: String; let url: String }
        let items: [Item]
        let blob: Int
        let login: Bool
    }

    func harvest(_ url: URL, signedInTo site: SavedLoginSite?) async throws -> SavedHarvest {
        let json = try await Self.run(url, site: site, resolver: resolver)
        let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        let items = answer.items.compactMap { i -> SavedHarvest.Item? in
            guard let u = URL(string: i.url) else { return nil }
            return SavedHarvest.Item(kind: i.kind == "video" ? .video : .image, url: u)
        }
        return SavedHarvest(items: items, blobVideos: answer.blob, loginWall: answer.login)
    }

    @MainActor private static func run(_ url: URL, site: SavedLoginSite?, resolver: SavedHostResolving) async throws -> String {
        let store: WKWebsiteDataStore
        if let site { store = SavedLogins.store(for: site) } else { store = .nonPersistent() }
        let loader = SavedPageLoader(resolver: resolver, host: url.host?.lowercased(), dataStore: store, script: script, settle: .seconds(4))
        return try await loader.load(url)
    }
}

@MainActor
final class SavedPageLoader: NSObject, WKNavigationDelegate {
    private let resolver: SavedHostResolving
    private let host: String?
    private let dataStore: WKWebsiteDataStore
    private let script: String
    private let settle: Duration
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    struct Failed: LocalizedError {
        var errorDescription: String? { "The page did not load" }
    }

    init(resolver: SavedHostResolving, host: String?, dataStore: WKWebsiteDataStore, script: String, settle: Duration) {
        self.resolver = resolver
        self.host = host
        self.dataStore = dataStore
        self.script = script
        self.settle = settle
    }

    /// Loads `url`, waits for its scripts, runs `script` (a function body returning a string) in the page and
    /// returns that string.
    func load(_ url: URL) async throws -> String {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        let compiled: WKContentRuleList? = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "nowfrog.saved.private", encodedContentRuleList: SavedWebRenderer.blockPrivateRules)
        guard let compiled else { throw Failed() }
        config.userContentController.add(compiled)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        web.customUserAgent = SavedArchiver.browserAgent
        web.navigationDelegate = self
        webView = web
        defer {
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView = nil
            timeout?.cancel()
        }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            continuation = c
            web.load(URLRequest(url: url, timeoutInterval: 30))
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.capture()
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(with: result)
    }

    private func capture() async {
        guard continuation != nil, let web = webView else { return }
        do {
            let value = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            if let text = value as? String, !text.isEmpty { finish(.success(text)) } else { finish(.failure(Failed())) }
        } catch {
            finish(.failure(error))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if scheme == "about" || scheme == "blob" || scheme == "data" { return navigationAction.targetFrame?.isMainFrame == false ? .allow : .cancel }
        guard scheme == "http" || scheme == "https" else { return .cancel }
        if let host, url.host?.lowercased() == host { return .allow }
        return (try? await SavedNetworkGuard.check(url, resolver: resolver)) != nil ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let wait = settle
        Task { [weak self] in
            // a moment for the scripts that fill the page after the load event
            try? await Task.sleep(for: wait)
            await self?.capture()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}
