import XCTest
@testable import NowfrogCore

/// The bulk copies of MixBuffer give, bit for bit, what its one-sample functions give.
final class MixBufferTests: XCTestCase {
    private func signal(_ n: Int, _ seed: UInt32) -> [Float] {
        var x = seed
        return (0..<n).map { _ in
            x = x &* 1_664_525 &+ 1_013_904_223
            return (Float(x >> 8) / Float(1 << 24) - 0.5) * 5 // beyond ±2, the stored range
        }
    }

    func testCopyIsTheSamples() {
        let n = 1003
        for buf in [MixBuffer(left: signal(n, 1), right: signal(n, 2), sampleRate: 44_100), MixBuffer(left: signal(n, 3), sampleRate: 44_100)] {
            for (start, count) in [(0, n), (0, 1), (17, 500), (900, 400), (-20, 50), (-20, 10), (-5, 1100), (n, 8), (n + 50, 8), (3, 0)] {
                var l = [Float](repeating: 9, count: 1200), r = l
                buf.copy(from: start, count: count, left: &l, right: &r)
                for i in 0..<1200 {
                    XCTAssertEqual(l[i].bitPattern, (i < count ? buf.sample(start + i, 0) : 9).bitPattern, "\(start) \(count) \(i)")
                    XCTAssertEqual(r[i].bitPattern, (i < count ? buf.sample(start + i, 1) : 9).bitPattern, "\(start) \(count) \(i)")
                }
            }
        }
    }

    func testBulkQuantizeInterleaves() {
        let special: [Float] = [.nan, .infinity, -.infinity, 2, -2, 3, -3, 0.5 / 16384, 1.5 / 16384, -0.5 / 16384, -0.0]
        let l = special + signal(500, 4), r = signal(special.count + 500, 5)
        var out = [Int16](repeating: 0, count: l.count * 2), mono = [Int16](repeating: 0, count: l.count)
        l.withUnsafeBufferPointer { lp in
            r.withUnsafeBufferPointer { rp in
                MixBuffer.quantize([lp.baseAddress!, rp.baseAddress!], count: l.count, to: &out)
                MixBuffer.quantize([lp.baseAddress!], count: l.count, to: &mono)
            }
        }
        for i in 0..<l.count {
            XCTAssertEqual(out[2 * i], MixBuffer.quantize(l[i]))
            XCTAssertEqual(out[2 * i + 1], MixBuffer.quantize(r[i]))
            XCTAssertEqual(mono[i], out[2 * i])
        }
    }
}
