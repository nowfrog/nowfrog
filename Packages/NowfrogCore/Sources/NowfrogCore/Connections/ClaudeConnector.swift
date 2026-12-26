import Foundation

/// The Claude connector on the nowfrog Worker (`/mcp`, OAuth with the nowfrog password) and the Settings → Claude
/// screen's routes (`/connector/*`, behind the app's own token): which phone sections Claude may read, the
/// "Allow Siri & Claude to read amounts" switch, authorized clients (revocable), the tool-call log, and the service
/// logins the app shares so the Worker can reach TVfrog, BookFrog… for Claude.
public enum ClaudeConnector {
    public struct Sections: Codable, Equatable, Sendable {
        public var voiceMemos: Bool
        public var wardrobe: Bool
        public var finance: Bool
        /// Notes (never the locked ones). Absent from an older Worker's answer: off.
        public var notes: Bool
        /// Photos (search, see thumbnails, titles, favorites, albums, people names). Absent from an older Worker: off.
        public var photos: Bool
        /// Music (liked songs, playlists, artists, albums, downloads). On by default; absent from an older Worker: on.
        public var music: Bool
        /// Life › Inventory (objects, places, prices). Absent from an older Worker's answer: off.
        public var inventory: Bool

        public init(voiceMemos: Bool = false, wardrobe: Bool = false, finance: Bool = false, notes: Bool = false,
                    photos: Bool = false, music: Bool = true, inventory: Bool = false) {
            self.voiceMemos = voiceMemos
            self.wardrobe = wardrobe
            self.finance = finance
            self.notes = notes
            self.photos = photos
            self.music = music
            self.inventory = inventory
        }

        private enum CodingKeys: String, CodingKey { case voiceMemos, wardrobe, finance, notes, photos, music, inventory }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            voiceMemos = try c.decodeIfPresent(Bool.self, forKey: .voiceMemos) ?? false
            wardrobe = try c.decodeIfPresent(Bool.self, forKey: .wardrobe) ?? false
            finance = try c.decodeIfPresent(Bool.self, forKey: .finance) ?? false
            notes = try c.decodeIfPresent(Bool.self, forKey: .notes) ?? false
            photos = try c.decodeIfPresent(Bool.self, forKey: .photos) ?? false
            music = try c.decodeIfPresent(Bool.self, forKey: .music) ?? true
            inventory = try c.decodeIfPresent(Bool.self, forKey: .inventory) ?? false
        }
    }

    public struct Settings: Codable, Equatable, Sendable {
        public var sections: Sections
        /// "Allow Siri & Claude to read amounts" (Finance). Off by default: counts and categories only.
        public var financeAmounts: Bool
        public var updatedAt: String?

        public init(sections: Sections = Sections(), financeAmounts: Bool = false, updatedAt: String? = nil) {
            self.sections = sections
            self.financeAmounts = financeAmounts
            self.updatedAt = updatedAt
        }
    }

    public struct Grant: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let clientName: String
        public let createdAt: String
        public let lastUsedAt: String
    }

    public struct AuditEntry: Codable, Equatable, Sendable, Identifiable {
        public let at: String
        public let grantId: String
        public let client: String
        public let tool: String
        /// read, write, pending (prepared, waiting for confirmation), confirm.
        public let kind: String
        public let args: String
        public let ok: Bool
        public let error: String?
        public let ms: Int
        public var id: String { "\(at)|\(tool)|\(grantId)" }
    }

    public struct SharedService: Codable, Equatable, Sendable {
        public let url: String
        public let token: String

        public init(url: String, token: String) {
            self.url = url
            self.token = token
        }
    }

    /// Services whose login the Worker may use for Claude. Never the nowfrog token itself.
    public static let shareable: [ServiceID] = [.tvfrog, .nowmovies, .bookfrog, .bufferbuddy, .frogshop, .exploreit, .smileai, .halffrog]

    /// The address to paste in Claude → Settings → Connectors → Add custom connector.
    public static func connectorURL(base: URL) -> URL {
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        return URL(string: s + "mcp")!
    }

    /// `{serviceId: {url, token}}` for the logged-in https services.
    public static func sharePayload(urls: [ServiceID: URL], tokens: [ServiceID: String]) -> [String: SharedService] {
        var out: [String: SharedService] = [:]
        for id in shareable {
            guard let url = urls[id], url.scheme?.lowercased() == "https", let token = tokens[id], !token.isEmpty else { continue }
            out[id.rawValue] = SharedService(url: url.absoluteString, token: token)
        }
        return out
    }

    /// A service's row in Settings › Claude.
    public enum ShareRowState: Equatable, Sendable {
        /// No login on this iPhone (NowMovies' lists are public: it may never have needed one).
        case notLoggedIn
        /// This iPhone holds a login the Worker does not have yet.
        case notShared
        case shared

        public var caption: String? {
            switch self {
            case .notLoggedIn: return "Not logged in on this iPhone"
            case .notShared: return "Logged in — tap Share connections"
            case .shared: return nil
            }
        }

        public var canLogIn: Bool { self == .notLoggedIn }
    }

    public struct ShareRow: Equatable, Sendable {
        public let id: ServiceID
        public let state: ShareRowState
    }

    /// `payload`: what "Share connections" would send now (`sharePayload`); `shared`: what the Worker holds.
    /// The Worker's copy wins: it keeps working even if this iPhone lost its token.
    public static func shareRows(payload: [String: SharedService], shared: [String: Bool]) -> [ShareRow] {
        shareable.map { id in
            let state: ShareRowState = shared[id.rawValue] == true ? .shared : (payload[id.rawValue] != nil ? .notShared : .notLoggedIn)
            return ShareRow(id: id, state: state)
        }
    }

    /// Some login is on the phone but not with Claude yet: "Share connections" is worth pressing.
    public static func needsShare(_ rows: [ShareRow]) -> Bool {
        rows.contains { $0.state == .notShared }
    }
}

