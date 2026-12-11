import Foundation
import XCTest
@testable import NowfrogCore

/// The inbox rules: order, ledger (idempotency), rejection of unknown and Journal/Diary types, the ack.
final class ClaudeCommandApplierTests: XCTestCase {
    /// worker/src/commands.ts COMMAND_TYPES.
    static let contractTypes = [
        "reminders.list_create", "reminders.list_update", "reminders.list_delete",
        "reminders.create", "reminders.update", "reminders.complete", "reminders.delete",
        "calendar.calendar_create", "calendar.calendar_update", "calendar.calendar_delete",
        "calendar.create", "calendar.update", "calendar.delete",
        "counters.create", "counters.update", "counters.add", "counters.set", "counters.archive", "counters.delete",
        "subscriptions.create", "subscriptions.update", "subscriptions.delete",
        "finance.account_create", "finance.account_update", "finance.account_delete",
        "finance.transaction_create", "finance.transaction_update", "finance.transaction_delete",
        "finance.transfer", "finance.budget_set",
        "notes.update", "notes.move", "notes.pin", "notes.delete", "notes.folder_create", "notes.folder_rename", "notes.folder_delete",
        "voiceMemos.rename", "voiceMemos.move", "voiceMemos.favorite", "voiceMemos.delete",
        "voiceMemos.folder_create", "voiceMemos.folder_rename", "voiceMemos.folder_delete",
        "wardrobe.item_create", "wardrobe.item_update", "wardrobe.item_delete", "wardrobe.item_favorite", "wardrobe.item_archive",
        "wardrobe.laundry", "wardrobe.wear", "wardrobe.wear_delete", "wardrobe.look_create", "wardrobe.look_favorite", "wardrobe.look_delete",
        "rss.set_read", "rss.mark_all_read", "rss.star", "rss.unsubscribe", "rss.feed_update",
        "rss.folder_create", "rss.folder_rename", "rss.folder_delete",
    ]

    func testEveryContractTypeHasAHandler() async throws {
        let env = try makeCommandEnv(self)
        let supported = await env.applier.supportedTypes()
        XCTAssertEqual(supported, Self.contractTypes.sorted())
    }

