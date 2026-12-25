import Foundation
import Testing
@testable import NowfrogCore

/// The widget themes' registry (ids, order, default, the app setting and the per-widget choice), their words and
/// colours, Aurora's sky by the hour and the Impressionist painting of the day.
@Suite struct WidgetThemesTests {
    @Test func theNineThemesComeFirstLiquidGlassByDefault() {
        #expect(WidgetThemes.current.map(\.id) == [.liquidGlass, .cyberpunk, .notebook, .terminal, .swiss, .pixel, .aurora,
                                                   .impressionist, .eink])
        #expect(WidgetThemes.legacy.map(\.id) == [.classic, .minimal, .poster])
        #expect(WidgetThemes.defaultTheme == .liquidGlass)
        #expect(Set(WidgetThemes.all.map(\.name)).count == WidgetThemes.all.count)
        for t in WidgetThemes.all {
            #expect(!t.name.isEmpty && !t.summary.isEmpty, "\(t.id)")
        }
    }

    @Test func storedIdsNeverChange() {
        // raw values live in widget configurations and the app setting
        #expect(WidgetThemeID.allCases.map(\.rawValue) == ["liquidGlass", "cyberpunk", "notebook", "terminal", "swiss", "pixel",
                                                          "aurora", "impressionist", "eink", "classic", "minimal", "poster"])
        #expect(WidgetThemes.theme(id: "terminal") == .terminal)
        #expect(WidgetThemes.theme(id: "") == nil)
        #expect(WidgetThemes.theme(id: "vaporwave") == nil)
        #expect(WidgetThemes.theme(id: nil) == nil)
    }

    @Test func aWidgetsOwnChoiceBeatsTheAppDefault() {
        #expect(WidgetThemes.resolve(widget: .pixel, appDefault: "notebook") == .pixel)
        #expect(WidgetThemes.resolve(widget: nil, appDefault: "notebook") == .notebook)
        #expect(WidgetThemes.resolve(widget: nil, appDefault: nil) == .liquidGlass)
        #expect(WidgetThemes.resolve(widget: nil, appDefault: "gone") == .liquidGlass)
    }

    @Test func eachThemeWritesItsOwnLabels() {
        #expect(WidgetThemes.kicker("Up next", .cyberpunk) == "// up_next")
        #expect(WidgetThemes.kicker("Up next", .terminal) == "$ up_next")
        #expect(WidgetThemes.kicker("Up next", .pixel) == "> UP NEXT")
        #expect(WidgetThemes.kicker("Up next", .notebook) == "Up next")
        #expect(WidgetThemes.kicker("Up next", .liquidGlass) == "UP NEXT")
        #expect(WidgetThemes.tag("Today", .cyberpunk) == "TODAY")
        #expect(WidgetThemes.tag("Today", .terminal) == "today")
        #expect(WidgetThemes.tag("Today", .swiss) == "Today")
        #expect(WidgetThemes.count(3, .cyberpunk) == "03")
        #expect(WidgetThemes.count(3, .terminal) == "03")
        #expect(WidgetThemes.count(3, .liquidGlass) == "3")
        #expect(WidgetThemes.count(12, .pixel) == "12")
        #expect(WidgetThemes.title("Dune", .pixel) == "DUNE")
        #expect(WidgetThemes.title("Dune", .eink) == "Dune")
        #expect(WidgetThemes.prompt("All clear", .terminal) == "> all clear")
        #expect(WidgetThemes.prompt("All clear", .swiss) == "All clear")
        #expect(WidgetThemes.path("reminders", title: "Reminders", .cyberpunk) == "nowfrog://reminders")
        #expect(WidgetThemes.path("reminders", title: "Reminders", .terminal) == "~/reminders")
        #expect(WidgetThemes.path("reminders", title: "Reminders", .notebook) == "Reminders")
    }

    @Test func textOnlyAndPosterAreTraitsNotSpecialCases() {
        let textOnly = WidgetThemes.all.filter(\.traits.textOnly).map(\.id)
        #expect(textOnly == [.eink, .minimal])
        #expect(WidgetThemes.all.filter(\.traits.posterLayout).map(\.id) == [.poster])
        #expect(WidgetThemes.all.filter(\.traits.changesByHour).map(\.id) == [.aurora])
        #expect(WidgetThemes.all.filter(\.traits.pixelIcons).map(\.id) == [.pixel])
        // the light pages are the paper ones
        #expect(Set(WidgetThemes.all.filter(\.traits.lightPage).map(\.id)) == [.notebook, .swiss, .eink, .minimal])
    }

    @Test func textStaysLegibleOnEveryThemesPage() {
        for t in WidgetThemes.all {
            let p = t.palette
            #expect(WidgetThemePalette.contrast(p.primary, p.background) >= 7, "\(t.id) primary")
            #expect(WidgetThemePalette.contrast(p.secondary, p.background) >= 4.5, "\(t.id) secondary")
            #expect(WidgetThemePalette.contrast(p.accent, p.background) >= 3, "\(t.id) accent")
            #expect(WidgetThemePalette.contrast(p.warn, p.background) >= 3, "\(t.id) warn")
            // light pages have dark ink, dark pages light ink
            let lightPage = WidgetThemePalette.luminance(p.background) > 0.5
            #expect(lightPage == t.traits.lightPage, "\(t.id)")
        }
        #expect(WidgetThemePalette.contrast(0x000000, 0xFFFFFF) > 20.9)
        #expect(WidgetThemePalette.contrast(0x777777, 0x777777) == 1)
    }

    @Test func theFontsAreBundledOFLAndCredited() {
        #expect(WidgetThemes.fonts.count == 3)
        for f in WidgetThemes.fonts {
            #expect(f.license == "SIL Open Font License 1.1")
            #expect(f.file.hasSuffix(".ttf") && f.licenseFile.hasSuffix("-OFL.txt"))
            #expect(!f.author.isEmpty && f.url.hasPrefix("https://"))
        }
        #expect(WidgetThemes.fonts(for: .notebook).map(\.family) == ["Patrick Hand"])
        #expect(WidgetThemes.fonts(for: .terminal).map(\.family) == ["VT323"])
        #expect(Set(WidgetThemes.fonts(for: .pixel).map(\.family)) == ["Press Start 2P", "VT323"])
        #expect(WidgetThemes.fonts(for: .liquidGlass).isEmpty)
    }

    // MARK: Aurora

    @Test func auroraHitsItsKeyframesAndBlendsBetweenThem() {
        #expect(WidgetAurora.stops(hour: 0) == WidgetAurora.keyframes[0].stops)
        #expect(WidgetAurora.stops(hour: 13) == WidgetAurora.keyframes[4].stops)
        #expect(WidgetAurora.stops(hour: 24) == WidgetAurora.stops(hour: 0))
        #expect(WidgetAurora.stops(hour: -1) == WidgetAurora.stops(hour: 23))
        // halfway between noon (13) and golden hour (17)
        let mid = WidgetAurora.stops(hour: 15)
        #expect(mid.top == WidgetAurora.mix(0x1C5BB8, 0x6A3C8C, 0.5))
        #expect(WidgetAurora.mix(0x000000, 0xFFFFFF, 0.5) == 0x808080)
        #expect(WidgetAurora.mix(0x102030, 0x405060, 0) == 0x102030)
        #expect(WidgetAurora.mix(0x102030, 0x405060, 2) == 0x405060)
        // the night wraps back to midnight
        #expect(WidgetAurora.stops(hour: 23.9).top != WidgetAurora.keyframes[7].stops.top)
    }

    @Test func auroraChangesThroughTheDaySmoothly() {
        var previous = WidgetAurora.stops(hour: 0)
        var distinct = Set<UInt32>()
        for step in 1...96 {
            let s = WidgetAurora.stops(hour: Double(step) / 4)
            distinct.insert(s.middle)
            // a quarter of an hour never jumps by more than a few steps per channel
            for (a, b) in zip(previous.all, s.all) {
                for shift: UInt32 in [16, 8, 0] {
                    #expect(abs(Int((a >> shift) & 0xff) - Int((b >> shift) & 0xff)) <= 24)
                }
            }
            previous = s
        }
        #expect(distinct.count > 40)
    }

    @Test func whiteTextReadsOnTheAuroraSkyAllDay() {
        for h in 0..<24 {
            for c in WidgetAurora.stops(hour: Double(h)).all {
                #expect(WidgetThemePalette.contrast(0xFFFFFF, c) >= 3, "\(h)h \(String(c, radix: 16))")
            }
        }
    }

    @Test func auroraTimelinesGetAnEntryEveryHour() throws {
        let cal = calendar("Europe/Rome")
        let now = at(2026, 12, 8, 10, 25)
        let event = at(2026, 12, 8, 14, 30)
        let dates = WidgetAurora.hourlyDates([now, event], now: now, calendar: cal, hours: 6)
        #expect(dates.first == now)
        #expect(dates.contains(event))
        #expect(dates.contains(at(2026, 12, 8, 11, 0)) && dates.contains(at(2026, 12, 8, 16, 0)))
        #expect(!dates.contains(at(2026, 12, 8, 17, 0)))
        #expect(dates == dates.sorted() && Set(dates).count == dates.count)
        #expect(WidgetAurora.hourlyDates([], now: now, calendar: cal, hours: 1) == [now, at(2026, 12, 8, 11, 0)])
    }

    // MARK: Impressionist

    @Test func impressionistShowsOneOfThisYearsPaintingsAllDay() throws {
        let cal = calendar("Europe/Rome")
        let all = WidgetImpressionist.paintings(year: 2026)
        #expect(all.count == Set(all.map(\.asset)).count && all.count >= 5)
        let morning = try #require(WidgetImpressionist.painting(on: at(2026, 12, 8, 8, 0), calendar: cal))
        let evening = try #require(WidgetImpressionist.painting(on: at(2026, 12, 8, 23, 0), calendar: cal))
        let tomorrow = try #require(WidgetImpressionist.painting(on: at(2026, 12, 9, 8, 0), calendar: cal))
        #expect(morning == evening)
        #expect(morning != tomorrow)
        #expect(all.contains(morning))
        #expect(WidgetImpressionist.assetName(morning) == "widget-" + morning.asset)
        #expect(WidgetImpressionist.painting(on: at(2026, 1, 1, 9, 0), calendar: cal) == all.first)
    }
}
