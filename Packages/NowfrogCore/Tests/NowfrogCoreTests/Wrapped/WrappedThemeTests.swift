import Foundation
import Testing
@testable import NowfrogCore

/// The yearly themes: one per year, kept forever; lines written from the numbers (variants by value).
@Suite struct WrappedThemeTests {
    func fullYear(year: Int = 2026) -> WrappedYear {
        var y = WrappedYear(year: year)
        y.tv = .init(episodes: 412, minutes: 412 * 30, shows: 18, top: WrappedRanked(name: "The Bear", count: 40, minutes: 1200))
        y.movies = .init(films: 57, minutes: 57 * 110, topDirector: WrappedRanked(name: "Christopher Nolan", count: 4, minutes: 600),
                         topGenre: WrappedRanked(name: "Drama", count: 20), favourite: "Oppenheimer")
        y.music = .init(minutes: 30_000, plays: 9000, tracks: 1200, artists: 300,
                        topTrack: WrappedRanked(name: "Song A", detail: "Artist One", count: 88, minutes: 300),
                        topArtist: WrappedRanked(name: "Artist One", count: 400, minutes: 2000),
                        soundtrack: [WrappedTrack(id: "a", title: "Song A", artists: ["Artist One"], durationSec: 200)])
        y.books = .init(finished: 14, pages: 4200, longest: WrappedRanked(name: "Middlemarch", count: 880),
                        topAuthor: WrappedRanked(name: "George Eliot", count: 2))
        y.games = .init(minutes: 6000, sessions: 120, games: 9, top: WrappedRanked(name: "Zelda", count: 60, minutes: 3000))
        y.months = [100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 1100, 5000]
        y.life = .init(remindersCompleted: 230, counted: 1500, countersUsed: 4, topCounter: WrappedRanked(name: "Coffee", count: 900),
                       presence: [WrappedGrowth(platform: "Instagram", metric: "Followers", from: 100, to: 160)])
        y.words = .init(notes: 80, voiceMemos: 12, voiceMinutes: 40, articlesRead: 600)
        y.world = .init(postsPublished: 45, itemsSold: 31)
        y.photos = .init(photos: 4000, videos: 212, videoMinutes: 95, busiestMonth: 8, busiestMonthCount: 900,
                         busiestDay: "\(year)-08-14", busiestDayCount: 140, places: 37,
                         people: [WrappedRanked(name: "Giulia", count: 600)], mosaic: ["p1", "p2"])
        return y
    }

    @Test func the2026ThemeIsImpressionismAndStaysAvailable() {
        let t = WrappedThemes.theme(forYear: 2026)
        #expect(t.id == "2026-impressionism")
        #expect(t.name == "Impressionism")
        #expect(WrappedThemes.theme(id: "2026-impressionism")?.id == t.id)
        #expect(WrappedThemes.theme(id: "unknown") == nil)
        // a year before the first one (never offered) still gets a theme: the first
        #expect(WrappedThemes.theme(forYear: 2019).id == WrappedThemes.all.first?.id)
    }

    @Test func everyPageHasAPublicDomainPaintingWithItsCredit() {
        let t = WrappedThemes.theme(forYear: 2026)
        for page in WrappedPage.allCases {
            let p = t.painting(for: page)
            #expect(!p.asset.isEmpty && !p.title.isEmpty && !p.artist.isEmpty && !p.year.isEmpty)
            #expect((0...1).contains(p.focusX) && (0...1).contains(p.focusY))
        }
        #expect(t.painting(for: .opening).title == "Impression, Sunrise")
        #expect(t.painting(for: .opening).artist == "Claude Monet")
        #expect(t.painting(for: .tv).artist == "Gustave Caillebotte")
        #expect(t.painting(for: .books).artist == "Mary Cassatt")
    }

