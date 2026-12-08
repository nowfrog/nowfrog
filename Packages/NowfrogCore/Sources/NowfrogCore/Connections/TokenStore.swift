import Foundation

/// Where login tokens live. The app uses the Keychain.
public protocol CredentialStore: Sendable {
    func token(for service: ServiceID) async -> String?
    func setToken(_ token: String?, for service: ServiceID) async
}

public actor InMemoryCredentialStore: CredentialStore {
    private var tokens: [ServiceID: String] = [:]

    public init() {}

    public func token(for service: ServiceID) -> String? { tokens[service] }

    public func setToken(_ token: String?, for service: ServiceID) {
        tokens[service] = token
    }
}
