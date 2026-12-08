import Foundation

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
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
