import XCTest
@testable import NowfrogCore

final class ShareRouterTests: XCTestCase {
    // MARK: Kinds

    func testKindFromFileExtensionWinsOverVagueTypes() {
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.data"], filename: "IMG_0001.HEIC"), .image)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.data"], filename: "clip.MOV"), .video)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "memo.m4a"), .audio)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "song.mp3"), .audio)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "paper.pdf"), .pdf)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "Dune.epub"), .epub)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "statement.csv"), .csv)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "bank.OFX"), .ofx)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: [], filename: "bank.qfx"), .ofx)
    }

    func testKindFromTypeIdentifiers() {
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.jpeg", "public.image"], filename: nil), .image)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["com.apple.quicktime-movie"], filename: nil), .video)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.movie"], filename: nil), .video)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["com.apple.m4a-audio"], filename: nil), .audio)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["com.adobe.pdf"], filename: nil), .pdf)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["org.idpf.epub-container"], filename: nil), .epub)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.comma-separated-values-text"], filename: nil), .csv)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.url"], filename: nil), .url)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.plain-text"], filename: nil), .text)
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["com.microsoft.word.doc"], filename: "a.doc"), .other)
    }

    func testAFileURLIsNotAWebLink() {
        // Files hands over a file URL plus its real type: the file type decides.
        XCTAssertEqual(ShareItemKind.classify(typeIdentifiers: ["public.file-url", "public.url", "com.adobe.pdf"], filename: "x.pdf"), .pdf)
    }

    // MARK: Links

    func testLinkKinds() {
        func k(_ s: String) -> ShareLink { ShareLink.classify(URL(string: s)!) }
        XCTAssertEqual(k("https://www.themoviedb.org/movie/550-fight-club"), .tmdbMovie(550))
        XCTAssertEqual(k("https://www.themoviedb.org/tv/1399-game-of-thrones?language=it"), .tmdbTV(id: 1399, query: "game of thrones"))
        XCTAssertEqual(k("https://m.imdb.com/title/tt0137523/?ref_=fn"), .imdb("tt0137523"))
        XCTAssertEqual(k("https://letterboxd.com/film/fight-club/"), .letterboxd)
        XCTAssertEqual(k("https://boxd.it/2a9q"), .letterboxd)
        XCTAssertEqual(k("https://www.tvmaze.com/shows/82/game-of-thrones"), .tvmaze(82))
        XCTAssertEqual(k("https://example.com/feed"), .feed)
        XCTAssertEqual(k("https://example.com/blog/rss.xml"), .feed)
        XCTAssertEqual(k("https://feeds.feedburner.com/something"), .feed)
        XCTAssertEqual(k("https://www.youtube.com/feeds/videos.xml?channel_id=UC1"), .feed)
        XCTAssertEqual(k("https://example.com/atom"), .feed)
        XCTAssertEqual(k("https://example.com/?feed=rss2"), .feed)
        XCTAssertEqual(k("https://www.vinted.it/items/123456-jeans"), .shopListing)
        XCTAssertEqual(k("https://www.ebay.it/itm/1234567890"), .shopListing)
        XCTAssertEqual(k("https://example.com/article/today"), .web)
        XCTAssertEqual(k("https://www.vinted.it/member/1"), .web)
    }

    // MARK: Routes

    func testFilesGoToTheirSections() {
        XCTAssertEqual(ShareRouter.route(.file(kind: .image, filename: "a.jpg")).guess, .smileAI)
        XCTAssertEqual(ShareRouter.route(.file(kind: .image, filename: "a.jpg")).options, [.smileAI, .exploreIT, .saved])
        XCTAssertEqual(ShareRouter.route(.file(kind: .video, filename: "a.mov")).options, [.smileAI, .saved])
        XCTAssertEqual(ShareRouter.route(.file(kind: .audio, filename: "a.m4a")).guess, .voiceMemos)
        XCTAssertEqual(ShareRouter.route(.file(kind: .pdf, filename: "a.pdf")).guess, .books)
        XCTAssertEqual(ShareRouter.route(.file(kind: .epub, filename: "a.epub")).guess, .books)
        XCTAssertEqual(ShareRouter.route(.file(kind: .csv, filename: "a.csv")).guess, .finance)
        XCTAssertEqual(ShareRouter.route(.file(kind: .ofx, filename: "a.ofx")).guess, .finance)
        let other = ShareRouter.route(.file(kind: .other, filename: "a.doc"))
        XCTAssertEqual(other.guess, .saved, "anything else is kept in Saved")
        XCTAssertEqual(other.options, [.saved])
        XCTAssertFalse(ShareRouter.route(.file(kind: .image, filename: "a.jpg")).needsChoice)
    }

    func testEverySharedFileCanBeKeptInSaved() {
        let files: [(ShareItemKind, String)] = [(.image, "a.jpg"), (.video, "a.mov"), (.audio, "a.m4a"), (.pdf, "a.pdf"),
                                                (.epub, "a.epub"), (.csv, "a.csv"), (.ofx, "a.ofx"), (.other, "a.doc")]
        for (kind, name) in files {
            XCTAssertTrue(ShareRouter.route(.file(kind: kind, filename: name)).options.contains(.saved), "\(kind) offers Saved")
        }
        XCTAssertEqual(ShareRouter.route(.file(kind: .epub, filename: "a.epub")).options, [.books, .saved])
        XCTAssertEqual(ShareRouter.route(.file(kind: .csv, filename: "a.csv")).options, [.finance, .saved])
        XCTAssertEqual(ShareRouter.route(.file(kind: .ofx, filename: "a.ofx")).options, [.finance, .saved])
    }

    func testLinksGoToTheirSections() {
        func r(_ s: String) -> ShareRoute { ShareRouter.route(.link(URL(string: s)!, title: nil)) }
        XCTAssertEqual(r("https://example.com/feed.xml").guess, .rss)
        XCTAssertEqual(r("https://www.themoviedb.org/movie/550").guess, .movies)
        XCTAssertEqual(r("https://letterboxd.com/film/dune/").guess, .movies)
        XCTAssertEqual(r("https://www.themoviedb.org/tv/1399").guess, .tvShows)
        XCTAssertEqual(r("https://www.tvmaze.com/shows/82").guess, .tvShows)
        XCTAssertEqual(r("https://www.vinted.it/items/1-x").guess, .shop)
        let web = r("https://example.com/post/1")
        XCTAssertEqual(web.guess, .saved, "web links default to Saved")
        XCTAssertTrue(web.options.contains(.socialQueue))
        XCTAssertTrue(web.options.contains(.rss))
        XCTAssertTrue(web.options.contains(.reminders))
        XCTAssertFalse(web.options.contains(.shop), "Shop only takes Vinted, Wallapop and eBay listings")
    }

    func testAnIMDbLinkCouldBeAFilmOrASeries() {
        let route = ShareRouter.route(.link(URL(string: "https://www.imdb.com/title/tt0944947/")!, title: nil))
        XCTAssertEqual(route.guess, .movies)
        XCTAssertEqual(Array(route.options.prefix(2)), [.movies, .tvShows])
        XCTAssertTrue(route.needsChoice)
    }

    func testTextIsAQueueDraftOrAReminder() {
        let short = ShareRouter.route(.text("Buy milk"))
        XCTAssertEqual(short.guess, .reminders)
        XCTAssertEqual(Set(short.options), [.reminders, .socialQueue])
        XCTAssertTrue(short.needsChoice)
        XCTAssertEqual(ShareRouter.route(.text("Sunset on the lake tonight #nature #italy")).guess, .socialQueue)
        XCTAssertEqual(ShareRouter.route(.text("First line\nsecond line of a longer post")).guess, .socialQueue)
    }

    func testTextThatIsOnlyALinkIsALink() {
        XCTAssertEqual(ShareRouter.route(.text("  https://www.themoviedb.org/movie/550 \n")).guess, .movies)
        XCTAssertEqual(ShareItem.text(" https://example.com/feed ").normalized, .link(URL(string: "https://example.com/feed")!, title: nil))
    }

    func testJournalIsNeverADestination() {
        XCTAssertFalse(ShareDestination.allCases.map(\.section).contains(.journal))
        let samples: [ShareItem] = [.text("Dear diary"), .file(kind: .image, filename: "a.jpg"), .file(kind: .audio, filename: "a.m4a"),
                                    .link(URL(string: "https://example.com")!, title: nil)]
        for s in samples {
            XCTAssertFalse(ShareRouter.route(s).options.map(\.section).contains(.journal))
        }
    }

    func testAForcedDestinationIsUsedOnlyWhereItFits() {
        let image = ShareItem.file(kind: .image, filename: "a.jpg")
        XCTAssertEqual(ShareRouter.destination(for: image, forced: .exploreIT), .exploreIT)
        XCTAssertEqual(ShareRouter.destination(for: image, forced: .books), .smileAI, "falls back to the guess")
        XCTAssertEqual(ShareRouter.destination(for: .file(kind: .other, filename: "a.doc"), forced: .books), .saved)
        XCTAssertNil(ShareRouter.destination(for: .file(kind: .url, filename: "a.webloc"), forced: .books))
    }

    func testARememberedChoiceBeatsTheGuessButNotAForcedOne() {
        let image = ShareItem.file(kind: .image, filename: "a.jpg")
        let memory: [ShareItemKind: ShareDestination] = [.image: .saved, .pdf: .finance]
        XCTAssertEqual(ShareRouter.destination(for: image, forced: nil, remembered: memory), .saved)
        XCTAssertEqual(ShareRouter.destination(for: image, forced: .exploreIT, remembered: memory), .exploreIT, "forced wins")
        XCTAssertEqual(ShareRouter.destination(for: image, forced: .books, remembered: memory), .saved,
                       "a forced destination the item doesn't take falls back to the remembered one")
        XCTAssertEqual(ShareRouter.destination(for: .file(kind: .pdf, filename: "a.pdf"), forced: nil, remembered: memory), .books,
                       "a remembered destination the item doesn't take is ignored")
        XCTAssertEqual(ShareRouter.destination(for: .file(kind: .video, filename: "a.mov"), forced: nil, remembered: memory), .smileAI)
    }

    func testEveryDestinationHasANameAndASymbol() {
        for d in ShareDestination.allCases {
            XCTAssertFalse(d.title.isEmpty)
            XCTAssertFalse(d.symbol.isEmpty)
        }
        XCTAssertEqual(ShareDestination.voiceMemos.title, "Voice Memos")
        XCTAssertEqual(ShareDestination.smileAI.title, "SmileAI")
    }
}