    func testWithoutAStoreItsTypesAreUnknown() async throws {
        let env = try makeCommandEnv(self)
        let bare = ClaudeCommandApplier(ledgerDirectory: env.ledgerDirectory, stores: ClaudeCommandStores(counters: env.counters),
                                        calendar: env.cal, now: env.clock.closure)
        let supported = await bare.supportedTypes()
        XCTAssertEqual(supported, Self.contractTypes.filter { $0.hasPrefix("counters.") }.sorted())
        let r = await bare.apply([command("reminders.create", #"{"reminderId":"\#(UUID())","title":"x"}"#)]).results
        XCTAssertEqual(r.first?.status, .rejected)
    }

    func testUnknownTypeIsRejected() async throws {
        let env = try makeCommandEnv(self)
        let c = command("reminders.explode")
        let r = await env.apply(c)
        XCTAssertEqual(r, ClaudeCommandResult(id: c.id, status: .rejected, message: "unknown command type"))
    }

    func testJournalAndDiaryAreRejectedBeforeAnyHandler() async throws {
        let env = try makeCommandEnv(self)
        let calls = CommandCallCount()
        for type in ["journal.create", "Journal.add", "JOURNAL.update", "diary.write", "Diary.Delete"] {
            await env.applier.register(type) { _, _ in
                calls.bump()
                return nil
            }
        }
        let cmds = ["journal.create", "Journal.add", "JOURNAL.update", "diary.write", "Diary.Delete", "journal"].map { command($0) }
        let report = await env.applier.apply(cmds)
        XCTAssertEqual(report.results.map(\.status), Array(repeating: .rejected, count: 6))
        XCTAssertEqual(report.applied, 0)
        XCTAssertEqual(calls.value, 0, "a Journal handler is never called")
        XCTAssertTrue(report.results[0].message?.contains("Journal") ?? false, report.results[0].message ?? "")
    }

    func testReplayIsNotAppliedAgainAndKeepsItsResult() async throws {
        let env = try makeCommandEnv(self)
        let counterId = UUID()
        await env.applied(command("counters.create", #"{"counterId":"\#(counterId)","name":"Water"}"#))
        let add = command("counters.add", #"{"counterId":"\#(counterId)","delta":2}"#)
        let first = await env.applier.apply([add])
        XCTAssertEqual(first.applied, 1)
        let again = await env.applier.apply([add])
        XCTAssertEqual(again.applied, 0, "a replay is not counted as applied")
        XCTAssertEqual(again.results, first.results, "the stored result is acknowledged again")
        let events = await env.counters.counter(counterId)?.events
        XCTAssertEqual(events?.map(\.delta), [2], "the store changed once")

        // A failed command is not retried either.
        let bad = command("counters.add", #"{"counterId":"\#(UUID())","delta":1}"#)
        let failed = await env.apply(bad)
        XCTAssertEqual(failed.status, .failed)
        let failedAgain = await env.apply(bad)
        XCTAssertEqual(failedAgain, failed)
    }

    func testLedgerSurvivesARelaunch() async throws {
        let env = try makeCommandEnv(self)
        let counterId = UUID()
        await env.applied(command("counters.create", #"{"counterId":"\#(counterId)","name":"Water"}"#))
        let add = command("counters.add", #"{"counterId":"\#(counterId)","delta":1}"#)
        _ = await env.applier.apply([add])
        let relaunched = env.relaunchedApplier()
        let report = await relaunched.apply([add])
        XCTAssertEqual(report.applied, 0)
        XCTAssertEqual(report.results.first?.status, .applied)
        let events = await env.counters.counter(counterId)?.events
        XCTAssertEqual(events?.count, 1)
        let stored = await relaunched.storedResult(add.id)
        XCTAssertEqual(stored?.status, .applied)
    }

    func testLedgerKeepsOnlyTheNewestEntries() async throws {
        let env = try makeCommandEnv(self)
        let small = ClaudeCommandApplier(ledgerDirectory: env.ledgerDirectory, stores: env.stores, calendar: env.cal,
                                         now: env.clock.closure, ledgerLimit: 3)
        let cmds = (0..<5).map { command("nope.\($0)", id: "id-\($0)") }
        _ = await small.apply(cmds)
        let relaunched = ClaudeCommandApplier(ledgerDirectory: env.ledgerDirectory, stores: env.stores, calendar: env.cal,
                                              now: env.clock.closure, ledgerLimit: 3)
        var kept: [String] = []
        for c in cmds {
            if await relaunched.storedResult(c.id) != nil { kept.append(c.id) }
        }
        XCTAssertEqual(kept, ["id-2", "id-3", "id-4"])
    }

    func testCommandsApplyInOrderSoALaterOneSeesAnEarlierCreation() async throws {
        let env = try makeCommandEnv(self)
        let listId = UUID(), reminderId = UUID()
        let report = await env.applier.apply([
            command("reminders.list_create", #"{"listId":"\#(listId)","name":"Errands"}"#),
            command("reminders.create", #"{"reminderId":"\#(reminderId)","listId":"\#(listId)","title":"Milk"}"#),
            command("reminders.update", #"{"reminderId":"\#(reminderId)","title":"Oat milk"}"#),
        ])
        XCTAssertEqual(report.results.map(\.status), [.applied, .applied, .applied])
        XCTAssertEqual(report.applied, 3)
        XCTAssertEqual(report.sections, ["reminders"])
        let r = await env.reminders.reminder(reminderId)
        XCTAssertEqual(r?.title, "Oat milk")
        XCTAssertEqual(r?.listId, listId)
    }

    func testBadArgumentsFailWithAShortReason() async throws {
        let env = try makeCommandEnv(self)
        let r1 = await env.apply(command("reminders.create", #"{"title":"no id"}"#))
        XCTAssertEqual(r1.status, .failed)
        XCTAssertTrue(r1.message?.hasPrefix("Bad arguments") ?? false, r1.message ?? "")
        let r2 = await env.apply(command("reminders.create", #"{"reminderId":"not-a-uuid","title":"x"}"#))
        XCTAssertEqual(r2.status, .failed)
        let r3 = await env.apply(command("reminders.create", #"{"reminderId":"\#(UUID())","title":"x","due":{"day":"2026-02-30"}}"#))
        XCTAssertEqual(r3.status, .failed)
        let r4 = await env.apply(command("reminders.create", #"{"reminderId":"\#(UUID())","title":"x","due":{"day":"2026-12-11","time":"25:00"}}"#))
        XCTAssertEqual(r4.status, .failed)
        let r5 = await env.apply(command("counters.create", #"{"counterId":"\#(UUID())","name":"x","colorHex":"red"}"#))
        XCTAssertEqual(r5.status, .failed)
        let r6 = await env.apply(command("finance.budget_set", #"{"category":"Food","monthly":"12,5x"}"#))
        XCTAssertEqual(r6.status, .failed)
        let snapshot = await env.reminders.snapshot()
        XCTAssertTrue(snapshot.reminders.isEmpty)
    }

    func testLocalTimesFollowTheGivenTimeZone() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        let ny = TimeZone(identifier: "America/New_York")!
        let report = await env.applier.apply([command("reminders.create",
            #"{"reminderId":"\#(id)","title":"Call","due":{"day":"2026-12-11","time":"09:00"}}"#)], timeZone: ny)
        XCTAssertEqual(report.applied, 1)
        let due = await env.reminders.reminder(id)?.due
        XCTAssertEqual(wall(due?.date, calendar("America/New_York")), "2026-12-11 09:00")
    }

    // MARK: Pull and ack

    func testPullAppliesAcknowledgesAndSendsTheTimeZone() async throws {
        let env = try makeCommandEnv(self)
        let counterId = UUID()
        let inbox = """
        {"commands":[
          {"id":"c1","type":"counters.create","args":{"counterId":"\(counterId)","name":"Push-ups"},"summary":"Create counter","addedAt":"2026-12-10T08:00:00.000Z"},
          {"id":"c2","type":"journal.create","args":{},"summary":"Journal","addedAt":"2026-12-10T08:00:01.000Z"},
          {"id":"c3","type":"counters.add","args":{"counterId":"\(UUID())","delta":1},"summary":"Add","addedAt":"2026-12-10T08:00:02.000Z"}
        ]}
        """
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/commands/inbox"): return MockTransport.json(200, inbox)
            case ("POST", "/commands/ack"): return MockTransport.json(200, #"{"recorded":3,"left":0}"#)
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        let n = try await env.applier.pull(api: api, timeZone: TimeZone(identifier: "Europe/Rome")!)
        XCTAssertEqual(n, 1)
        let made = await env.counters.counter(counterId)
        XCTAssertEqual(made?.name, "Push-ups")

        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/commands/ack" })
        XCTAssertEqual(ack.method, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ack.body)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["results", "timeZone"])
        XCTAssertEqual(body["timeZone"] as? String, "Europe/Rome")
        let results = try XCTUnwrap(body["results"] as? [[String: Any]])
        XCTAssertEqual(results.map { $0["id"] as? String }, ["c1", "c2", "c3"])
        XCTAssertEqual(results.map { $0["status"] as? String }, ["applied", "rejected", "failed"])
        XCTAssertNil(results[0]["message"], "no message when there is nothing to say")
        XCTAssertNotNil(results[1]["message"] as? String)
        XCTAssertNotNil(results[2]["message"] as? String)

        // The Worker did not drop them yet (say the ack was lost): the next pull acknowledges the same results again.
        let again = try await env.applier.pull(api: api, timeZone: TimeZone(identifier: "Europe/Rome")!)
        XCTAssertEqual(again, 0)
        let acks = worker.requests.filter { $0.url.path == "/commands/ack" }
        XCTAssertEqual(acks.count, 2)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(acks[1].body)) as? [String: Any])
        let secondResults = try XCTUnwrap(second["results"] as? [[String: Any]])
        XCTAssertEqual(secondResults.map { $0["status"] as? String }, ["applied", "rejected", "failed"])
        let counters = await env.counters.all()
        XCTAssertEqual(counters.count, 1)
    }

    func testPullWithAnEmptyInboxStillPostsTheTimeZone() async throws {
        let env = try makeCommandEnv(self)
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/commands/inbox"): return MockTransport.json(200, #"{"commands":[]}"#)
            case ("POST", "/commands/ack"): return MockTransport.json(200, #"{"recorded":0,"left":0}"#)
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        let n = try await env.applier.pull(api: api, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        XCTAssertEqual(n, 0)
        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/commands/ack" })
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ack.body)) as? [String: Any])
        XCTAssertEqual(body["timeZone"] as? String, "Asia/Tokyo")
        XCTAssertEqual((body["results"] as? [Any])?.count, 0)
    }

    func testCommandsWithoutArgsOrSummaryDecode() throws {
        let data = Data(#"{"commands":[{"id":"x","type":"rss.mark_all_read","addedAt":"2026-12-10T08:00:00.000Z"}]}"#.utf8)
        let inbox = try JSONDecoder().decode(ClaudeCommandInbox.self, from: data)
        XCTAssertEqual(inbox.commands.first?.args, .object([:]))
        XCTAssertEqual(inbox.commands.first?.summary, "")
    }

    func testRecentResultsReadsTheWorkerList() async throws {
        let worker = MockTransport { req in
            req.url.path == "/commands/results"
                ? MockTransport.json(200, #"{"results":[{"id":"a","type":"reminders.create","summary":"Create reminder","status":"failed","message":"list not found","at":"2026-12-10T08:00:00.000Z"},{"id":"b","type":"counters.add","summary":"Add","status":"applied","at":"2026-12-10T07:00:00.000Z"}]}"#)
                : MockTransport.json(404, "{}")
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        let list = try await ClaudeCommandApplier.recentResults(api: api)
        XCTAssertEqual(list.map(\.id), ["a", "b"])
        XCTAssertEqual(list.first?.status, .failed)
        XCTAssertEqual(list.first?.message, "list not found")
        XCTAssertNil(list.last?.message)
    }
}

/// A thread-safe call counter.
final class CommandCallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}
