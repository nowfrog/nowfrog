import Foundation
import AVFoundation
import NowfrogCore

/// Plays a video from Google Drive while it downloads. AVFoundation asks for byte ranges through a resource loader
/// (`nowfrog-drive://` URLs); each range is answered from the partial file on the phone where it is there, and fetched
/// from Drive (`alt=media` with a `Range` header and the current token) where it is not. Every byte fetched is also
/// written into the partial file (`VideoPartialFile`), so a video watched to the end ends up whole on the phone and
/// moves into the originals cache; a video watched in part keeps its bytes for next time. Nothing goes anywhere but
/// the phone.
///
/// The asset holds its loader delegate weakly: keep the stream as long as the player.
final class PhotoVideoStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "nowfrog-drive"

    let entry: PhotoEntry
    private let key: String
    private let partial: VideoPartialFile
    private let client: GoogleDriveClient
    private let cache: LRUDiskCache
    private let queue = DispatchQueue(label: "com.nowfrog.photos.video-loader")
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stopped = false
    /// The last error Drive gave (shown when the player fails because of it rather than the format).
    private var driveError: Error?

    init(entry: PhotoEntry, partsDirectory: URL, cache: LRUDiskCache, client: GoogleDriveClient) throws {
        self.entry = entry
        key = VideoFormat.cacheKey(id: entry.id, fileName: entry.fileName)
        partial = try VideoPartialFile(directory: partsDirectory, key: key, path: entry.path)
        self.cache = cache
        self.client = client
    }

    /// The asset to play (its bytes come through this stream).
    func makeAsset() -> AVURLAsset {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "video"
        c.path = "/" + key
        let asset = AVURLAsset(url: c.url!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// What Drive said last, if a range could not be fetched.
    var lastDriveError: Error? { lock.withLock { driveError } }

    /// Cancels every running range and saves what was fetched.
    func stop() {
        let running = lock.withLock { () -> [Task<Void, Never>] in
            stopped = true
            defer { tasks = [:] }
            return Array(tasks.values)
        }
        for t in running { t.cancel() }
        partial.close()
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let box = RequestBox(loadingRequest)
        let id = ObjectIdentifier(loadingRequest)
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return false }
        tasks[id] = Task.detached(priority: .userInitiated) { [self] in
            await serve(box)
            _ = lock.withLock { tasks.removeValue(forKey: id) }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let t = lock.withLock { tasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
        t?.cancel()
    }

    // MARK: Serving a request

    private func fillInfo(_ info: AVAssetResourceLoadingContentInformationRequest, total: Int) {
        info.contentType = VideoFormat.typeIdentifier(fileName: entry.fileName)
        info.contentLength = Int64(total)
        info.isByteRangeAccessSupported = true
    }

    private func serve(_ box: RequestBox) async {
        let req = box.request
        do {
            if partial.total == nil, req.dataRequest == nil {
                // Only the type and length are asked: two bytes tell the length.
                _ = try await fetch(from: 0, to: 2, respond: nil)
            }
            var infoDone = req.contentInformationRequest == nil
            if let total = partial.total, let info = req.contentInformationRequest {
                fillInfo(info, total: total)
                infoDone = true
            }
            if let dr = req.dataRequest {
                var offset = Int(dr.currentOffset)
                let wanted = dr.requestsAllDataToEndOfResource ? nil : Int(dr.requestedOffset) + dr.requestedLength
                while true {
                    try Task.checkCancellation()
                    guard let total = partial.total else {
                        // The length is not known yet: Drive's answer to this range tells it (and the type and length
                        // are filled in before the first bytes are handed over).
                        if let wanted, offset >= wanted {
                            _ = try await fetch(from: 0, to: 2, respond: nil)
                        } else {
                            offset += try await fetch(from: offset, to: wanted, respond: { dr.respond(with: $0) }, onTotal: { total in
                                if !infoDone, let info = req.contentInformationRequest {
                                    self.fillInfo(info, total: total)
                                    infoDone = true
                                }
                            })
                        }
                        if partial.total == nil { throw GoogleDriveError.http(0) }
                        continue
                    }
                    if !infoDone, let info = req.contentInformationRequest {
                        fillInfo(info, total: total)
                        infoDone = true
                    }
                    let end = min(total, wanted ?? total)
                    if offset >= end { break }
                    let have = partial.available(from: offset)
                    if have > 0 {
                        let n = min(have, end - offset, 1 << 20)
                        dr.respond(with: try partial.read(offset: offset, length: n))
                        offset += n
                        continue
                    }
                    let gapEnd = min(end, partial.nextStart(after: offset) ?? end)
                    let got = try await fetch(from: offset, to: gapEnd, respond: { dr.respond(with: $0) })
                    if got == 0 { throw GoogleDriveError.http(416) }
                    offset += got
                }
            }
            req.finishLoading()
            finished()
        } catch is CancellationError {
            partial.save()
        } catch {
            if Task.isCancelled {
                partial.save()
                return
            }
            lock.withLock { driveError = error }
            partial.save()
            req.finishLoading(with: error)
        }
    }

    /// A range ended: the notes are saved and a whole video moves into the originals cache.
    private func finished() {
        partial.save()
        if partial.isComplete { _ = try? partial.promote(into: cache, key: key) }
    }

    /// Fetches `from..<to` (to the end when `to` is nil) from Drive, writes it into the partial file and hands it to
    /// `respond` as it arrives. Returns the bytes fetched. A 401 refreshes the token once, a 404 looks the file up
    /// again once.
    private func fetch(from: Int, to: Int?, respond: ((Data) -> Void)?, onTotal: ((Int) -> Void)? = nil) async throws -> Int {
        var refreshed = false, reresolved = false
        while true {
            try Task.checkCancellation()
            let (url, headers) = try await client.mediaRequest(path: entry.path)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.setValue(to.map { HTTPContentRange.requestValue(from..<$0) } ?? "bytes=\(from)-", forHTTPHeaderField: "Range")
            var skip = 0
            var offset = from
            var status = 0
            let (events, cancel) = PhotoVideoChunks.shared.events(for: req)
            // Leaving early (the range is in, an error) stops the download at once.
            defer { cancel() }
            for try await event in events {
                switch event {
                case .response(let r):
                    status = r.statusCode
                    if status == 206 {
                        let cr = HTTPContentRange.parse(r.value(forHTTPHeaderField: "Content-Range"))
                        guard cr?.range?.lowerBound == from else { throw GoogleDriveError.http(206) }
                        if let total = cr?.total {
                            partial.setTotal(total)
                            onTotal?(total)
                        }
                    } else if status == 200 {
                        // The whole file came back (the range was ignored): skip to where the request starts.
                        if r.expectedContentLength > 0 {
                            partial.setTotal(Int(r.expectedContentLength))
                            onTotal?(Int(r.expectedContentLength))
                        }
                        skip = from
                    } else if status == 416, let total = HTTPContentRange.parse(r.value(forHTTPHeaderField: "Content-Range"))?.total {
                        partial.setTotal(total)
                        return 0
                    }
                case .data(var d):
                    guard status == 200 || status == 206 else { break }
                    if skip > 0 {
                        let n = min(skip, d.count)
                        skip -= n
                        d = d.dropFirst(n)
                        if d.isEmpty { continue }
                        d = Data(d)
                    }
                    if let to, offset + d.count > to { d = d.prefix(to - offset) }
                    try partial.write(d, at: offset)
                    respond?(d)
                    offset += d.count
                    if let to, offset >= to { return offset - from }
                }
            }
            try Task.checkCancellation()
            switch status {
            case 200, 206:
                if let to, offset < to, let total = partial.total, offset < min(to, total) {
                    throw GoogleDriveError.http(status)
                }
                return offset - from
            case 401 where !refreshed:
                refreshed = true
                _ = try await client.authorizationHeaders(forceRefresh: true)
            case 404 where !reresolved:
                reresolved = true
                await client.invalidate(path: entry.path)
            case 401:
                throw GoogleDriveError.notConnected
            case 404:
                throw GoogleDriveError.notFound(entry.path)
            default:
                throw GoogleDriveError.http(status)
            }
        }
    }
}

/// A loading request handed to a task (AVFoundation's requests may be answered from any thread).
private struct RequestBox: @unchecked Sendable {
    let request: AVAssetResourceLoadingRequest
    init(_ r: AVAssetResourceLoadingRequest) { request = r }
}

/// One URLSession for every video range: its data arrives in chunks as an async sequence (not byte by byte).
final class PhotoVideoChunks: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case response(HTTPURLResponse)
        case data(Data)
    }

    static let shared = PhotoVideoChunks()

    private let lock = NSLock()
    private var streams: [Int: AsyncThrowingStream<Event, Error>.Continuation] = [:]
    /// Tasks whose response was passed on.
    private var answered: Set<Int> = []
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 60
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    /// The response and data of `request` as they arrive, and a way to stop it.
    func events(for request: URLRequest) -> (AsyncThrowingStream<Event, Error>, cancel: @Sendable () -> Void) {
        let task = lock.withLock { session.dataTask(with: request) }
        let stream = AsyncThrowingStream<Event, Error>(bufferingPolicy: .unbounded) { cont in
            lock.withLock { streams[task.taskIdentifier] = cont }
            cont.onTermination = { _ in task.cancel() }
        }
        task.resume()
        return (stream, { task.cancel() })
    }

    private func stream(_ task: URLSessionTask) -> AsyncThrowingStream<Event, Error>.Continuation? {
        lock.withLock { streams[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        answer(dataTask, response)
        completionHandler(.allow)
    }

    private func answer(_ task: URLSessionTask, _ response: URLResponse?) {
        guard let r = response as? HTTPURLResponse,
              lock.withLock({ answered.insert(task.taskIdentifier).inserted }) else { return }
        stream(task)?.yield(.response(r))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        answer(dataTask, dataTask.response)
        stream(dataTask)?.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        answer(task, task.response)
        let cont = lock.withLock { () -> AsyncThrowingStream<Event, Error>.Continuation? in
            answered.remove(task.taskIdentifier)
            return streams.removeValue(forKey: task.taskIdentifier)
        }
        if let error, (error as? URLError)?.code != .cancelled {
            cont?.finish(throwing: error)
        } else {
            cont?.finish()
        }
    }
}
