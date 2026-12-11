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

/// Puts the H.264 video and the AAC sound into one MP4 without re-encoding.
struct SavedAVMuxer: SavedMuxing {
    struct Failed: LocalizedError {
        var errorDescription: String? { "The video and its sound could not be joined" }
    }

    func mux(video: URL, audio: URL, into output: URL) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let v = try await videoAsset.loadTracks(withMediaType: .video).first else { throw Failed() }
        let duration = try await videoAsset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        guard let vTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failed() }
        try vTrack.insertTimeRange(range, of: v, at: .zero)
        vTrack.preferredTransform = try await v.load(.preferredTransform)
        if let a = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let aTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioAsset.load(.duration)
            try aTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(duration, audioDuration)), of: a, at: .zero)
        }
        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw Failed() }
        do {
            try await export.export(to: output, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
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
        let loader = SavedPageLoader(resolver: resolver, host: url.host?.lowercased())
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

@MainActor
private final class SavedPageLoader: NSObject, WKNavigationDelegate {
    private let resolver: SavedHostResolving
    private let host: String?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    struct Failed: LocalizedError {
        var errorDescription: String? { "The page did not load" }
    }

    init(resolver: SavedHostResolving, host: String?) {
        self.resolver = resolver
        self.host = host
    }

    func load(_ url: URL) async throws -> String {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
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
            let value = try await web.callAsyncJavaScript("return document.documentElement.outerHTML", arguments: [:], in: nil, contentWorld: .page)
            if let html = value as? String, !html.isEmpty { finish(.success(html)) } else { finish(.failure(Failed())) }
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
        Task { [weak self] in
            // a moment for the scripts that fill the page after the load event
            try? await Task.sleep(for: .seconds(2))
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
