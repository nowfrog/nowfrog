import Foundation
import Observation
import NowfrogCore

/// Upload progress per item key, shown on the tiles and in the upload bar.
@MainActor @Observable
final class SmileUploadProgress {
    private(set) var fractions: [String: Double] = [:]

    func set(_ key: String, _ fraction: Double?) {
        if let fraction { fractions[key] = min(1, max(0, fraction)) } else { fractions[key] = nil }
    }
}

/// Streams a staged file to `POST /api/upload` (raw body) with URLSession, reporting progress. Large videos never
/// sit in memory, and the request may take as long as it needs (the shared transport stops at 30 s).
struct URLSessionSmileUploader: SmileUploading {
    let progress: SmileUploadProgress

    func upload(file: URL, name: String, folder: SmileFolder, mime: String, base: URL, token: String) async throws -> SmileUploadResult {
        let spec = try SmileAIAPI.uploadRequest(base: base, token: token, name: name, folder: folder, mime: mime)
        var request = URLRequest(url: spec.url)
        request.httpMethod = spec.method
        request.timeoutInterval = 600
        for (k, v) in spec.headers { request.setValue(v, forHTTPHeaderField: k) }
        let key = SmileMedia.key(folder, name)
        let delegate = SmileUploadDelegate.make(key: key, progress: progress)
        defer { Task { @MainActor in progress.set(key, nil) } }
        do {
            let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file, delegate: delegate)
            guard let http = response as? HTTPURLResponse else { throw APIError.decoding("not an HTTP response") }
            return try SmileAIAPI.parseUpload(HTTPResponse(status: http.statusCode, body: data))
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                throw APIError.offline
            default:
                throw APIError.decoding(error.localizedDescription)
            }
        }
    }
}

/// URLSession calls this on its own queue: everything here is nonisolated and hops to the main actor.
final class SmileUploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let key: String
    let progress: SmileUploadProgress

    private init(key: String, progress: SmileUploadProgress) {
        self.key = key
        self.progress = progress
    }

    nonisolated static func make(key: String, progress: SmileUploadProgress) -> SmileUploadDelegate {
        SmileUploadDelegate(key: key, progress: progress)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                                totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        let key = self.key
        let progress = self.progress
        Task { @MainActor in progress.set(key, fraction) }
    }
}
