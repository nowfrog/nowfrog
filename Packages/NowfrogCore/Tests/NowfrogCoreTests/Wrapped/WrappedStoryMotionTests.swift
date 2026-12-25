import Foundation
import Testing
@testable import NowfrogCore

/// The story player's touches and page set: taps, holds, swipes between pages with the cube, pull down to close.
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

    @Test func theDragFollowsTheFingerAndStretchesPastTheEnds() {
        #expect(M.pageOffset(dx: -120, index: 2, count: 5) == -120)
        #expect(M.pageOffset(dx: 120, index: 2, count: 5) == 120)
        #expect(M.pageOffset(dx: 90, index: 0, count: 5) == 30, "nothing before the first page: a third")
        #expect(M.pageOffset(dx: -90, index: 4, count: 5) == -30, "nothing after the last page: a third")
        #expect(M.pageOffset(dx: -90, index: 0, count: 1) == -30)
    }

    @Test func aSwipeTurnsThePageWhenItEndsPastAQuarter() {
        let w = 400.0
        // slow drag released past a quarter
        #expect(M.pageDecision(dx: -120, predictedDx: -125, width: w, index: 1, count: 5) == .right)
        #expect(M.pageDecision(dx: 130, predictedDx: 130, width: w, index: 1, count: 5) == .left)
        // short drag but flung
        #expect(M.pageDecision(dx: -40, predictedDx: -260, width: w, index: 1, count: 5) == .right)
        // not far enough: snaps back
        #expect(M.pageDecision(dx: -60, predictedDx: -70, width: w, index: 1, count: 5) == nil)
        // far but flung back the other way: snaps back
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

    // MARK: The cube

    @Test func theCubeTurnsEachFaceAroundTheSharedEdge() {
        let current = M.cube(position: 0)
        #expect(current.angle == 0 && current.offset == 0 && current.visible && current.shade == 0)

        // halfway to the next page: the current face swings back on its trailing edge, the next on its leading one
        let leaving = M.cube(position: -0.5)
        let coming = M.cube(position: 0.5)
        #expect(leaving.angle == -45 && !leaving.anchorLeading && leaving.offset == -0.5)
        #expect(coming.angle == 45 && coming.anchorLeading && coming.offset == 0.5)
        #expect(leaving.shade == coming.shade && leaving.shade > 0)

        // a whole page away: edge on, not drawn
        #expect(!M.cube(position: 1).visible)
        #expect(!M.cube(position: -1).visible)
        #expect(M.cube(position: 3).angle == 90, "clamped")
    }

    @Test func reduceMotionCrossfadesInstead() {
        #expect(M.fade(position: 0) == 1)
        #expect(M.fade(position: 0.25) == 0.75)
        #expect(M.fade(position: -1) == 0)
        #expect(M.fade(position: 2) == 0)
    }
}
