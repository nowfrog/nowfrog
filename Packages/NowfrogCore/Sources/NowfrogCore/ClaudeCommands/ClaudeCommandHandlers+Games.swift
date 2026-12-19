import Foundation

// Games: play sessions, the only part of the section that lives on the phone (the library itself is HalfFrog's).

private struct GameSessionArgs: Decodable {
    /// The id the logged session gets.
    let sessionId: UUID
    let gameId: String
    let title: String?
    let minutes: Int
    let at: CommandInstant
}

private struct GameSessionIdArgs: Decodable {
    let sessionId: UUID
}

extension ClaudeCommandHandlers {
    /// How far ahead of the phone's clock the Worker's "now" may be.
    private static let clockTolerance: TimeInterval = 600

    static func games(_ store: GamesStore, refresh: (@Sendable () async -> Void)?) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["games.logSession"] = { args, ctx in
            let a = try ctx.decode(GameSessionArgs.self, args)
            guard (1...1440).contains(a.minutes) else { throw ClaudeCommandError.badArgument("minutes is 1 to 1440") }
            guard a.at.date.timeIntervalSince(ctx.now) <= clockTolerance else {
                throw ClaudeCommandError.badArgument("\"at\" is in the future")
            }
            await store.load()
            // Added on the server a moment ago (games_add, the web) and not synced here yet.
            if await store.game(a.gameId) == nil { await refresh?() }
            guard await store.game(a.gameId) != nil else {
                let name = a.title?.commandText.map { "“\($0)”" } ?? "That game"
                throw ClaudeCommandError.failed("\(name) is not in the Games library on this iPhone, also after syncing HalfFrog. Nothing was logged.")
            }
            let logged = try await store.logSession(gameId: a.gameId, minutes: a.minutes, at: min(a.at.date, ctx.now), id: a.sessionId)
            return logged ? nil : "already logged"
        }
        h["games.deleteSession"] = { args, ctx in
            let a = try ctx.decode(GameSessionIdArgs.self, args)
            do {
                return try await store.removeSession(a.sessionId) ? nil : "already deleted"
            } catch GamesStoreError.sessionNotFound {
                throw ClaudeCommandError.missing("session")
            }
        }
        return h
    }
}
