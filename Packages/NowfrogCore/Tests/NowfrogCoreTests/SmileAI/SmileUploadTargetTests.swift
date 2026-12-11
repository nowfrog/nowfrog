import XCTest
@testable import NowfrogCore

final class SmileUploadTargetTests: XCTestCase {
    func testPhotosGoToAIPhotosOnlyVideosChoose() {
        XCTAssertEqual(SmileUploadTarget.options(isVideo: false), [.ai])
        XCTAssertEqual(SmileUploadTarget.options(isVideo: true), [.ai, .tiky])
        XCTAssertEqual(SmileUploadTarget.title(.ai), "AI Photos")
        XCTAssertEqual(SmileUploadTarget.title(.tiky), "Shorts")
    }

    func testResolve() {
        // a photo never goes to Shorts, whatever was asked or remembered
        XCTAssertEqual(SmileUploadTarget.resolve(.tiky, isVideo: false, remembered: .tiky), .ai)
        // a video: the choice, else the last choice, else AI Photos (as before)
        XCTAssertEqual(SmileUploadTarget.resolve(.ai, isVideo: true, remembered: .tiky), .ai)
        XCTAssertEqual(SmileUploadTarget.resolve(nil, isVideo: true, remembered: .tiky), .tiky)
        XCTAssertEqual(SmileUploadTarget.resolve(nil, isVideo: true, remembered: nil), .ai)
    }

    func testRememberedChoiceIsTheLastVideoOne() throws {
        let suite = "nowfrog-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(SmileUploadTarget.remembered(in: defaults))
        SmileUploadTarget.remember(.tiky, isVideo: true, in: defaults)
        XCTAssertEqual(SmileUploadTarget.remembered(in: defaults), .tiky)
        // photos have no choice: they never change what videos default to
        SmileUploadTarget.remember(.ai, isVideo: false, in: defaults)
        XCTAssertEqual(SmileUploadTarget.remembered(in: defaults), .tiky)
        SmileUploadTarget.remember(.ai, isVideo: true, in: defaults)
        XCTAssertEqual(SmileUploadTarget.remembered(in: defaults), .ai)
        defaults.set("junk", forKey: SmileUploadTarget.defaultsKey)
        XCTAssertNil(SmileUploadTarget.remembered(in: defaults))
    }

    func testLastVideoChoiceOfASend() {
        let picks: [(isVideo: Bool, folder: SmileFolder)] = [(false, .ai), (true, .tiky), (true, .ai), (false, .ai)]
        XCTAssertEqual(SmileUploadTarget.lastVideoChoice(picks), .ai)
        XCTAssertNil(SmileUploadTarget.lastVideoChoice([(false, .ai)]))
    }
}
