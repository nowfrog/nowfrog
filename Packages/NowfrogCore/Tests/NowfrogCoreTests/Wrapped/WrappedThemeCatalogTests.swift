import Foundation
import Testing
@testable import NowfrogCore

/// The themes 2026–2035 (one per year, each with its own artworks in the asset catalog and credits), the cycle after
/// the last one, and no Wrapped before 2026.
@Suite struct WrappedThemeCatalogTests {
    static let expected: [(year: Int, id: String, name: String)] = [
        (2026, "2026-impressionism", "Impressionism"),
        (2027, "2027-futurism", "Futurism"),
        (2028, "2028-ukiyo-e", "Ukiyo-e"),
        (2029, "2029-post-impressionism", "Post-Impressionism"),
        (2030, "2030-baroque", "Baroque"),
        (2031, "2031-renaissance", "Renaissance"),
        (2032, "2032-romanticism", "Romanticism"),
        (2033, "2033-art-nouveau", "Art Nouveau"),
        (2034, "2034-flemish-masters", "Flemish Masters"),
        (2035, "2035-beyond-painting", "Beyond Painting"),
    ]

    /// The repository (this file is Packages/NowfrogCore/Tests/NowfrogCoreTests/Wrapped/…).
    static let repo: URL = {
        var u = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { u.deleteLastPathComponent() }
        return u
    }()
    static let catalog = repo.appendingPathComponent("App/Resources/Assets.xcassets/Wrapped")

    @Test func eachYearHasItsOwnTheme() {
        #expect(WrappedThemes.all.map(\.id) == Self.expected.map(\.id))
        for e in Self.expected {
            let t = WrappedThemes.theme(forYear: e.year)
            #expect(t.id == e.id, "year \(e.year)")
            #expect(t.year == e.year)
            #expect(t.name == e.name)
            #expect(WrappedThemes.theme(id: e.id)?.year == e.year)
            #expect(!t.tagline.isEmpty)
            #expect(t.coverLine(year: e.year).contains(String(e.year)))
        }
        #expect(Set(WrappedThemes.all.map(\.id)).count == WrappedThemes.all.count)
    }

    @Test func afterTheLastThemeTheYearsCycleThroughThemAll() {
        let all = WrappedThemes.all
        let last = all.last!.year
        #expect(last == 2035)
        // 2036 starts again from the first, 2037 the second, … every theme once per cycle
        for offset in 1...(all.count * 2 + 3) {
            let year = last + offset
            #expect(WrappedThemes.theme(forYear: year).id == all[(offset - 1) % all.count].id, "year \(year)")
        }
        #expect(WrappedThemes.theme(forYear: 2036).id == "2026-impressionism")
        #expect(WrappedThemes.theme(forYear: 2045).id == "2035-beyond-painting")
        #expect(WrappedThemes.theme(forYear: 2046).id == "2026-impressionism")
        // a year before the first (never offered, but a stray file) gets the first theme
        #expect(WrappedThemes.theme(forYear: 2019).id == "2026-impressionism")
    }

    @Test func aSnapshotKeepsTheThemeItWasMadeWith() {
        let s = WrappedSnapshot.make(WrappedYear(year: 2036), theme: WrappedThemes.theme(forYear: 2036), now: Date(), firstSavedAt: nil)
        #expect(WrappedThemes.theme(for: s).id == "2026-impressionism")
        var other = s
        other.themeId = "2030-baroque"
        #expect(WrappedThemes.theme(for: other).id == "2030-baroque")
    }

    @Test func everyThemeHasADifferentArtworkForEveryPage() {
        var everyAsset: [String] = []
        for t in WrappedThemes.all {
            let paintings = WrappedPage.allCases.map { t.painting(for: $0) }
            #expect(Set(paintings.map(\.asset)).count == WrappedPage.allCases.count, "\(t.id) repeats an artwork")
            for (page, p) in zip(WrappedPage.allCases, paintings) {
                #expect(p.asset.hasPrefix("wrapped-\(t.year)-"), "\(t.id) \(page): \(p.asset)")
                #expect(p.asset == p.asset.lowercased() && !p.asset.contains(" "))
                #expect(!p.title.isEmpty && !p.artist.isEmpty && !p.year.isEmpty, "\(t.id) \(page)")
                #expect((0...1).contains(p.focusX) && (0...1).contains(p.focusY), "\(t.id) \(page)")
            }
            everyAsset += paintings.map(\.asset)
        }
        #expect(Set(everyAsset).count == everyAsset.count)
    }

