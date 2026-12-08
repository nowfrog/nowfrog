import XCTest
@testable import NowfrogCore

final class BackupPlanTests: XCTestCase {
    func testScanFindsNestedFilesWithUnicodeNames() throws {
        let docs = try makeTempDir(self)
        let fm = FileManager.default
        func put(_ path: String, _ text: String) throws {
            let url = path.split(separator: "/").reduce(docs) { $0.appendingPathComponent(String($1)) }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try put("Voice Memos/Idea città 🐸.m4a", "memo")
        try put("Journal/2026/12/2026-12-08.md", "# day")
        try put(".DS_Store", "x")
        try put(".hidden/x", "y")

        let entries = try BackupPlanner.scan(documents: docs)
        XCTAssertEqual(entries.map(\.path), ["Journal/2026/12/2026-12-08.md", "Voice Memos/Idea città 🐸.m4a"])
        XCTAssertEqual(entries[1].sha256, SHA256.hex(Data("memo".utf8)))
        XCTAssertEqual(entries[1].size, 4)
    }

    func testPlan() {
        func e(_ p: String, _ h: String) -> BackupEntry { BackupEntry(path: p, sha256: h, size: 1) }
        let plan = BackupPlanner.plan(local: [e("c", "3"), e("a", "1"), e("b", "2")],
                                      remote: [e("a", "1"), e("b", "9"), e("d", "4")])
        XCTAssertEqual(plan, BackupPlan(upload: ["b", "c"], delete: ["d"]))
    }
}

final class BackupPlanUnicodeTests: XCTestCase {
    // iOS/macOS list file names decomposed (NFD); backup paths must be NFC so one file has one key.
    func testScanNormalizesToNFC() throws {
        let dir = try makeTempDir(self)
        let nfd = "citta\u{0300}.txt"
        try Data("x".utf8).write(to: dir.appendingPathComponent(nfd))
        let paths = try BackupPlanner.scan(documents: dir).map(\.path)
        XCTAssertEqual(paths.map { Array($0.unicodeScalars).count }, [9]) // "città.txt" precomposed = 9 scalars
    }
}
