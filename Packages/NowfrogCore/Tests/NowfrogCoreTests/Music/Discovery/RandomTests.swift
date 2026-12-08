import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/random.test.ts`.
final class RandomTests: XCTestCase {
    func test_restituisce_una_permutazione_su_una_copia() {
        let items = ["a", "b", "c", "d", "e"]
        let out = shuffled(items, seededRandom(5))
        XCTAssertEqual(out.sorted(), items)
        XCTAssertEqual(items, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(shuffled([String](), { Double.random(in: 0..<1) }), [])
    }

    func test_con_random_al_limite_1_non_esce_dall_array() {
        XCTAssertEqual(shuffled([1, 2, 3], { 1 }).sorted(), [1, 2, 3])
    }
}
