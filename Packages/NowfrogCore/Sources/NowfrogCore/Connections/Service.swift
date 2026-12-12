import Foundation

public enum ServiceID: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable {
    case halffrog, tvfrog, nowmovies, bookfrog, frogshop, exploreit, smileai, bufferbuddy, nowfrog
}

public enum Platform: String, Codable, Sendable {
    case cloudflare, bluehost
}

public struct ServiceDescriptor: Sendable, Equatable {
    public let id: ServiceID
    public let name: String
    public let platform: Platform
}

public enum ServiceCatalog {
    public static let all: [ServiceDescriptor] = [
        .init(id: .halffrog, name: "HalfFrog", platform: .cloudflare),
        .init(id: .tvfrog, name: "TVfrog", platform: .bluehost),
        .init(id: .nowmovies, name: "NowMovies", platform: .bluehost),
        .init(id: .bookfrog, name: "BookFrog", platform: .bluehost),
        .init(id: .frogshop, name: "FrogShop", platform: .cloudflare),
        .init(id: .exploreit, name: "ExploreIT", platform: .cloudflare),
        .init(id: .smileai, name: "SmileAI", platform: .cloudflare),
        .init(id: .bufferbuddy, name: "BufferBuddy", platform: .cloudflare),
        .init(id: .nowfrog, name: "nowfrog", platform: .cloudflare),
    ]

    public static func descriptor(_ id: ServiceID) -> ServiceDescriptor {
        all.first { $0.id == id }!
    }
}

/// Base URLs of the services. They are not in the source (the repo may become public):
/// the app bundles a `services.json` generated at build time, see `ServiceEndpoints.load`.
public struct ServiceEndpoints: Codable, Sendable, Equatable {
    public var urls: [ServiceID: URL]

    public init(urls: [ServiceID: URL]) {
        self.urls = urls
    }

    public func url(_ id: ServiceID) -> URL? { urls[id] }

    /// Reads `{"halffrog": "https://…", …}`. Unknown keys (and values that are not strings, such as a nested
    /// `"google": {…}` block) are ignored.
    public static func decode(_ data: Data) throws -> ServiceEndpoints {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "services.json is not an object"))
        }
        var urls: [ServiceID: URL] = [:]
        for (key, value) in raw {
            if let id = ServiceID(rawValue: key), let s = value as? String, let url = URL(string: s) { urls[id] = url }
        }
        return ServiceEndpoints(urls: urls)
    }

    /// The Google OAuth iOS client id for Photos originals: `"google.iosClientId": "…"` or `"google": {"iosClientId": "…"}`.
    public static func googleClientID(_ data: Data) -> String? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let value = raw["google.iosClientId"] as? String ?? (raw["google"] as? [String: Any])?["iosClientId"] as? String
        guard let t = value?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