    @Test func everyArtworkIsInTheAssetCatalogAndCredited() throws {
        let fm = FileManager.default
        let credits = try String(contentsOf: Self.repo.appendingPathComponent("docs/wrapped/CREDITS.md"), encoding: .utf8)
        for t in WrappedThemes.all {
            #expect(credits.contains("(`\(t.id)`)"), "CREDITS.md has no section for \(t.id)")
            var bytes = 0
            for page in WrappedPage.allCases {
                let asset = t.painting(for: page).asset
                let set = Self.catalog.appendingPathComponent("\(asset).imageset")
                let contents = set.appendingPathComponent("Contents.json")
                guard let data = fm.contents(atPath: contents.path) else {
                    Issue.record("\(t.id) \(page): no \(asset).imageset in the asset catalog")
                    continue
                }
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let files = (json?["images"] as? [[String: Any]] ?? []).compactMap { $0["filename"] as? String }
                #expect(files == ["\(asset).jpg"], "\(asset): \(files)")
                let jpg = set.appendingPathComponent("\(asset).jpg")
                let size = (try? fm.attributesOfItem(atPath: jpg.path)[.size] as? Int) ?? nil
                #expect((size ?? 0) > 20_000, "\(asset).jpg missing or empty")
                bytes += size ?? 0
                // its credit row: the asset and its Wikimedia Commons page
                let row = credits.split(separator: "\n").first { $0.contains("`\(asset)`") }
                #expect(row?.contains("https://commons.wikimedia.org/wiki/File:") == true, "\(asset) not credited")
            }
            #expect(bytes < 6_500_000, "\(t.id): \(bytes) bytes of images")
        }
    }

    @Test func everyThemeWritesEveryPageWithItsNumbers() {
        for t in WrappedThemes.all {
            let y = WrappedThemeTests().fullYear(year: t.year)
            let lines = WrappedPages.lines(for: y, theme: t)
            #expect(Set(lines.keys) == Set(WrappedPage.allCases.map(\.rawValue)), "\(t.id)")
            for (page, line) in lines {
                #expect(!line.headline.isEmpty && !line.detail.isEmpty && !line.eyebrow.isEmpty, "\(t.id) \(page)")
            }
            #expect(lines["opening"]?.headline.contains(String(t.year)) == true, "\(t.id)")
            #expect(lines["tv"]?.headline == "412 episodes", "\(t.id)")
            #expect(lines["tv"]?.detail.contains("The Bear") == true, "\(t.id)")
            #expect(lines["movies"]?.headline == "57 films", "\(t.id)")
            #expect(lines["movies"]?.detail.contains("Christopher Nolan") == true, "\(t.id)")
            #expect(lines["music"]?.headline == "500 hours of music", "\(t.id)")
            #expect(lines["music"]?.detail.contains("Song A") == true, "\(t.id)")
            #expect(lines["books"]?.headline == "14 books", "\(t.id)")
            #expect(lines["books"]?.detail.contains("4,200 pages") == true, "\(t.id)")
            #expect(lines["games"]?.headline == "100 hours played", "\(t.id)")
            #expect(lines["games"]?.detail.contains("Zelda") == true, "\(t.id)")
            #expect(lines["busiestMonth"]?.headline == "December", "\(t.id)")
            #expect(lines["lifeAdmin"]?.headline == "230 reminders done", "\(t.id)")
            #expect(lines["words"]?.headline == "600 articles read", "\(t.id)")
            #expect(lines["world"]?.headline == "45 posts published", "\(t.id)")
            #expect(lines["world"]?.detail.contains("31 items sold") == true, "\(t.id)")
            #expect(lines["photos"]?.eyebrow == "Your year in pictures", "\(t.id)")
            #expect(lines["photos"]?.headline == "4,000 photos", "\(t.id)")
            #expect(lines["photos"]?.detail.contains("4,212") == true, "\(t.id)")
            #expect(lines["photos"]?.detail.contains("August") == true, "\(t.id)")
            #expect(lines["photos"]?.detail.contains("37 places") == true, "\(t.id)")
            // people are shown in the app only, never written into the lines (or the share card)
            for (_, line) in lines { #expect(!(line.eyebrow + line.headline + line.detail).contains("Giulia"), "\(t.id)") }
            #expect(lines["closing"]?.eyebrow == "That was \(t.year)", "\(t.id)")
        }
    }

    @Test func smallYearsReadDifferentlyInEveryTheme() {
        for t in WrappedThemes.all {
            var small = WrappedYear(year: t.year)
            small.tv = .init(episodes: 1, minutes: 30, shows: 1, top: WrappedRanked(name: "Solo", count: 1, minutes: 30))
            small.books = .init(finished: 1, pages: 150, longest: WrappedRanked(name: "Thin", count: 150), topAuthor: nil)
            small.games = .init(minutes: 45, sessions: 1, games: 1, top: WrappedRanked(name: "G", count: 1, minutes: 45))
            small.words = .init(notes: 3, voiceMemos: 0, voiceMinutes: 0, articlesRead: 0)
            small.world = .init(postsPublished: 0, itemsSold: 2)
            let s = WrappedPages.lines(for: small, theme: t)
            let b = WrappedPages.lines(for: WrappedThemeTests().fullYear(year: t.year), theme: t)
            #expect(s["tv"]?.headline == "1 episode", "\(t.id)")
            #expect(s["books"]?.headline == "1 book", "\(t.id)")
            #expect(s["games"]?.headline == "45 minutes played", "\(t.id)")
            #expect(s["words"]?.headline == "3 notes written", "\(t.id)")
            #expect(s["world"]?.headline == "2 items sold", "\(t.id)")
            var videosOnly = WrappedYear(year: t.year)
            videosOnly.photos = .init(photos: 0, videos: 3, videoMinutes: 4, busiestMonth: nil, busiestMonthCount: 0,
                                      busiestDay: nil, busiestDayCount: 0, places: 0, people: [], mosaic: [])
            let v = WrappedPages.lines(for: videosOnly, theme: t)
            #expect(v["photos"]?.headline == "3 videos", "\(t.id)")
            #expect(v["photos"]?.detail.isEmpty == false, "\(t.id)")
            for page in ["tv", "books", "games"] {
                #expect(s[page]?.detail != b[page]?.detail, "\(t.id) \(page)")
                #expect(s[page]?.detail.isEmpty == false, "\(t.id) \(page)")
            }
        }
    }

    @Test func themesLookDifferent() {
        let all = WrappedThemes.all
        #expect(Set(all.map(\.palette.accent)).count == all.count)
        #expect(Set(all.map(\.palette.background)).count == all.count)
        // no two themes share family and lettering
        let looks = all.map { "\($0.typeface.rawValue)|\($0.lettering.width.rawValue)|\($0.lettering.headlineWeight.rawValue)|\($0.lettering.italicHeadlines)|\($0.lettering.uppercaseHeadlines)" }
        #expect(Set(looks).count == all.count, "\(looks)")
        #expect(WrappedThemes.theme(forYear: 2026).lettering == .classic)
    }
}

/// No Wrapped before 2026 (nowfrog's first): neither the archive nor a year picker offer one.
@Suite struct WrappedFirstYearTests {
    let rome = RomeTime()