/// Client for `/connector/*` on the nowfrog Worker.
public struct ClaudeConnectorAPI: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func settings() async throws -> ClaudeConnector.Settings {
        try await api.get("connector/settings")
    }

    public func save(_ settings: ClaudeConnector.Settings) async throws -> ClaudeConnector.Settings {
        struct Body: Encodable { let sections: ClaudeConnector.Sections; let financeAmounts: Bool }
        return try await api.send("PUT", "connector/settings", body: Body(sections: settings.sections, financeAmounts: settings.financeAmounts))
    }

    public func grants() async throws -> [ClaudeConnector.Grant] {
        struct Answer: Decodable { let grants: [ClaudeConnector.Grant] }
        let a: Answer = try await api.get("connector/grants")
        return a.grants
    }

    public func revoke(_ id: String) async throws {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
        _ = try await api.raw("DELETE", "connector/grants/" + safe, body: nil, headers: [:])
    }

    public func revokeAll() async throws {
        _ = try await api.raw("DELETE", "connector/grants", body: nil, headers: [:])
    }

    public func audit(days: Int = 7, limit: Int = 200) async throws -> [ClaudeConnector.AuditEntry] {
        struct Answer: Decodable { let entries: [ClaudeConnector.AuditEntry] }
        let a: Answer = try await api.get("connector/audit", query: ["days": String(days), "limit": String(limit)])
        return a.entries
    }

    /// Replaces the logins the Worker holds for Claude; returns which services are now reachable.
    public func share(_ services: [String: ClaudeConnector.SharedService]) async throws -> [String: Bool] {
        struct Body: Encodable { let services: [String: ClaudeConnector.SharedService] }
        struct Answer: Decodable { let services: [String: Bool] }
        let a: Answer = try await api.send("PUT", "connector/connections", body: Body(services: services))
        return a.services
    }

    public func sharedServices() async throws -> [String: Bool] {
        struct Answer: Decodable { let services: [String: Bool] }
        let a: Answer = try await api.get("connector/connections")
        return a.services
    }

    public func forgetShared() async throws {
        _ = try await api.raw("DELETE", "connector/connections", body: nil, headers: [:])
    }
}
