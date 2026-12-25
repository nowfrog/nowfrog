import Foundation
import Testing
@testable import NowfrogCore

/// The covers of the year's top titles (ids and titles only: the app finds the images in its own caches) and "Your
/// year in pictures" (numbers, local ids, the names given to faces; never image data).
@Suite struct WrappedCoversTests {
    let rome = RomeTime()

    @Test func eachSectionKeepsItsTopTitlesAsCoverReferences() {
        var y = WrappedYear(year: 2027)
        y.covers = [
            WrappedCover(kind: .show, id: "tmdb-1", title: "The Bear"),
            WrappedCover(kind: .show, id: "tmdb-2", title: "Severance"),
            WrappedCover(kind: .movie, id: "603", title: "The Matrix"),
            WrappedCover(kind: .album, id: "alb-1", title: "Blue", detail: "Joni Mitchell"),
            WrappedCover(kind: .book, id: "b1", title: "Middlemarch", detail: "George Eliot"),
            WrappedCover(kind: .game, id: "g1", title: "Zelda"),
            WrappedCover(kind: .game, id: "g2", title: "Hades"),
        ]
        #expect(y.covers(for: .tv).map(\.title) == ["The Bear", "Severance"])
        #expect(y.covers(for: .movies).map(\.id) == ["603"])
        #expect(y.covers(for: .music).first?.detail == "Joni Mitchell")
        #expect(y.covers(for: .books).count == 1)
        #expect(y.covers(for: .games).count == 2)
        #expect(y.covers(for: .opening).isEmpty && y.covers(for: .photos).isEmpty && y.covers(for: .words).isEmpty)
        // the share card: one per section first, then the seconds, five at most
        #expect(y.shareCovers.map(\.title) == ["The Bear", "The Matrix", "Blue", "Middlemarch", "Zelda"])
        y.covers.removeAll { $0.kind == .movie || $0.kind == .book }
        #expect(y.shareCovers.map(\.title) == ["The Bear", "Blue", "Zelda", "Severance", "Hades"])
    }

    @Test func theBuilderRanksTheCoversOfEverySection() {
        var s = WrappedSources()
        // two games: the one played longer first
        func played(_ id: String, _ title: String, minutes: Int, day: Int) -> ActivityEvent {
            ActivityEvent(section: .games, kind: .played, itemId: id, title: title, at: rome.date(2027, 3, day, 20),
                          value: Decimal(minutes))
        }
        s.activity = [played("g1", "Hades", minutes: 60, day: 1), played("g2", "Zelda", minutes: 300, day: 2),
                      played("g1", "Hades", minutes: 30, day: 3)]
        var b1 = Book(id: "b1"); b1.title = "Short"; b1.status = .read; b1.finishedAt = rome.date(2027, 5, 1); b1.pageCount = 100
        b1.authors = ["A"]
        var b2 = Book(id: "b2"); b2.title = "Loved"; b2.status = .read; b2.finishedAt = rome.date(2027, 6, 1); b2.pageCount = 300
        b2.rating = 5; b2.authors = ["B"]
        var old = Book(id: "b0"); old.title = "Last year"; old.status = .read; old.finishedAt = rome.date(2026, 6, 1)
        s.books = [b1, b2, old]
        let track = { (id: String, album: String?, albumId: String?) in
            WrappedTrack(id: id, title: "Song \(id)", artists: ["Artist"], album: album, durationSec: 200, albumId: albumId)
        }
        let start = Int64(rome.date(2027, 2, 1).timeIntervalSince1970 * 1000)
        s.plays = (0..<5).map { WrappedPlay(startedAtMs: start + Int64($0) * 1000, seconds: 200, counted: true, track: track("t1", "Blue", "alb-1")) }
            + (0..<2).map { WrappedPlay(startedAtMs: start + Int64($0) * 2000, seconds: 200, counted: true, track: track("t2", "Court", "alb-2")) }
            + [WrappedPlay(startedAtMs: start, seconds: 200, counted: true, track: track("t3", nil, nil))]
        let y = WrappedBuilder.build(year: 2027, sources: s, calendar: rome.calendar)
        #expect(y.covers(for: .games).map(\.id) == ["g2", "g1"])
        #expect(y.covers(for: .games).first?.title == "Zelda")
        // rated first, then the longest; only the year's
        #expect(y.covers(for: .books).map(\.id) == ["b2", "b1"])
        #expect(y.covers(for: .books).first?.detail == "B")
        // albums by plays; a single without an album stands as its track
        #expect(y.covers(for: .music).map(\.id) == ["alb-1", "alb-2", "track:t3"])
        #expect(y.covers(for: .music).first?.title == "Blue")
        #expect(y.covers(for: .music).first?.detail == "Artist")
        for kind in WrappedCover.Kind.allCases { #expect(y.covers.filter { $0.kind == kind }.count <= WrappedBuilder.coversPerSection) }
    }

    @Test func coversSurviveTheSnapshotAndOldSnapshotsWithoutThemStillOpen() throws {
        var y = WrappedYear(year: 2027)
        y.books = .init(finished: 1, pages: 100, longest: nil, topAuthor: nil)
        y.covers = [WrappedCover(kind: .book, id: "b1", title: "Middlemarch")]
        let s = WrappedSnapshot.make(y, theme: WrappedThemes.theme(forYear: 2027), now: rome.date(2027, 12, 2))
        let back = try WrappedSnapshotStore.decode(WrappedSnapshotStore.encode(s))
        #expect(back.data.covers == y.covers)
        let text = String(decoding: try WrappedSnapshotStore.encode(s), as: UTF8.self)
        #expect(text.contains("\"covers\""))
        var noCovers = s
        noCovers.data.covers = []
        #expect(!String(decoding: try WrappedSnapshotStore.encode(noCovers), as: UTF8.self).contains("\"covers\""))
    }

    @Test func everyThemeChoosesHowCoversAreShown() {
        #expect(WrappedThemes.theme(forYear: 2026).coverStyle == .galleryWall)
        #expect(WrappedThemes.theme(forYear: 2027).coverStyle == .diagonalFlow)
        #expect(Set(WrappedThemes.all.map(\.coverStyle)).count == WrappedThemes.all.count)
    }
}

@Suite struct WrappedPhotosTests {
    let rome = RomeTime()

