import Foundation

public enum ConnectionHealth: Sendable {
    /// green
    case good
    /// orange: working on it or waiting for the network
    case busy
    /// grey: never used
    case idle
    /// red: needs the user
    case bad
}

extension ConnectionStatus {
    /// The line shown under each service in Settings › Connections.
    public func summary(now: Date) -> String {
        switch state {
        case .neverSynced: return "Not connected"
        case .synced:
            let line = lastSync.map { "Synced · \(Self.ago($0, now: now))" } ?? "Synced"
            return warning.map { "\(line) · \($0)" } ?? line
        case .pending(let n): return "\(n) pending"
        case .loginExpired: return "Login expired · tap to fix"
        case .offline: return lastSync.map { "Offline · last sync \(Self.ago($0, now: now))" } ?? "Offline"
        case .error(let message): return "Error: \(message)"
        }
    }

    public var health: ConnectionHealth {
        switch state {
        case .synced: return .good
        case .pending, .offline: return .busy
        case .neverSynced: return .idle
        case .loginExpired, .error: return .bad
        }
    }

    static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86_400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86_400)) d ago"
    }
}
