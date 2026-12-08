import Foundation

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// Refuse the response once its body passes this many bytes (announced or streamed). nil = no limit.
    /// For untrusted servers (feeds); the transport enforces it while receiving.
    public var maxBytes: Int?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil, maxBytes: Int? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.maxBytes = maxBytes
    }
}

public enum HTTPLimitError: Error, Equatable, LocalizedError {
    case tooLarge(limit: Int)

    public var errorDescription: String? {
        switch self {
        case .tooLarge(let limit): return "Too large (over \(limit / 1_000_000) MB)"
        }
    }
}

/// Counts a body's bytes against `HTTPRequest.maxBytes`.
public struct ByteLimit: Sendable {
    public let max: Int
    public private(set) var count = 0

    public init(max: Int) {
        self.max = max
    }

    /// Throws when the announced length (Content-Length; nil or -1 = unknown) is over the limit.
    public static func checkAnnounced(_ length: Int64?, max: Int) throws {
        if let length, length > Int64(max) { throw HTTPLimitError.tooLarge(limit: max) }
    }

    public mutating func add(_ n: Int) throws {
        count += n
        if count > max { throw HTTPLimitError.tooLarge(limit: max) }
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Sends HTTP requests. The app uses URLSession; tests use a mock.
/// Implementations throw `APIError.offline` when the network is unreachable.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public enum AuthScheme: Sendable, Equatable {
    case none
    case bearer(String)
    case cookie(name: String, value: String)
    case header(name: String, value: String)
}

public enum APIError: Error, Equatable, Sendable {
    case offline
    case unauthorized
    /// The server refused this request for good (400, 404, 409, 422): retrying will not help.
    case rejected(status: Int, message: String)
    case server(status: Int)
    case decoding(String)
}

public enum PathEncoding {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Percent-encodes each "/"-separated segment (RFC 3986 unreserved characters stay as they are).
    public static func encodeSegments(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? String($0) }
            .joined(separator: "/")
    }

    public static func decodeSegments(_ path: String) -> String {
        path.removingPercentEncoding ?? path
    }
}
