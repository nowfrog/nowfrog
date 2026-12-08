import XCTest
@testable import NowfrogCore

/// SF `library/toggle.test.ts`.
final class ToggleTests: XCTestCase {
    func tap(_ s: ToggleState, _ stored: Bool?, _ v: Int) -> (state: ToggleState, seq: Int, value: Bool) {
        guard let r = s.tap(stored: stored, dataVersion: v) else { XCTFail("tap ignored"); return (s, 0, false) }
        return r
    }

    func testTapShowsOppositeAtOnce() {
        let r = tap(.idle, false, 0)
        XCTAssertEqual(r.seq, 1); XCTAssertTrue(r.value)
        XCTAssertEqual(r.state.shown(stored: false, dataVersion: 0), true)
    }
    func testIgnoredUntilStoredKnown() { XCTAssertNil(ToggleState.idle.tap(stored: nil, dataVersion: 0)) }
    func testDoubleTapBeforeRender() {
        let first = tap(.idle, false, 0), second = tap(first.state, false, 0)
        XCTAssertTrue(first.value); XCTAssertFalse(second.value)
        XCTAssertEqual(second.state.shown(stored: false, dataVersion: 0), false)
        var s = second.state.settled(seq: 1, ok: true, versionAfter: 1)
        XCTAssertEqual(s.shown(stored: true, dataVersion: 1), false)
        s = s.settled(seq: 2, ok: true, versionAfter: 2)
        XCTAssertEqual(s.shown(stored: true, dataVersion: 1), false)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 2), false)
    }
    func testOlderFailureDoesNotUndoNewer() {
        let first = tap(.idle, false, 0), second = tap(first.state, false, 0)
        var s = second.state.settled(seq: 1, ok: false, versionAfter: 1)
        XCTAssertEqual(s.desired, false)
        s = s.settled(seq: 2, ok: true, versionAfter: 2)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 2), false)
    }
    func testLatestFailureRevertsToStored() {
        let s = tap(.idle, false, 0).state.settled(seq: 1, ok: false, versionAfter: 1)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 0), false)
    }
    func testLibraryWinsAfterReadFollowingWrite() {
        let s = tap(.idle, false, 0).state.settled(seq: 1, ok: true, versionAfter: 1)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 0), true)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 1), false)
    }
    func testNewTapAfterConfirmStartsFromStored() {
        let s = tap(.idle, false, 0).state.settled(seq: 1, ok: true, versionAfter: 1)
        let next = tap(s, true, 1)
        XCTAssertEqual(next.seq, 2); XCTAssertFalse(next.value)
    }
    func testChangeElsewhereAfterConfirmShowsAtOnce() {
        let s = tap(.idle, false, 0).state.settled(seq: 1, ok: true, versionAfter: 1)
        XCTAssertEqual(s.shown(stored: true, dataVersion: 1), true)
        XCTAssertEqual(s.shown(stored: false, dataVersion: 2), false)
        XCTAssertEqual(ToggleState.idle.shown(stored: true, dataVersion: 3), true)
    }
}

/// SF `library/playlistEdit.test.ts`.
final class PlaylistEditTests: XCTestCase {
    func move(_ rows: [String], _ src: [Int], _ dest: Int) -> ([String], Int, Int)? {
        PlaylistEdit.applyMove(rows, sourceIndices: src, destination: dest).map { ($0.rows, $0.from, $0.to) }
    }
    func testMoveDownCountsMovedRow() {
        let r = move(["a", "b", "c", "d"], [0], 3)
        XCTAssertEqual(r?.0, ["b", "c", "a", "d"]); XCTAssertEqual(r?.1, 0); XCTAssertEqual(r?.2, 2)
    }
    func testMoveToEnd() {
        let r = move(["a", "b", "c"], [0], 3)
        XCTAssertEqual(r?.0, ["b", "c", "a"]); XCTAssertEqual(r?.2, 2)
    }
    func testMoveUp() {
        let r = move(["a", "b", "c"], [2], 0)
        XCTAssertEqual(r?.0, ["c", "a", "b"]); XCTAssertEqual(r?.1, 2); XCTAssertEqual(r?.2, 0)
    }
    func testDuplicateMovesIndicatedRow() {
        let r = move(["x", "y", "x"], [2], 1)
        XCTAssertEqual(r?.0, ["x", "x", "y"]); XCTAssertEqual(r?.1, 2); XCTAssertEqual(r?.2, 1)
    }
    func testNilWhenUnchangedOrInvalid() {
        XCTAssertNil(move(["a", "b"], [0], 1)); XCTAssertNil(move(["a", "b"], [0], 0)); XCTAssertNil(move(["a", "b"], [], 1))
        XCTAssertNil(move(["a", "b"], [5], 0)); XCTAssertNil(move(["a", "b"], [0], 9))
    }
    func testRemoveIndicatedRow() {
        let r = PlaylistEdit.applyRemove(["x", "y", "x"], indices: [2])
        XCTAssertEqual(r?.rows, ["x", "y"]); XCTAssertEqual(r?.position, 2)
    }
    func testRemoveInvalid() {
        XCTAssertNil(PlaylistEdit.applyRemove(["a"], indices: [])); XCTAssertNil(PlaylistEdit.applyRemove(["a"], indices: [1]))
    }
}