    func entry(_ id: String, _ taken: String?, kind: String = "photo", place: String? = nil, gps: [Double]? = nil,
               faces: [Int] = [], flags: [String] = [], dur: Double? = nil, w: Int = 4000, h: Int = 3000) -> PhotoEntry {
        var e = PhotoEntry(id: id, path: "x/\(id).jpg", taken: taken, kind: kind, w: w, h: h, pack: "p", off: 0, len: 10,
                           place: place, gps: gps, faces: faces.map { PhotoFace(c: $0, b: [0, 0, 0.1, 0.1]) }, flags: flags)
        e.dur = dur
        return e
    }

    var library: [PhotoEntry] {
        [
            entry("a1", "2027-01-05T10:00:00", place: "Messina, IT", faces: [1]),
            entry("a2", "2027-01-06T10:00:00", place: "Messina, IT", faces: [1, 2]),
            entry("a3", "2027-08-14T09:00:00", place: "Taormina, IT", faces: [2]),
            entry("a4", "2027-08-14T10:00:00", gps: [38.1, 15.6]),
            entry("a5", "2027-08-14T11:00:00", gps: [38.104, 15.61]),
            entry("a6", "2027-08-20T11:00:00", gps: [45.4, 9.2], faces: [3]),
            entry("v1", "2027-08-14T12:00:00", kind: "video", place: "Taormina, IT", dur: 90),
            entry("v2", "2027-03-01T12:00:00", kind: "video", dur: 30),
            entry("s1", "2027-08-14T13:00:00", flags: ["screenshot"]),
            entry("old", "2026-08-14T10:00:00"),
            entry("nodate", nil),
            entry("gone", "2027-08-14T14:00:00"),
        ]
    }

    var state: PhotoLibraryState {
        var s = PhotoLibraryState()
        s.favorites = ["a2", "a5"]
        s.people = ["1": "Giulia", "2": "Marco"]
        s.deleted = ["gone"]
        return s
    }

    @Test func countsTheYearsPhotosVideosDaysAndPlaces() throws {
        let p = try #require(WrappedBuilder.photos(library, library: state, similar: [], year: 2027))
        // screenshots are not "taken"; deleted, undated and other years' are left out
        #expect(p.photos == 6)
        #expect(p.videos == 2)
        #expect(p.items == 8)
        #expect(p.videoMinutes == 2)
        #expect(p.busiestMonth == 8)
        #expect(p.busiestMonthCount == 5)
        #expect(p.busiestDay == "2027-08-14")
        #expect(p.busiestDayCount == 4)
        // Messina, Taormina, the two close points as one, Milan's point
        #expect(p.places == 4)
    }

