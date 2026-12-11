import Foundation
import XCTest
@testable import NowfrogCore

/// Undo, one occurrence, balance correction, holdings, Recently Deleted and duplicates.
final class ClaudeCommandMoreTests: XCTestCase {
    func testCounterUndoRemovesTodaysLastChange() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("counters.create", #"{"counterId":"\#(id)","name":"Water"}"#))
        await env.applied(command("counters.add", #"{"counterId":"\#(id)","delta":2}"#))
        await env.applied(command("counters.add", #"{"counterId":"\#(id)","delta":5}"#))
        await env.applied(command("counters.undo", #"{"counterId":"\#(id)"}"#))
        let c = try unwrapped(await env.counters.counter(id))
        XCTAssertEqual(c.events.map(\.delta), [2])
        await env.applied(command("counters.undo", #"{"counterId":"\#(id)"}"#))
        let nothing = await env.apply(command("counters.undo", #"{"counterId":"\#(id)"}"#))
        XCTAssertEqual(nothing.status, .applied)
        XCTAssertEqual(nothing.message, "nothing to undo today")
        let missing = await env.apply(command("counters.undo", #"{"counterId":"\#(UUID())"}"#))
        XCTAssertEqual(missing.status, .failed)
    }

    func testDeletingOneOccurrenceKeepsTheSeries() async throws {
        let env = try makeCommandEnv(self)
        let series = UUID(), single = UUID()
        await env.applied(command("calendar.create", #"{"eventId":"\#(series)","title":"Gym","allDay":false,"startDay":"2026-12-10","startTime":"18:00","repeat":{"unit":"day"}}"#))
        await env.applied(command("calendar.occurrence_delete", #"{"eventId":"\#(series)","day":"2026-12-12"}"#))
        let e = try unwrapped(await env.calendar.event(series))
        XCTAssertEqual(e.exceptions, [EventDay(2026, 12, 12)])
        XCTAssertNotNil(e.recurrence)

        // A single event is never deleted through "one occurrence".
        await env.applied(command("calendar.create", #"{"eventId":"\#(single)","title":"Dentist","allDay":true,"startDay":"2026-12-12"}"#))
        let r = await env.apply(command("calendar.occurrence_delete", #"{"eventId":"\#(single)","day":"2026-12-12"}"#))
        XCTAssertEqual(r.status, .failed)
        let still = await env.calendar.event(single)
        XCTAssertNotNil(still)
    }

    func testBalanceCorrectionAndHoldings() async throws {
        let env = try makeCommandEnv(self)
        let acc = UUID(), h = UUID()
        await env.applied(command("finance.account_create", #"{"accountId":"\#(acc)","name":"Broker","kind":"investment","currency":"EUR","openingBalance":"100"}"#))
        await env.applied(command("finance.set_balance", #"{"accountId":"\#(acc)","balance":"250.40","day":"2026-12-10"}"#))
        var snap = await env.finance.snapshot()
        let a = try unwrapped(snap.file.accounts.first { $0.id == acc })
        XCTAssertEqual(FinanceMath.balance(a, snap.transactions, asOf: nil), Decimal(string: "250.40"))

        await env.applied(command("finance.holding_create", #"{"holdingId":"\#(h)","accountId":"\#(acc)","name":"All-World","ticker":"VWCE","units":"12.5","price":"120.1","currency":"EUR"}"#))
        snap = await env.finance.snapshot()
        var x = try unwrapped(snap.file.holdings.first { $0.id == h })
        XCTAssertEqual(x.units, Decimal(string: "12.5"))
        XCTAssertEqual(x.price, Decimal(string: "120.1"))
        XCTAssertEqual(x.ticker, "VWCE")
        let dup = await env.apply(command("finance.holding_create", #"{"holdingId":"\#(h)","accountId":"\#(acc)","name":"x","units":"1","currency":"EUR"}"#))
        XCTAssertEqual(dup.status, .failed)

        await env.applied(command("finance.holding_update", #"{"holdingId":"\#(h)","units":"13"}"#))
        snap = await env.finance.snapshot()
        x = try unwrapped(snap.file.holdings.first { $0.id == h })
        XCTAssertEqual(x.units, 13)
        XCTAssertEqual(x.name, "All-World")
        await env.applied(command("finance.holding_delete", #"{"holdingId":"\#(h)"}"#))
        snap = await env.finance.snapshot()
        XCTAssertTrue(snap.file.holdings.isEmpty)
        let gone = await env.apply(command("finance.holding_delete", #"{"holdingId":"\#(h)"}"#))
        XCTAssertEqual(gone.status, .failed)
    }

    func testNotesRestoreAndEraseOnlyTheOneMatchingTitle() async throws {
        let env = try makeCommandEnv(self)
        let a = try await env.notes.create(NoteMarkdown.parse("# Old list\nmilk\n"), folder: nil)
        let b = try await env.notes.create(NoteMarkdown.parse("# Twin\n1\n"), folder: nil)
        let c = try await env.notes.create(NoteMarkdown.parse("# twin\n2\n"), folder: nil)
        let locked = try await env.notes.create(NoteMarkdown.parse("# Secret\n\n"), folder: nil)
        try await env.notes.setLocked(locked.id, true)
        for n in [a, b, c, locked] { try await env.notes.delete(n.id) }

        await env.applied(command("notes.restore", #"{"title":"old LIST"}"#))
        var cur = await env.notes.note(a.id)
        XCTAssertNil(cur?.deletedAt)

        let twins = await env.apply(command("notes.erase", #"{"title":"Twin"}"#))
        XCTAssertEqual(twins.status, .failed, "two matches: nothing is guessed")
        let none = await env.apply(command("notes.restore", #"{"title":"Nope"}"#))
        XCTAssertEqual(none.status, .failed)
        let secret = await env.apply(command("notes.restore", #"{"title":"Secret"}"#))
        XCTAssertEqual(secret.status, .failed)
        cur = await env.notes.note(locked.id)
        XCTAssertNotNil(cur?.deletedAt, "a locked note stays where it is")

        try await env.notes.erase(c.id)
        await env.applied(command("notes.erase", #"{"title":"twin"}"#))
        let erased = await env.notes.note(b.id)
        XCTAssertNil(erased)
    }

    func testVoiceMemoDuplicateRestoreErase() async throws {
        let env = try makeCommandEnv(self)
        let url = try await env.voiceMemos.newRecordingURL()
        try Data("audio".utf8).write(to: url)
        let m = try await env.voiceMemos.addRecording(from: url, recordedAt: at(2026, 12, 9, 9), duration: 30, levels: [0.5],
                                                       folder: nil, title: "Take")
        await env.applied(command("voiceMemos.duplicate", #"{"memoId":"\#(m.id)"}"#))
        var live = await env.voiceMemos.all()
        XCTAssertEqual(live.count, 2)

        try await env.voiceMemos.delete(m.id)
        await env.applied(command("voiceMemos.restore", #"{"title":"take"}"#))
        let back = await env.voiceMemos.memo(m.id)
        XCTAssertNil(back?.deletedAt)

        try await env.voiceMemos.delete(m.id)
        await env.applied(command("voiceMemos.erase", #"{"title":"Take"}"#))
        let erased = await env.voiceMemos.memo(m.id)
        XCTAssertNil(erased)
        live = await env.voiceMemos.all()
        XCTAssertEqual(live.count, 1)
        let none = await env.apply(command("voiceMemos.erase", #"{"title":"Take"}"#))
        XCTAssertEqual(none.status, .failed)
    }
}

/// Library › Saved commands.
final class ClaudeCommandSavedTests: XCTestCase {
    func testSavedUpdateAndDelete() async throws {
        let env = try makeCommandEnv(self)
        var item = SavedItem(id: "S1", url: "https://e.test/a", kind: .article, title: "Swift", savedAt: env.clock.now)
        item.tags = ["old"]
        try await env.saved.upsert(item)

        await env.applied(command("saved.update", ##"{"itemId":"S1","tags":["swift","#ios"],"read":true,"favorite":true,"title":"Swift 6"}"##))
        let cur = try unwrapped(await env.saved.item("S1"))
        XCTAssertEqual(cur.tags, SavedQuery.parseTags("swift, ios"))
        XCTAssertTrue(cur.isRead)
        XCTAssertTrue(cur.isFavorite)
        XCTAssertEqual(cur.title, "Swift 6")

        let nothing = await env.apply(command("saved.update", #"{"itemId":"S1"}"#))
        XCTAssertEqual(nothing.message, "nothing to change")
        let missing = await env.apply(command("saved.update", #"{"itemId":"NOPE","read":true}"#))
        XCTAssertEqual(missing.status, .failed)

        await env.applied(command("saved.delete", #"{"itemId":"S1"}"#))
        let gone = await env.saved.item("S1")
        XCTAssertNil(gone)
        let again = await env.apply(command("saved.delete", #"{"itemId":"S1"}"#))
        XCTAssertEqual(again.status, .failed)
    }
}
