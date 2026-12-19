import Foundation
import XCTest
@testable import NowfrogCore

/// Claude's `games_log_session` and `games_delete_session` on the phone.
final class ClaudeCommandGamesTests: XCTestCase {
    private func log(_ id: UUID = UUID(), game: String = "g", minutes: String = "120", at: String = "2026-12-07T11:00:00Z",
                     command cid: String = UUID().uuidString) -> ClaudeCommand {
        command("games.logSession", #"{"sessionId":"\#(id)","gameId":"\#(game)","title":"Hades","minutes":\#(minutes),"at":"\#(at)"}"#, id: cid)
    }

    private func makeEnv() async throws -> CommandEnv {
        let env = try makeCommandEnv(self)
        _ = try await env.games.create(GameRecord.new(id: "g", title: "Hades", nowMs: 0, today: ""))
        return env
    }

    private func sessions(_ env: CommandEnv) async -> [ActivityEvent] { GameStats.newestFirst(await env.games.allActivity()).filter { $0.kind == .played } }

    func testLogsASessionOnAPastDay() async throws {
        let env = try await makeEnv()
        let id = UUID()
        await env.applied(log(id))
        let s = await sessions(env)
        XCTAssertEqual(s.map(\.id), [id])
        XCTAssertEqual(s[0].value, 120)
        XCTAssertEqual(s[0].itemId, "g")
        XCTAssertEqual(s[0].title, "Hades")
        XCTAssertEqual(wall(s[0].at), "2026-12-07 12:00")
    }

    func testAReplayNeverLogsTwice() async throws {
        let env = try await makeEnv()
        let c = log()
        await env.applied(c)
        let replay = await env.relaunchedApplier().apply([c])
        XCTAssertEqual(replay.applied, 0)
        // The ledger lost the id (a crash between the log and the ledger): the session id still protects.
        var lost = c
        lost.id = UUID().uuidString
        let r = await env.applied(lost)
        XCTAssertEqual(r.message, "already logged")
        let s = await sessions(env)
        XCTAssertEqual(s.count, 1)
    }

    func testBadArgumentsFailWithAReason() async throws {
        let env = try await makeEnv()
        let bad = [
            log(minutes: "0"), log(minutes: "1441"), log(minutes: "90.5"), log(minutes: #""90""#), log(at: "2026-12-07"), log(at: "yesterday"),
            log(at: "2026-12-11T11:00:00Z"), // tomorrow for the phone
            command("games.logSession", #"{"gameId":"g","minutes":5,"at":"2026-12-07T11:00:00Z"}"#),
            command("games.logSession", #"{"sessionId":"\#(UUID())","minutes":5,"at":"2026-12-07T11:00:00Z"}"#),
            command("games.deleteSession", "{}"), command("games.deleteSession", #"{"sessionId":"x"}"#),
        ]
        for c in bad {
            let r = await env.apply(c)
            XCTAssertEqual(r.status, .failed, "\(c.args)")
            XCTAssertTrue(r.message?.hasPrefix("Bad arguments") == true, r.message ?? "")
        }
        let s = await sessions(env)
        XCTAssertTrue(s.isEmpty)
    }

    func testAPhoneClockSlightlyBehindStillLogsNow() async throws {
        let env = try await makeEnv()
        await env.applied(log(at: "2026-12-10T09:02:00Z")) // the phone says 09:00:00Z
        let s = await sessions(env)
        XCTAssertEqual(s[0].at, env.clock.closure())
    }

    func testAGameTheServerJustGotIsFetchedFirst() async throws {
        let env = try await makeEnv()
        let games = env.games
        var stores = env.stores
        stores.gamesRefresh = { _ = try? await games.create(GameRecord.new(id: "new", title: "Celeste", nowMs: 0, today: "")) }
        let applier = ClaudeCommandApplier(ledgerDirectory: env.ledgerDirectory, stores: stores, calendar: env.cal, now: env.clock.closure)
        let r = await applier.apply([log(game: "new")]).results[0]
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let s = await sessions(env)
        XCTAssertEqual(s.map(\.title), ["Celeste"])
    }

    func testAMissingGameFailsClearly() async throws {
        let env = try await makeEnv()
        let r = await env.apply(log(game: "gone"))
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message?.contains("“Hades” is not in the Games library on this iPhone") == true, r.message ?? "")
    }

    func testDeletesExactlyTheSessionAsked() async throws {
        let env = try await makeEnv()
        let a = UUID(), b = UUID()
        await env.applied(log(a))
        await env.applied(log(b))
        await env.applied(command("games.deleteSession", #"{"sessionId":"\#(a.uuidString.lowercased())"}"#))
        let s = await sessions(env)
        XCTAssertEqual(s.map(\.id), [b])
        let again = await env.applied(command("games.deleteSession", #"{"sessionId":"\#(a)"}"#))
        XCTAssertEqual(again.message, "already deleted")
        let missing = await env.apply(command("games.deleteSession", #"{"sessionId":"\#(UUID())"}"#))
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(missing.message, "session not found")
    }
}