    @Test func everyPageOfAFullYearGetsALineWithItsNumbers() {
        let y = fullYear()
        let t = WrappedThemes.theme(forYear: 2026)
        let pages = WrappedPages.pages(for: y)
        #expect(pages == WrappedPage.allCases)
        let lines = WrappedPages.lines(for: y, theme: t)
        #expect(Set(lines.keys) == Set(pages.map(\.rawValue)))
        for (_, line) in lines {
            #expect(!line.headline.isEmpty && !line.detail.isEmpty && !line.eyebrow.isEmpty)
        }
        #expect(lines["opening"]?.headline == "Your 2026, painted.")
        #expect(lines["tv"]?.headline == "412 episodes")
        #expect(lines["tv"]?.detail.contains("The Bear") == true)
        #expect(lines["movies"]?.headline == "57 films")
        #expect(lines["movies"]?.detail.contains("Christopher Nolan") == true)
        #expect(lines["music"]?.headline == "500 hours of music")
        #expect(lines["music"]?.detail.contains("Song A") == true)
        #expect(lines["books"]?.headline == "14 books")
        #expect(lines["books"]?.detail.contains("4,200 pages") == true)
        #expect(lines["games"]?.headline == "100 hours played")
        #expect(lines["busiestMonth"]?.headline == "December")
        #expect(lines["lifeAdmin"]?.headline == "230 reminders done")
        #expect(lines["words"]?.detail.contains("600 articles") == true)
        #expect(lines["world"]?.headline == "45 posts published")
        #expect(lines["world"]?.detail.contains("31 items sold") == true)
    }

    @Test func linesChangeWithTheNumbers() {
        let t = WrappedThemes.theme(forYear: 2026)
        var small = WrappedYear(year: 2026)
        small.tv = .init(episodes: 1, minutes: 30, shows: 1, top: WrappedRanked(name: "Solo", count: 1, minutes: 30))
        small.books = .init(finished: 1, pages: 150, longest: WrappedRanked(name: "Thin", count: 150), topAuthor: nil)
        small.games = .init(minutes: 45, sessions: 1, games: 1, top: WrappedRanked(name: "G", count: 1, minutes: 45))
        let big = fullYear()
        let s = WrappedPages.lines(for: small, theme: t)
        let b = WrappedPages.lines(for: big, theme: t)
        #expect(s["tv"]?.headline == "1 episode")
        #expect(s["books"]?.headline == "1 book")
        #expect(s["games"]?.headline == "45 minutes played")
        #expect(s["tv"]?.detail != b["tv"]?.detail)
        #expect(s["books"]?.detail != b["books"]?.detail)
        #expect(s["games"]?.detail != b["games"]?.detail)
    }

    @Test func theSummaryCardShowsTheHeadlinesOnly() {
        let rows = WrappedSummary.rows(fullYear())
        #expect(rows.first == WrappedSummary.Row(label: "Hours of stories", value: "516"))
        #expect(rows.contains(WrappedSummary.Row(label: "Top show", value: "The Bear")))
        #expect(rows.contains(WrappedSummary.Row(label: "Top song", value: "Song A")))
        #expect(rows.contains(WrappedSummary.Row(label: "Books", value: "14")))
        #expect(rows.contains(WrappedSummary.Row(label: "Top game", value: "Zelda")))
        #expect(rows.count <= 6)
        #expect(WrappedSummary.rows(WrappedYear(year: 2026)).isEmpty)
    }

    @Test func formatsNumbersAndTimeInEnglish() {
        #expect(WrappedFormat.number(1234567) == "1,234,567")
        #expect(WrappedFormat.number(-1200) == "-1,200")
        #expect(WrappedFormat.number(12) == "12")
        #expect(WrappedFormat.duration(45) == "45 minutes")
        #expect(WrappedFormat.duration(1) == "1 minute")
        #expect(WrappedFormat.duration(60) == "1 hour")
        #expect(WrappedFormat.duration(150) == "3 hours")
        #expect(WrappedFormat.duration(60_000) == "1,000 hours")
        #expect(WrappedFormat.plural(1, "book") == "1 book")
        #expect(WrappedFormat.plural(2, "book") == "2 books")
        #expect(WrappedFormat.plural(3, "story", "stories") == "3 stories")
        #expect(WrappedFormat.month(12) == "December")
    }
}
