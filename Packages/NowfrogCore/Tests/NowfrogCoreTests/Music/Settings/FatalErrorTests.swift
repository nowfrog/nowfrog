import Foundation
import XCTest
@testable import NowfrogCore

private final class Counter2: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

/// SF `core/fatalError.test.ts` (errorDetails and the store; the global JS handler has no Swift equivalent).
final class FatalErrorTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")

    func testMessageWithTheNameAndFirstStackLines() {
        let stack = (["TypeError: undefined is not a function"] + (0..<30).map { "    at f\($0)" }).joined(separator: "\n")
        let d = FatalErrors.details(name: "TypeError", message: "undefined is not a function", stack: stack, it)
        XCTAssertEqual(d.message, "TypeError: undefined is not a function")
        let lines = d.stack.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, FatalErrors.maxStackLines)
        XCTAssertEqual(lines.first, "    at f0")
        XCTAssertEqual(lines.last, "    at f\(FatalErrors.maxStackLines - 1)")
    }

    func testStackWithoutTheMessageLineStaysWhole() {
        let d = FatalErrors.details(name: "Error", message: "boom", stack: "at a (index.bundle:1:2)\nat b (index.bundle:3:4)", it)
        XCTAssertEqual(d, FatalErrorDetails(message: "Error: boom", stack: "at a (index.bundle:1:2)\nat b (index.bundle:3:4)"))
    }

    func testValuesThatAreNotErrors() {
        XCTAssertEqual(FatalErrors.details(name: nil, message: "testo", stack: nil, it), FatalErrorDetails(message: "testo", stack: ""))
        XCTAssertEqual(FatalErrors.details(nil, it), FatalErrorDetails(message: "Errore sconosciuto", stack: ""))
        XCTAssertEqual(FatalErrors.details(name: nil, message: "oggetto", stack: "at x", it), FatalErrorDetails(message: "oggetto", stack: "at x"))
    }

    func testSwiftErrorWithUnderlyingChain() {
        let inner = NSError(domain: "SQLite", code: 14, userInfo: [NSLocalizedDescriptionKey: "unable to open database file"])
        let outer = NSError(domain: "Music", code: 2, userInfo: [NSLocalizedDescriptionKey: "Can't open", NSUnderlyingErrorKey: inner])
        let d = FatalErrors.details(outer, it)
        XCTAssertEqual(d.message, "Can't open")
        XCTAssertEqual(d.stack, "Music 2\n← SQLite 14: unable to open database file")
        XCTAssertEqual(d.text, "Can't open\n\nMusic 2\n← SQLite 14: unable to open database file")
    }

    func testStoreKeepsTheFirstNotifiesAndClears() {
        let store = FatalErrorStore()
        let calls = Counter2()
        let off = store.subscribe { calls.hit() }
        XCTAssertNil(store.error)
        store.record(FatalErrorDetails(message: "Error: primo", stack: ""))
        store.record(FatalErrorDetails(message: "Error: secondo", stack: ""))
        XCTAssertEqual(store.error?.message, "Error: primo")
        XCTAssertEqual(calls.value, 1)
        store.clear()
        XCTAssertNil(store.error)
        XCTAssertEqual(calls.value, 2)
        off()
        store.record(FatalErrorDetails(message: "Error: terzo", stack: ""))
        XCTAssertEqual(calls.value, 2)
    }

    func testClearWithoutAnErrorDoesNotNotify() {
        let store = FatalErrorStore()
        let calls = Counter2()
        store.subscribe { calls.hit() }
        store.clear()
        XCTAssertEqual(calls.value, 0)
    }

    func testUnknownInEnglish() {
        XCTAssertEqual(FatalErrors.details(nil, en), FatalErrorDetails(message: "Unknown error", stack: ""))
        XCTAssertEqual(FatalErrors.details(name: nil, message: nil, stack: nil, en), FatalErrorDetails(message: "Unknown error", stack: ""))
    }
}
