import Testing
@testable import NowfrogCore

/// Content and corner elements stay clear of the widget's rounded border on every family, with the system content
/// margins on or off.
@Suite struct WidgetInsetsTests {
    let home = WidgetInsets.Family.allCases.filter(\.isHome)

    @Test func everyHomeSizeKeepsSixteenToTwentyPointsFromTheEdges() {
        for f in home {
            #expect((16...20).contains(WidgetInsets.minimum(f)), "\(f)")
        }
        #expect(WidgetInsets.minimum(.small) == 16)
        #expect(WidgetInsets.minimum(.medium) == 16)
        #expect(WidgetInsets.minimum(.large) == 18)
        #expect(WidgetInsets.minimum(.extraLargePortrait) == 20)
    }

    @Test func cornerElementsClearTheRoundedBorder() {
        for f in home {
            let clearance = WidgetInsets.cornerClearance(inset: WidgetInsets.minimum(f), radius: WidgetInsets.cornerRadius(f))
            #expect(clearance >= WidgetInsets.minimumCornerClearance, "\(f): \(clearance)")
        }
        // the old insets (8 pt for the due pill, 12–14 pt for the content) sat almost on the curve
        #expect(WidgetInsets.cornerClearance(inset: 8, radius: 23) < 3)
        #expect(WidgetInsets.cornerClearance(inset: 12, radius: 23) < WidgetInsets.minimumCornerClearance)
        #expect(WidgetInsets.cornerClearance(inset: 14, radius: 24) < WidgetInsets.minimumCornerClearance)
    }

    @Test func clearanceIsTheEdgeDistancePastTheCurve() {
        #expect(WidgetInsets.cornerClearance(inset: 30, radius: 23) == 30)
        #expect(WidgetInsets.cornerClearance(inset: 23, radius: 23) == 23)
        #expect(WidgetInsets.cornerClearance(inset: 10, radius: 0) == 10)
        // at the corner itself a point is (√2 − 1)·r past the curve, i.e. outside it
        #expect(WidgetInsets.cornerClearance(inset: 0, radius: 10) < 0)
    }

    @Test func withSystemMarginsTheViewOnlyAddsWhatIsMissing() {
        #expect(WidgetInsets.padding(.small, systemMargin: 16, marginsApplied: true) == 0)
        #expect(WidgetInsets.padding(.medium, systemMargin: 11, marginsApplied: true) == 5)
        #expect(WidgetInsets.padding(.large, systemMargin: 16, marginsApplied: true) == 2)
        #expect(WidgetInsets.padding(.extraLargePortrait, systemMargin: 16, marginsApplied: true) == 4)
        #expect(WidgetInsets.padding(.extraLargePortrait, systemMargin: 24, marginsApplied: true) == 0)
        for f in home {
            for system in [0.0, 11, 16, 24] {
                #expect(WidgetInsets.edge(f, systemMargin: system, marginsApplied: true) == max(system, WidgetInsets.minimum(f)))
            }
        }
    }

    @Test func fullBleedPagesInsetByTheLargerOfTheSystemMarginAndTheMinimum() {
        for f in home {
            #expect(WidgetInsets.padding(f, systemMargin: 0, marginsApplied: false) == WidgetInsets.minimum(f))
            #expect(WidgetInsets.padding(f, systemMargin: 24, marginsApplied: false) == 24)
            #expect(WidgetInsets.edge(f, systemMargin: 16, marginsApplied: false) == max(16, WidgetInsets.minimum(f)))
        }
        #expect(WidgetInsets.padding(.small, systemMargin: -3, marginsApplied: false) == 16)
    }

    @Test func lockScreenFamiliesKeepTheSystemMarginsOnly() {
        #expect(WidgetInsets.minimum(.accessory) == 0)
        #expect(WidgetInsets.padding(.accessory, systemMargin: 8, marginsApplied: true) == 0)
        #expect(WidgetInsets.padding(.accessory, systemMargin: 8, marginsApplied: false) == 0)
    }

    @Test func hudBracketsFollowTheCornerOutsideTheContent() {
        for f in home {
            #expect(WidgetInsets.decorationInset < WidgetInsets.minimum(f), "\(f)")
            let r = WidgetInsets.concentricRadius(f, inset: WidgetInsets.decorationInset)
            #expect(r > 0, "\(f)")
            // a straight piece of each arm shows past the curve
            #expect(WidgetInsets.decorationArm > WidgetInsets.decorationInset + r + 4, "\(f)")
        }
        #expect(WidgetInsets.concentricRadius(.small, inset: 30) == 0)
    }
}
