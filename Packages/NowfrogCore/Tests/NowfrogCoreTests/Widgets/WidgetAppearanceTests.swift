import Foundation
import Testing
@testable import NowfrogCore

/// The themes' Light and Dark Mode palettes, the Impressionist veil, the type metrics that keep long names fitting in
/// the wide faces, and the labels that shorten before their values.
@Suite struct WidgetAppearanceTests {
    @Test func theLightAndGlassThemesFollowTheSystemTheScreenOnesStayDark() {
        let following = WidgetThemeID.allCases.filter(WidgetThemes.followsAppearance)
        #expect(Set(following) == [.liquidGlass, .classic, .minimal, .swiss, .notebook, .eink])
        for id in [WidgetThemeID.cyberpunk, .terminal, .pixel, .aurora, .impressionist, .poster] {
            #expect(WidgetThemes.palette(id, .light) == WidgetThemes.palette(id, .dark), "\(id)")
            #expect(!WidgetThemes.isLightPage(id, .light), "\(id) is dark in Light Mode too")
        }
        for id in following {
            #expect(WidgetThemes.palette(id, .light) != WidgetThemes.palette(id, .dark), "\(id)")
            #expect(WidgetThemes.isLightPage(id, .light), "\(id)")
            #expect(!WidgetThemes.isLightPage(id, .dark), "\(id)")
        }
    }

    @Test func theBasePaletteIsTheOneOfTheBaseAppearance() {
        for t in WidgetThemes.all {
            #expect(WidgetThemes.palette(t.id, WidgetThemes.baseAppearance(t.id)) == t.palette, "\(t.id)")
        }
        #expect(WidgetThemes.baseAppearance(.liquidGlass) == .dark)
        #expect(WidgetThemes.baseAppearance(.swiss) == .light)
    }

