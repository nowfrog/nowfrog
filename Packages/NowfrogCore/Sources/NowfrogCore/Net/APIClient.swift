import Foundation

/// A small JSON client bound to one service's base URL and authentication.
public struct APIClient: Sendable {
    public let baseURL: URL
    public let auth: AuthScheme
    public let transport: HTTPTransport

    public init(baseURL: URL, auth: AuthScheme, transport: HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.transport = transport
    }

    public func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        try decode(try await raw("GET", path, query: query, body: nil, headers: [:]))
    }

    public func send<B: Encodable, T: Decodable>(_ method: String, _ path: String, body: B) async throws -> T {
        let data = try JSONFileStore.makeEncoder().encodeCompact(body)
        return try decode(try await raw(method, path, body: data, headers: ["Content-Type": "application/json"]))
    }

    /// Sends a request and maps HTTP errors; the body is returned as is on 2xx.
    /// `path` is appended to the base URL verbatim, so encode its segments first if needed.
    public func raw(_ method: String, _ path: String, query: [String: String] = [:], body: Data?,
                    headers: [String: String]) async throws -> HTTPResponse {
        var request = HTTPRequest(method: method, url: try url(path, query: query), headers: headers, body: body)
        switch auth {
        case .none: break
        case .bearer(let token): request.headers["Authorization"] = "Bearer \(token)"
        case .cookie(let name, let value): request.headers["Cookie"] = "\(name)=\(value)"
        case .header(let name, let value): request.headers[name] = value
        }
        if request.headers["Accept"] == nil { request.headers["Accept"] = "application/json" }
        let response = try await transport.send(request)
        switch response.status {
        case 200..<300: return response
        case 401, 403: throw APIError.unauthorized
        case 400, 404, 409, 410, 422: throw APIError.rejected(status: response.status, message: Self.message(response.body))
        case 500...: throw APIError.server(status: response.status)
        default: throw APIError.rejected(status: response.status, message: Self.message(response.body))
        }
    }

    func url(_ path: String, query: [String: String]) throws -> URL {
        var base = baseURL.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard var components = URLComponents(string: base + trimmed) else { throw APIError.decoding("bad path \(path)") }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw APIError.decoding("bad path \(path)") }
        return url
    }

    func decode<T: Decodable>(_ response: HTTPResponse) throws -> T {
        do {
            return try JSONFileStore.makeDecoder().decode(T.self, from: response.body)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    /// `{"error": "..."}`, `{"message": "..."}` or `{"errore": "..."}` when the body is JSON, otherwise the text itself.
    static func message(_ body: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let e = obj["error"] as? String { return e }
            if let m = obj["message"] as? String { return m }
            // FrogShop answers in Italian: {"errore": "..."}
            if let e = obj["errore"] as? String { return e }
        }
        return String(decoding: body.prefix(300), as: UTF8.self)
    }
}

extension JSONEncoder {
    /// Encodes without pretty printing (request bodies).
    func encodeCompact<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return try e.encode(value)
    }
}
