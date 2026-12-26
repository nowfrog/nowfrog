import Foundation
import Testing
@testable import NowfrogCore

/// The story player's touches and page set: taps, holds, swipes that cut between pages, pull down to close.
@Suite struct WrappedStoryMotionTests {
    typealias M = WrappedStoryMotion

    // MARK: Pages kept ready

    @Test func preloadKeepsTheCurrentPageAndItsNeighbours() {
        #expect(M.preload(index: 3, count: 8) == [3, 4, 2])
        #expect(M.preload(index: 0, count: 8) == [0, 1], "no page before the first")
        #expect(M.preload(index: 7, count: 8) == [7, 6], "no page after the last")
        #expect(M.preload(index: 0, count: 1) == [0])
        #expect(M.preload(index: 0, count: 0).isEmpty)
        #expect(M.preload(index: 12, count: 3) == [2, 1], "an index out of range is clamped")
    }

    // MARK: Taps

    @Test func theLeftThirdGoesBackTheRestForward() {
        #expect(M.tapSide(x: 10, width: 390) == .left)
        #expect(M.tapSide(x: 129, width: 390) == .left)
        #expect(M.tapSide(x: 131, width: 390) == .right)
        #expect(M.tapSide(x: 380, width: 390) == .right)
        #expect(M.tapSide(x: 0, width: 0) == .right)
    }

    // MARK: Reading a touch

    @Test func aTouchIsATapOrHoldUntilItMovesPastTheSlop() {
        #expect(M.axis(dx: 0, dy: 0) == nil)
        #expect(M.axis(dx: 6, dy: -7) == nil)
        #expect(M.axis(dx: -30, dy: 8) == .horizontal)
        #expect(M.axis(dx: 25, dy: 4) == .horizontal)
        #expect(M.axis(dx: 5, dy: 40) == .down)
        #expect(M.axis(dx: 3, dy: -40) == .up)
        #expect(M.axis(dx: 20, dy: 20) == .down, "a diagonal down is a pull to close")
    }

    // MARK: Swiping between pages

    @Test func aReleasedSwipeCutsToTheNextOrPreviousPage() {
        let w = 400.0
        // slow drag released past the commit
        #expect(M.pageDecision(dx: -70, predictedDx: -75, width: w, index: 1, count: 5) == .right)
        #expect(M.pageDecision(dx: 80, predictedDx: 80, width: w, index: 1, count: 5) == .left)
        // short drag but flung
        #expect(M.pageDecision(dx: -25, predictedDx: -260, width: w, index: 1, count: 5) == .right)
        // not far enough: the same page carries on
        #expect(M.pageDecision(dx: -30, predictedDx: -40, width: w, index: 1, count: 5) == nil)
        // far but flung back the other way
        #expect(M.pageDecision(dx: -180, predictedDx: -20, width: w, index: 1, count: 5) == nil)
        // no page there
        #expect(M.pageDecision(dx: 200, predictedDx: 300, width: w, index: 0, count: 5) == nil)
        #expect(M.pageDecision(dx: -200, predictedDx: -300, width: w, index: 4, count: 5) == nil)
        #expect(M.pageDecision(dx: -200, predictedDx: -300, width: 0, index: 1, count: 5) == nil)
    }

    // MARK: Pull down to close

    @Test func pullingDownClosesPastAThresholdOrWithAFling() {
        let h = 800.0
        #expect(M.dismissProgress(dy: 0, height: h) == 0)
        #expect(M.dismissProgress(dy: 200, height: h) == 0.5)
        #expect(M.dismissProgress(dy: 2000, height: h) == 1)
        #expect(M.dismissProgress(dy: -50, height: h) == 0, "upwards never closes")
        #expect(M.shouldDismiss(dy: 160, predictedDy: 170, height: h))
        #expect(M.shouldDismiss(dy: 40, predictedDy: 400, height: h), "a fling")
        #expect(!M.shouldDismiss(dy: 60, predictedDy: 70, height: h))
        #expect(!M.shouldDismiss(dy: 200, predictedDy: 20, height: h), "pushed back up")
        #expect(!M.shouldDismiss(dy: 4, predictedDy: 400, height: h), "inside the slop")
    }
}