    @Test func everyTextColourKeepsAAContrastInBothAppearances() {
        for id in WidgetThemeID.allCases {
            for a in WidgetAppearance.allCases {
                let p = WidgetThemes.palette(id, a)
                #expect(WidgetThemePalette.contrast(p.primary, p.background) >= 7, "\(id) \(a) primary")
                for (name, c) in WidgetThemes.textColors(p) {
                    #expect(WidgetThemePalette.contrast(c, p.background) >= 4.5,
                            "\(id) \(a) \(name) \(WidgetThemePalette.contrast(c, p.background))")
                }
                // the page is as light as the appearance says
                let light = WidgetThemePalette.luminance(p.background) > 0.5
                #expect(light == WidgetThemes.isLightPage(id, a), "\(id) \(a)")
            }
        }
    }

    @Test func theDarkVariantsAreWhatWasAskedFor() {
        // Swiss inverted: white type, red kept
        let swiss = WidgetThemes.palette(.swiss, .dark)
        #expect(WidgetThemePalette.luminance(swiss.background) < 0.01 && swiss.primary == 0xFFFFFF)
        #expect((swiss.accent >> 16) & 0xff == 0xff && (swiss.accent >> 8) & 0xff < 0x60)
        // E-ink: light grey on near-black, still no colour
        let eink = WidgetThemes.palette(.eink, .dark)
        for c in [eink.background, eink.primary, eink.secondary, eink.tertiary, eink.accent] {
            #expect(c >> 16 == (c >> 8) & 0xff && c & 0xff == (c >> 8) & 0xff, "grey")
        }
        #expect(eink.primary != 0xFFFFFF && WidgetThemePalette.luminance(eink.background) < 0.01)
        // Notebook: dark paper, light ink
        let notebook = WidgetThemes.palette(.notebook, .dark)
        #expect(WidgetThemePalette.luminance(notebook.background) < 0.05)
        #expect(WidgetThemePalette.luminance(notebook.primary) > 0.7)
    }

    @Test func impressionistDarkensItsVeilInDarkMode() {
        let light = WidgetThemes.veil(.impressionist, .light), dark = WidgetThemes.veil(.impressionist, .dark)
        #expect(light.count == 3 && dark.count == 3)
        for i in 0..<3 { #expect(dark[i] > light[i]) }
        // darker towards the bottom, where the text sits
        #expect(dark == dark.sorted() && light == light.sorted())
        #expect(dark.allSatisfy { $0 < 1 })
    }

    @Test func longNamesTakeAboutTheSameRoomInEveryTheme() {
        let names = ["The Lord of the Rings: The Rings of Power", "Xenoblade Chronicles 2: Torna – The Golden Country",
                     "Riunione di dipartimento: revisione del piano triennale"]
        for name in names {
            let system = WidgetThemes.estimatedWidth(name, size: 18, .liquidGlass, .headline)
            for id in WidgetThemeID.allCases {
                let w = WidgetThemes.estimatedWidth(name, size: 18, id, .headline)
                #expect(w <= system * 1.12, "\(id) runs \(w / system)× wider")
                #expect(w >= system * 0.6, "\(id) is too small to read")
            }
        }
        // the wide faces are tamed for names, not for numbers
        #expect(WidgetThemes.sizeScale(.cyberpunk, .headline) < WidgetThemes.sizeScale(.cyberpunk, .display))
        #expect(WidgetThemes.sizeScale(.pixel, .headline) < WidgetThemes.sizeScale(.pixel, .display))
        #expect(WidgetThemes.sizeScale(.liquidGlass, .headline) == 1)
    }

    @Test func estimatedLinesGrowWithTheText() {
        let short = WidgetThemes.estimatedLines("Dune", width: 126, size: 18, .liquidGlass, .headline)
        let long = WidgetThemes.estimatedLines("The Lord of the Rings: The Rings of Power", width: 126, size: 18,
                                                .liquidGlass, .headline)
        #expect(short == 1)
        #expect(long >= 3)
        #expect(WidgetThemes.estimatedLines("", width: 100, size: 12, .pixel, .title) == 0)
        // the same name needs no more lines in Pixel than in the system font
        #expect(WidgetThemes.estimatedLines("The Lord of the Rings: The Rings of Power", width: 126, size: 18, .pixel,
                                            .headline) <= long)
    }

    @Test func lineHeightsFollowTheFaces() {
        #expect(WidgetThemes.estimatedLineHeight(size: 17.5, .liquidGlass, .title) == 21)
        // Patrick Hand is set larger and runs taller; VT323 is set larger at one em
        #expect(WidgetThemes.estimatedLineHeight(size: 17.5, .notebook, .title) > 21)
        #expect(WidgetThemes.estimatedLineHeight(size: 17.5, .terminal, .title) == 23)
        for id in WidgetThemeID.allCases {
            let h = WidgetThemes.estimatedLineHeight(size: 15, id, .title)
            #expect(h >= 15 && h <= 25, "\(id) \(h)")
        }
    }

    @Test func theLongestWordSetsTheCaptionSize() {
        #expect(WidgetLabels.longestWord("Xenoblade Chronicles 2: Torna – The Golden Country") == "Chronicles")
        #expect(WidgetLabels.longestWord("Everything Everywhere All at Once") == "Everything")
        #expect(WidgetLabels.longestWord("Andor") == "Andor")
        #expect(WidgetLabels.longestWord("") == "")
    }

    @Test func labelsShortenToTheirValue() {
        #expect(WidgetLabels.variants("Reading · 42%") == ["Reading · 42%", "42%"])
        #expect(WidgetLabels.variants("Next up · Tonight's pick") == ["Next up · Tonight's pick", "Next up"])
        #expect(WidgetLabels.variants("Tonight's pick") == ["Tonight's pick", "Tonight"])
        #expect(WidgetLabels.variants("Up next") == ["Up next"])
        #expect(WidgetLabels.variants("Last played") == ["Last played", "Played"])
        for label in ["Reading · 42%", "Up next", "Next up · Playing", "Make the frog happy"] {
            let v = WidgetLabels.variants(label)
            #expect(v.first == label && Set(v).count == v.count && !v.contains(""))
            #expect(v == v.sorted { $0.count > $1.count }, "longest first")
        }
        #expect(WidgetLabels.pair("Coffee", "3/8") == ["Coffee · 3/8", "3/8"])
        #expect(WidgetLabels.pair("", "3/8") == ["3/8"])
    }
}
