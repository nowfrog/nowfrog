import XCTest
@testable import NowfrogCore

final class ActivityLogTests: XCTestCase {
    func testAppendsOneJSONObjectPerLine() throws {
        let dir = try makeTempDir(self)
        let log = ActivityLog(directory: dir)
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let e1 = ActivityEvent(id: id, section: .counters, kind: .counted, itemId: "c1", title: "Coffee",
                               at: Date(timeIntervalSince1970: 1_800_000_000), value: 1)
        let e2 = ActivityEvent(section: .subscriptions, kind: .spent, itemId: "s1", title: "Netflix",
                               at: Date(timeIntervalSince1970: 1_800_000_100), value: Decimal(string: "12.99"))
        try log.append(e1)
        try log.append(e2)

        let text = try String(contentsOf: dir.appendingPathComponent("activity.jsonl"), encoding: .utf8)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertTrue(lines[0].contains(#""kind":"counted""#), String(lines[0]))
        XCTAssertTrue(lines[0].contains(#""at":"2027-01-15T08:00:00Z""#), String(lines[0]))
        XCTAssertTrue(lines[1].contains(#""value":12.99"#), String(lines[1]))

        let read = try log.read()
        XCTAssertEqual(read.events, [e1, e2])
        XCTAssertEqual(read.skippedLines, [])
    }

    func testUnreadableLinesAreSkippedAndReported() throws {
        let dir = try makeTempDir(self)
        let log = ActivityLog(directory: dir)
        let e = ActivityEvent(section: .reminders, kind: .completed, itemId: "r", title: "Milk",
                              at: Date(timeIntervalSince1970: 1_800_000_000), value: nil)
        try log.append(e)
        let url = dir.appendingPathComponent("activity.jsonl")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8))
        try handle.close()
        try log.append(e)
        let read = try log.read()
        XCTAssertEqual(read.events.count, 2)
        XCTAssertEqual(read.skippedLines, [2])
    }

    func testMissingFileReadsEmpty() throws {
        let log = ActivityLog(directory: try makeTempDir(self))
        let read = try log.read()
        XCTAssertEqual(read.events, [])
    }

    func testUnknownKindsSurviveARoundTrip() throws {
        let kind = ActivityKind(rawValue: "wore")
        let data = try JSONEncoder().encode(kind)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #""wore""#)
        XCTAssertEqual(try JSONDecoder().decode(ActivityKind.self, from: data), kind)
    }

    func testDecimalAmountsRoundTripExactly() throws {
        struct Box: Codable, Equatable { var v: Decimal }
        for s in ["9.99", "0.1", "1234567.89", "12.345"] {
            let box = Box(v: Decimal(string: s)!)
            let data = try JSONFileStore.makeEncoder().encode(box)
            XCTAssertEqual(try JSONFileStore.makeDecoder().decode(Box.self, from: data), box, s)
        }
    }
}
