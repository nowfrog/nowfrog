import XCTest
@testable import NowfrogCore

/// SF `state/discovery.ts` setAutoplay / readSettings (discovery.test.ts autoplay cases).
@MainActor
final class AutoplaySettingTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        var stored: String?
        var saves: [String] = []
        var applied: [Bool] = []
        var failures = 0
        var failSave = false
    }

    private func make(_ box: Box) -> AutoplaySetting {
        AutoplaySetting(deps: AutoplaySetting.Deps(
            read: { box.stored },
            save: { v in
                if box.failSave { throw URLError(.cannotWriteToFile) }
                box.saves.append(v); box.stored = v
            },
            applied: { on in box.applied.append(on) },
            onSaveFailed: { box.failures += 1 }))
    }

    func testOnByDefaultAndReadsTheSavedValue() async {
        let box = Box()
        let s = make(box)
        XCTAssertTrue(s.on)
        await s.load()
        XCTAssertTrue(s.on)
        box.stored = "0"
        let t = make(box)
        await t.load()
        XCTAssertFalse(t.on)
    }

    func testTurningOffSavesAndDropsAutoplayTurningOnAsksForMore() async {
        let box = Box()
        let s = make(box)
        await s.load()
        await s.set(false)
        XCTAssertFalse(s.on)
        XCTAssertEqual(box.saves, ["0"])
        XCTAssertEqual(box.applied, [false])
        await s.set(true)
        XCTAssertEqual(box.saves, ["0", "1"])
        XCTAssertEqual(box.applied, [false, true])
    }

    func testTheSameValueIsNotSavedAgain() async {
        let box = Box()
        let s = make(box)
        await s.load()
        await s.set(true)
        XCTAssertEqual(box.saves, [])
        XCTAssertEqual(box.applied, [])
    }

    func testAFailedSaveGoesBackWithANotice() async {
        let box = Box()
        box.failSave = true
        let s = make(box)
        await s.load()
        await s.set(false)
        XCTAssertTrue(s.on)
        XCTAssertEqual(box.failures, 1)
        XCTAssertEqual(box.applied, [])
    }

    func testAChangeBeforeTheLoadIsNotOverwritten() async {
        let box = Box()
        box.stored = "1"
        let s = make(box)
        await s.set(false)
        await s.load()
        XCTAssertFalse(s.on)
    }

    func testReloadShowsTheSavedValueAndTellsThePlayerOnlyIfItChanged() async {
        let box = Box()
        let s = make(box)
        await s.load()
        box.stored = "0"
        await s.reload()
        XCTAssertFalse(s.on)
        XCTAssertEqual(box.applied, [false])
        await s.reload()
        XCTAssertEqual(box.applied, [false])
    }
}
