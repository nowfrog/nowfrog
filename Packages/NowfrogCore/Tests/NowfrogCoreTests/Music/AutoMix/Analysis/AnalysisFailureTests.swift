import XCTest
@testable import NowfrogCore

// SF src/core/automix/analysis.failure.test.ts (2 cases). SF injects the fault into a step of the beat analyzer's
// finishSteps through a module mock; here the analyzer has an internal hook (`closingFault`) called where the edge
// rhythm is closed, which is the same place (the Swift closing has no steps, so "step 3" and "step 0" both land there).
final class AnalysisFailureTests: XCTestCase {
    private let sr = 11025.0

    /// The thrown error, kept by identity.
    private final class Broken: Error, CustomStringConvertible {
        var description: String { "broken step" }
    }

    /// Error thrown by `body` (nil if it does not throw).
    private func caught(_ body: () throws -> Void) -> Error? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    /// A fault that throws once.
    private func armedFault() -> (hook: () throws -> Void, armed: () -> Bool) {
        final class State { var armed = true }
        let state = State()
        return ({
            if state.armed {
                state.armed = false
                throw Broken()
            }
        }, { state.armed })
    }

    func testTheErrorRepeatsUnchangedOnEveryLaterCall() throws {
        let a = try AutoMixAnalysis.createAnalyzer(sampleRate: sr, durationSec: 10)
        let track = (0..<Int(10 * sr)).map { Float(0.3 * sin((2 * Double.pi * 220 * Double($0)) / 11025)) }
        try a.push(track)
        let fault = armedFault()
        a.closingFault = fault.hook
        let first = caught { _ = try a.finish() }
        let broken = try XCTUnwrap(first as? Broken)
        XCTAssertEqual(broken.description, "broken step")
        // the fault is gone, but the analysis stays failed: the same error, always
        XCTAssertFalse(fault.armed())
        XCTAssertTrue(caught { _ = try a.finish() } as? Broken === broken)
        XCTAssertTrue(caught { _ = try a.finish() } as? Broken === broken)
        XCTAssertTrue("\(caught { try a.push(track) } ?? Broken())".contains("closed"))
    }

    func testFaultAtTheFirstRhythmStepSameBehaviour() throws {
        let a = try AutoMixAnalysis.createAnalyzer(sampleRate: sr, durationSec: 1)
        try a.push([Float](repeating: 0, count: Int(sr)))
        a.closingFault = armedFault().hook
        let first = try XCTUnwrap(caught { _ = try a.finish() } as? Broken)
        XCTAssertTrue(caught { _ = try a.finish() } as? Broken === first)
    }
}