    @Test func theFirstWrappedYearIs2026() {
        #expect(WrappedAvailability.firstYear == 2026)
        #expect(WrappedThemes.all.first?.year == WrappedAvailability.firstYear)
    }

    @Test func theArchiveNeverOffersAYearBefore2026() {
        let cal = rome.calendar
        let years = WrappedAvailability.archiveYears(saved: [2019, 2025, 2026], withData: [2018, 2022, 2024, 2025, 2026, 2027],
                                                     now: rome.date(2027, 12, 2), calendar: cal)
        #expect(years == [2027, 2026])
        #expect(WrappedAvailability.archiveYears(saved: [2025], withData: [2023, 2024, 2025], now: rome.date(2026, 3, 1), calendar: cal).isEmpty)
        // in December 2026 the current one is the only one
        #expect(WrappedAvailability.archiveYears(saved: [], withData: [2021, 2026], now: rome.date(2026, 12, 1), calendar: cal) == [2026])
    }

    @Test func noYearBefore2026CanBeOpened() {
        #expect(!WrappedAvailability.isOffered(2025))
        #expect(!WrappedAvailability.isOffered(1999))
        #expect(WrappedAvailability.isOffered(2026))
        #expect(WrappedAvailability.isOffered(2040))
    }

    @Test func theStoreDoesNotMakeOrListAYearBefore2026() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-first-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WrappedSnapshotStore(directory: dir)
        var y = WrappedYear(year: 2025)
        y.books = .init(finished: 2, pages: 400, longest: nil, topAuthor: nil)
        let old = WrappedSnapshot.make(y, theme: WrappedThemes.theme(forYear: 2025), now: rome.date(2025, 12, 5), firstSavedAt: nil)
        try store.save(old)
        #expect(store.savedYears().isEmpty)
        #expect(throws: WrappedSnapshotStore.Failure.beforeFirstYear) {
            try store.open(year: 2025, now: rome.date(2026, 2, 1), calendar: rome.calendar) { y }
        }
    }
}
