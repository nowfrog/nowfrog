import XCTest
@testable import NowfrogCore

final class SHA256Tests: XCTestCase {
    func testEmpty() {
        XCTAssertEqual(SHA256.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testABC() {
        XCTAssertEqual(SHA256.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTwoBlockMessage() {
        let msg = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
        XCTAssertEqual(SHA256.hex(Data(msg.utf8)), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testMillionA() {
        XCTAssertEqual(SHA256.hex(Data(repeating: UInt8(ascii: "a"), count: 1_000_000)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }
}

/// The platform's hash (CryptoKit on Apple) against the pure Swift one, and the file hash against both.
final class SHA256ParityTests: XCTestCase {
    private let sizes = [0, 1, 55, 56, 57, 63, 64, 65, 119, 120, 128, 1000, 1_300_007]

    private func bytes(_ n: Int) -> Data {
        var x: UInt32 = 12345
        return Data((0..<n).map { _ in
            x = x &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: x >> 24)
        })
    }

    private func pure(_ d: Data, chunk: Int = .max) -> String {
        var h = PureSHA256()
        var at = 0
        while at < d.count {
            let n = min(chunk, d.count - at)
            h.update(d[at..<(at + n)])
            at += n
        }
        return SHA256.hex(h.finalize())
    }

    func testPureVectors() {
        XCTAssertEqual(pure(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(pure(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testSameAsPlatform() {
        for n in sizes {
            let d = bytes(n)
            XCTAssertEqual(SHA256.hex(d), pure(d), "\(n) bytes")
            XCTAssertEqual(SHA256.digest(d).count, 32)
            XCTAssertEqual(pure(d, chunk: 37), pure(d), "\(n) bytes in pieces")
        }
    }

    func testFile() throws {
        let url = try makeTempDir(self).appendingPathComponent("f")
        for n in sizes {
            let d = bytes(n)
            try d.write(to: url)
            for chunk in [1 << 20, 64 << 10] {
                let r = try SHA256.file(url, chunk: chunk)
                XCTAssertEqual(r.hex, SHA256.hex(d), "\(n) bytes")
                XCTAssertEqual(r.size, n)
            }
        }
    }

    func testFileStopsBetweenChunks() throws {
        let url = try makeTempDir(self).appendingPathComponent("f")
        try bytes(300_000).write(to: url)
        var reads = 0
        XCTAssertThrowsError(try SHA256.file(url, chunk: 100_000) {
            reads += 1
            if reads == 3 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(reads, 3)
    }

    #if canImport(CryptoKit)
    /// The backup hashes the whole Documents folder: in pure Swift that kept iOS's background CPU limit busy for minutes.
    func testPlatformHashIsMuchFaster() {
        let d = bytes(4 << 20)
        func seconds(_ work: () -> Void) -> Double {
            let t = ContinuousClock().measure(work)
            return Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18
        }
        let slow = seconds { _ = pure(d) }
        let fast = (0..<3).map { _ in seconds { _ = SHA256.hex(d) } }.min()!
        print("SHA-256 of 4 MB: pure Swift \(slow * 1000) ms, CryptoKit \(fast * 1000) ms")
        XCTAssertLessThan(fast * 2, slow)
    }
    #endif
}
