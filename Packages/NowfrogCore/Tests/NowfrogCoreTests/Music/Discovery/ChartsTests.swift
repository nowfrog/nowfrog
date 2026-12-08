import XCTest
@testable import NowfrogCore

/// SF core/music/charts.test.ts.
final class ChartsTests: XCTestCase {
    private func pl(_ id: String, _ title: String) -> RemotePlaylistSummary { RemotePlaylistSummary(id: id, title: title, subtitle: "YouTube Charts") }
    private func charts(_ ps: RemotePlaylistSummary...) -> Charts { Charts(playlists: ps, topArtists: []) }
    private lazy var italy = charts(pl("VLtrend", "Trending 20 Italy"), pl("VLdaily", "Daily Top Music Videos - Italy"),
                                    pl("VLtop", "Top 100 Music Videos Italy"))

    func testKnownItalianCharts() {
        XCTAssertEqual(ChartTitles.title("Top 100 Music Videos Italy", .IT, .it), "Top 100 video Italia")
        XCTAssertEqual(ChartTitles.title("Trending 20 Italy", .IT, .it), "Di tendenza in Italia")
        XCTAssertEqual(ChartTitles.title("Daily Top Music Videos - Italy", .IT, .it), "Top video del giorno in Italia")
    }

    func testWorldCharts() {
        XCTAssertEqual(ChartTitles.title("Top 100 Music Videos Global", .ZZ, .it), "Top 100 video Mondo")
        XCTAssertEqual(ChartTitles.title("Daily Top Music Videos - Global", .ZZ, .it), "Top video del giorno nel mondo")
        XCTAssertEqual(ChartTitles.title("Trending 20 Global", .ZZ, .it), "Di tendenza nel mondo")
    }

    func testUnknownTitleStays() {
        XCTAssertEqual(ChartTitles.title("Top Songs Italy", .IT, .it), "Top Songs Italy")
    }

    func testItalianTitlesKeepIds() {
        let all = ChartTitles.playlists(italy, nil, .it)
        XCTAssertEqual(all.map(\.id), ["VLtrend", "VLdaily", "VLtop"])
        XCTAssertEqual(all.map(\.title), ["Di tendenza in Italia", "Top video del giorno in Italia", "Top 100 video Italia"])
    }

    func testWorldTop100AppendedIfDifferent() {
        let world = charts(pl("VLwdaily", "Daily Top Music Videos - Global"), pl("VLwtop", "Top 100 Music Videos Global"))
        let all = ChartTitles.playlists(italy, world, .it)
        XCTAssertEqual(all.map(\.title), ["Di tendenza in Italia", "Top video del giorno in Italia", "Top 100 video Italia", "Top 100 video Mondo"])
        XCTAssertEqual(all[3].id, "VLwtop")
    }

    func testWorldTop100NotRepeated() {
        XCTAssertEqual(ChartTitles.playlists(italy, charts(pl("VLtop", "Top 100 Music Videos Global")), .it).count, 3)
    }

    func testNoDuplicates() {
        XCTAssertEqual(ChartTitles.playlists(charts(pl("VLa", "Trending 20 Italy"), pl("VLa", "Trending 20 Italy")), nil, .it).count, 1)
    }

    func testEnglishKeepsYouTubeTitles() {
        XCTAssertEqual(ChartTitles.title("Trending 20 Italy", .IT, .en), "Trending 20 Italy")
        XCTAssertEqual(ChartTitles.title("Top 100 Music Videos Global", .ZZ, .en), "Top 100 Music Videos Global")
        XCTAssertEqual(ChartTitles.playlists(charts(pl("VLtrend", "Trending 20 Italy")), nil, .en).map(\.title), ["Trending 20 Italy"])
    }
}
