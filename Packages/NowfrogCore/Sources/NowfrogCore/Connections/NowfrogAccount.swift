import Foundation

/// Login to the nowfrog Worker (worker/src/index.ts, POST /auth/login).
public enum NowfrogAccount {
    public struct Session: Codable, Equatable, Sendable {
        public let token: String
        public let expiresAt: String
    }

    private struct Body: Encodable { let password: String }

    public static func login(api: APIClient, password: String) async throws -> Session {
        try await api.send("POST", "auth/login", body: Body(password: password))
    }
}