/// SF `library/layout.test.ts`.
final class CollectionLayoutTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(CollectionLayout.parse(nil, filter: .playlists), .list)
        XCTAssertEqual(CollectionLayout.parse(nil, filter: .albums), .grid)
    }
    func testSavedValues() {
        XCTAssertEqual(CollectionLayout.parse("grid", filter: .playlists), .grid)
        XCTAssertEqual(CollectionLayout.parse("list", filter: .albums), .list)
        XCTAssertEqual(CollectionLayout.parse("mosaico", filter: .albums), .grid)
        XCTAssertEqual(CollectionLayout.parse("", filter: .playlists), .list)
    }
    func testToggleAlternates() { XCTAssertEqual(CollectionLayout.list.other, .grid); XCTAssertEqual(CollectionLayout.grid.other, .list) }
    func testGridRows() {
        XCTAssertEqual(CollectionLayout.gridRows([1, 2, 3], columns: 2), [[1, 2], [3]])
        XCTAssertEqual(CollectionLayout.gridRows([Int](), columns: 2), [])
        XCTAssertEqual(CollectionLayout.gridRows([1, 2], columns: 0), [[1], [2]])
    }
    func testKeysInBackup() {
        for k in LayoutFilter.allCases.map(\.settingKey) { XCTAssertTrue(SpotifrogBackup.isSettingKey(k), k) }
    }
}

/// SF `visual/pageColor.test.ts`.
final class PageColorTests: XCTestCase {
    func contrastWithWhite(_ hex: String) -> Double { 1.05 / (PageColor.luminance(PageColor.rgb(hex)) + 0.05) }

    func testTarget() { XCTAssertEqual(PageColor.minContrast, 5.5) }
    func testWhite() { XCTAssertGreaterThanOrEqual(contrastWithWhite(PageColor.from([255, 255, 255])), 5.5) }
    func testLightSaturated() {
        for rgb in [[255, 255, 255], [255, 210, 90], [0, 255, 0], [0, 200, 255], [255, 0, 255], [180, 180, 180], [127.6, 200.2, 33.5]] {
            let c = contrastWithWhite(PageColor.from(rgb))
            XCTAssertGreaterThanOrEqual(c, 5.5); XCTAssertLessThan(c, 6)
        }
    }
    func testRedKeepsHue() {
        let hex = PageColor.from([255, 0, 0]), c = PageColor.rgb(hex)
        XCTAssertGreaterThan(c.r, c.g * 3); XCTAssertEqual(c.g, 0); XCTAssertEqual(c.b, 0)
        XCTAssertGreaterThanOrEqual(contrastWithWhite(hex), 5.5)
    }
    func testDarkUnchanged() { XCTAssertEqual(PageColor.from([10, 20, 30]), "#0a141e") }
    func testNilFallback() { XCTAssertEqual(PageColor.from(nil), PageColor.fallback) }
    func testBottomBandShort() {
        XCTAssertNil(PageColor.bottomBandColor([], size: 4)); XCTAssertNil(PageColor.bottomBandColor([1, 2, 3], size: 4))
    }
    func testBottomBandAverage() {
        let size = 6
        var px: [Double] = []
        for y in 0..<size { for _ in 0..<size { px += y == size - 1 ? [100, 50, 0] : [0, 0, 255] } }
        XCTAssertEqual(PageColor.bottomBandColor(px, size: size), [100, 50, 0])
        XCTAssertEqual(PageColor.bottomBandColor(px, size: size, rows: 2), [50, 25, 127.5])
    }
    func testFromHex() {
        XCTAssertEqual(PageColor.fromHex("#7B2FF7"), PageColor.from([123, 47, 247]))
        XCTAssertGreaterThanOrEqual(contrastWithWhite(PageColor.fromHex("#FFD25A")), 5.5)
        XCTAssertEqual(PageColor.fromHex("rosso"), PageColor.fallback)
    }
    func testSecondaryAlpha() { XCTAssertEqual(PageColor.onColorSecondaryAlpha, 0.72) }
    func testSecondaryAbove3() {
        for rgb in [[255.0, 255, 255], [255, 0, 0], [255, 210, 90], [0, 255, 0], [0, 0, 255], [10, 20, 30]] {
            XCTAssertGreaterThan(PageColor.whiteOverContrast(PageColor.from(rgb), alpha: PageColor.onColorSecondaryAlpha), 3)
        }
    }
    func testWhy72() {
        XCTAssertGreaterThanOrEqual(contrastWithWhite("#767676"), 4.5)
        XCTAssertLessThan(PageColor.whiteOverContrast("#767676", alpha: 0.6), 3)
    }
    func testFullWhite() {
        XCTAssertEqual(PageColor.whiteOverContrast("#204060", alpha: 1), contrastWithWhite("#204060"), accuracy: 1e-6)
        XCTAssertEqual(PageColor.whiteOverContrast("#204060", alpha: 0), 1, accuracy: 1e-6)
    }
    func testAverageBands() {
        XCTAssertEqual(PageColor.averageBands([[200, 0, 40], [0, 100, 60]]), [100, 50, 50])
        XCTAssertEqual(PageColor.averageBands([[1, 2, 3]]), [1, 2, 3])
        XCTAssertNil(PageColor.averageBands([]))
    }
    func testForBands() {
        XCTAssertNil(PageColor.forBands([.read([200, 0, 0]), .pending]))
        XCTAssertEqual(PageColor.forBands([.read([200, 0, 40]), .read([0, 100, 60])]), PageColor.from([100, 50, 50]))
        XCTAssertEqual(PageColor.forBands([.read([200, 0, 40]), .failed]), PageColor.from([200, 0, 40]))
        XCTAssertEqual(PageColor.forBands([.failed, .failed]), PageColor.fallback)
    }
}
