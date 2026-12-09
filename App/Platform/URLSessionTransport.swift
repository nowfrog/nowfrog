import Foundation
import NowfrogCore

/// The real network. Maps "no network" failures to `APIError.offline` so sync can wait instead of erroring.
/// A request with `maxBytes` (untrusted servers: feeds) is streamed and cancelled as soon as it passes the limit.
struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var r = URLRequest(url: request.url)
        r.httpMethod = request.method
        r.httpBody = request.body
        r.timeoutInterval = 30
        for (name, value) in request.headers { r.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response): (Data, URLResponse)
            if let max = request.maxBytes {
                (data, response) = try await Self.capped(r, max: max, session: session)
            } else {
                (data, response) = try await session.data(for: r)
            }
            guard let http = response as? HTTPURLResponse else { throw APIError.decoding("not an HTTP response") }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String { headers[key] = "\(value)" }
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                throw APIError.offline
            case .cancelled:
                // The caller went away (a pull-to-refresh or a screen closed): not an answer from the server.
                throw CancellationError()
            default:
                throw APIError.decoding(error.localizedDescription)
            }
        }
    }

    /// Refuses an announced length over `max`, otherwise counts bytes as they arrive and cancels past `max`.
    private static func capped(_ request: URLRequest, max: Int, session: URLSession) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        do {
            try ByteLimit.checkAnnounced(response.expectedContentLength, max: max)
            var limit = ByteLimit(max: max)
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            var chunk = [UInt8]()
            chunk.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 64 * 1024 {
                    try limit.add(chunk.count)
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            try limit.add(chunk.count)
            data.append(contentsOf: chunk)
            return (data, response)
        } catch {
            bytes.task.cancel()
            throw error
        }
    }
}
