import XCTest
@testable import NowfrogCore

// SF src/core/automix/variety.test.ts (10 cases).
final class VarietyTests: XCTestCase {
    typealias V = AutoMixVariety

    // parseMixMemory
    func testUnreadableMemoryOrUnknownStylesGiveAValidMemory() {
        XCTAssertEqual(V.parseMixMemory(nil), .empty)
        XCTAssertEqual(V.parseMixMemory("x"), .empty)
        XCTAssertEqual(V.parseMixMemory("{\"count\":-1}"), .empty)
        XCTAssertEqual(V.parseMixMemory("{\"count\":2,\"recent\":[\"boh\"]}"), MixMemory(count: 2, recent: []))
        XCTAssertEqual(V.parseMixMemory("{\"count\":1.5,\"recent\":[\"cut\",\"boh\",\"echo\"]}"),
                       MixMemory(count: 0, recent: [.cut, .echo]))
    }

    func testRoundTrip() {
        let m = MixMemory(count: 9, recent: [.echo, .riser, .cut])
        XCTAssertEqual(V.parseMixMemory(V.serializeMixMemory(m)), m)
    }

    // rememberStyle
    func testCounterGrowsByOneAndMostRecentStyleFirst() {
        let m = V.rememberStyle(V.rememberStyle(.empty, .cut), .echo)
        XCTAssertEqual(m, MixMemory(count: 2, recent: [.echo, .cut]))
    }

    func testRemembersAtMostVarietyMemoryStyles() {
        var m = MixMemory.empty
        let ids: [MixStyleId] = [.cut, .echo, .riser, .dive, .roll, .brake, .stutter, .crossfade]
        for id in ids { m = V.rememberStyle(m, id) }
        XCTAssertEqual(m.count, 8)
        XCTAssertEqual(m.recent.count, V.varietyMemory)
        XCTAssertEqual(m.recent[0], .crossfade)
    }

    // varietyPenalty
    func testZeroForAStyleNeverUsed() {
        XCTAssertEqual(V.varietyPenalty(MixMemory(count: 3, recent: [.echo, .riser, .echo]), .cut), 0)
    }

    func testSumsThePenaltyForEachUseHalvedAtEachStep() {
        let m = MixMemory(count: 3, recent: [.echo, .riser, .echo])
        XCTAssertEqual(V.varietyPenalty(m, .echo), V.varietyPenalty + V.varietyPenalty * pow(V.varietyDecay, 2), accuracy: 0.5e-10)
        XCTAssertEqual(V.varietyPenalty(m, .echo), 0.15 + 0.15 * 0.25, accuracy: 0.5e-10)
        XCTAssertEqual(V.varietyPenalty(m, .riser), 0.075, accuracy: 0.5e-10)
    }

    // repeatedTwice
    func testLastTwoEqualThatStyle() {
        XCTAssertEqual(V.repeatedTwice(MixMemory(count: 3, recent: [.cut, .cut, .echo])), .cut)
    }

    func testOtherwiseNil() {
        XCTAssertNil(V.repeatedTwice(MixMemory(count: 2, recent: [.cut, .echo])))
        XCTAssertNil(V.repeatedTwice(MixMemory(count: 1, recent: [.cut])))
        XCTAssertNil(V.repeatedTwice(.empty))
    }

    // transitionSeed e seededRandom
    func testSameTripleSameSeedDifferentCounterOrTracksDifferentSeed() {
        XCTAssertEqual(V.transitionSeed("a", "b", 4), V.transitionSeed("a", "b", 4))
        XCTAssertNotEqual(V.transitionSeed("a", "b", 4), V.transitionSeed("a", "b", 5))
        XCTAssertNotEqual(V.transitionSeed("a", "b", 4), V.transitionSeed("b", "a", 4))
        // UInt32: always an integer in [0, 2^32); pinned against the JS FNV-1a of "a\0b\04"
        var h: UInt32 = 0x811c_9dc5
        for u in [0x61, 0, 0x62, 0, 0x34] as [UInt32] { h ^= u; h = h &* 0x0100_0193 }
        XCTAssertEqual(V.transitionSeed("a", "b", 4), h)
    }

    func testGeneratorIsDeterministicAndStaysInZeroOne() {
        let a = V.seededRandom(42)
        let b = V.seededRandom(42)
        for _ in 0..<200 {
            let v = a()
            XCTAssertEqual(v, b())
            XCTAssertGreaterThanOrEqual(v, 0)
            XCTAssertLessThan(v, 1)
        }
        // first value of mulberry32(42) in JS
        XCTAssertEqual(V.seededRandom(42)(), 0.6011037519201636, accuracy: 1e-15)
    }
}