    @Test func theMostPhotographedPeopleAreTheNamedFaces() throws {
        let p = try #require(WrappedBuilder.photos(library, library: state, similar: [], year: 2027))
        #expect(p.people == [WrappedRanked(name: "Giulia", count: 2), WrappedRanked(name: "Marco", count: 2)]
                || p.people == [WrappedRanked(name: "Marco", count: 2), WrappedRanked(name: "Giulia", count: 2)])
        // an unnamed face (cluster 3) is never listed
        #expect(p.people.count == 2)
        #expect(p.people.count <= WrappedBuilder.photoPeople)
    }

    @Test func theMosaicHasOnePhotoPerMonthFavouritesFirst() throws {
        let p = try #require(WrappedBuilder.photos(library, library: state, similar: [["a6", "a4"]], year: 2027))
        // January: the favourite; August: the favourite a5; no video, screenshot or deleted photo
        #expect(p.mosaic == ["a2", "a5"])
        var noFav = state
        noFav.favorites = []
        let q = try #require(WrappedBuilder.photos(library, library: noFav, similar: [["a6", "a4"]], year: 2027))
        // without favourites: named people, then the PC's best of a burst
        #expect(q.mosaic.count == 2)
        #expect(q.mosaic.first == "a2")
        #expect(q.mosaic.last == "a3")
    }

    @Test func aYearWithoutPhotosHasNoPage() {
        #expect(WrappedBuilder.photos(library, library: state, similar: [], year: 2030) == nil)
        var y = WrappedYear(year: 2030)
        #expect(!WrappedPages.pages(for: y).contains(.photos))
        y.photos = WrappedBuilder.photos(library, library: state, similar: [], year: 2027)
        y.books = .init(finished: 1, pages: 10, longest: nil, topAuthor: nil)
        #expect(WrappedPages.pages(for: y).contains(.photos))
    }

    @Test func theBuilderReadsPhotosOnlyWhenThePageIsOn() {
        var s = WrappedSources()
        s.photos = library
        s.photoLibrary = state
        #expect(WrappedBuilder.build(year: 2027, sources: s, calendar: rome.calendar).photos?.items == 8)
        #expect(WrappedBuilder.candidateYears(s, calendar: rome.calendar).contains(2027))
        s.photosPage = false
        #expect(WrappedBuilder.build(year: 2027, sources: s, calendar: rome.calendar).photos == nil)
        #expect(!WrappedBuilder.candidateYears(s, calendar: rome.calendar).contains(2027))
    }

    @Test func theShareCardShowsPhotoNumbersOnly() {
        var y = WrappedYear(year: 2027)
        y.photos = WrappedBuilder.photos(library, library: state, similar: [], year: 2027)
        let rows = WrappedSummary.rows(y)
        #expect(rows.contains(WrappedSummary.Row(label: "Photos", value: "6")))
        #expect(!rows.contains { $0.value.contains("Giulia") || $0.value.contains("a2") })
    }

    @Test func theSnapshotStoresNumbersAndIdsNeverImages() throws {
        var y = WrappedYear(year: 2027)
        y.photos = WrappedBuilder.photos(library, library: state, similar: [], year: 2027)
        let s = WrappedSnapshot.make(y, theme: WrappedThemes.theme(forYear: 2027), now: rome.date(2027, 12, 2))
        let back = try WrappedSnapshotStore.decode(WrappedSnapshotStore.encode(s))
        #expect(back.data.photos == y.photos)
        #expect(back.pages.contains(.photos))
        // the mosaic skips photos deleted since
        #expect(WrappedPhotoMosaic.visible(["a2", "a5", "zz"], exists: { $0 != "zz" }) == ["a2", "a5"])
    }

    @Test func aManifestEntryReadsItsVideoLength() throws {
        let json = #"{"id":"v","path":"2027/v.mp4","taken":"2027-01-01T00:00:00","kind":"video","dur":61.5,"faces":[]}"#
        let e = try JSONDecoder().decode(PhotoEntry.self, from: Data(json.utf8))
        #expect(e.dur == 61.5)
        let again = try JSONDecoder().decode(PhotoEntry.self, from: JSONEncoder().encode(e))
        #expect(again.dur == 61.5)
        let photo = try JSONDecoder().decode(PhotoEntry.self, from: Data(#"{"id":"p","kind":"photo"}"#.utf8))
        #expect(photo.dur == nil)
    }
}
