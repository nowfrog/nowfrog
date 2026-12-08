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

    /// Reads `{"halffrog": "https://…", …}`. Unknown keys are ignored.
    public static func decode(_ data: Data) throws -> ServiceEndpoints {
        let raw = try JSONDecoder().decode([String: String].self, from: data)
        var urls: [ServiceID: URL] = [:]
        for (key, value) in raw {
            if let id = ServiceID(rawValue: key), let url = URL(string: value) { urls[id] = url }
        }
        return ServiceEndpoints(urls: urls)
    }
}
