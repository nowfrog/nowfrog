import XCTest
@testable import NowfrogCore

final class SavedURLTests: XCTestCase {
    private func c(_ s: String) -> SavedSource { SavedSource.classify(URL(string: s)!) }

    func testYouTubeAddressesGiveTheVideoId() {
        XCTAssertEqual(c("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s"), .youtube(videoId: "dQw4w9WgXcQ"))
        XCTAssertEqual(c("https://m.youtube.com/watch?feature=share&v=dQw4w9WgXcQ"), .youtube(videoId: "dQw4w9WgXcQ"))
        XCTAssertEqual(c("https://youtu.be/dQw4w9WgXcQ?si=abc"), .youtube(videoId: "dQw4w9WgXcQ"))
        XCTAssertEqual(c("https://www.youtube.com/shorts/aBcDeFgHiJk"), .youtube(videoId: "aBcDeFgHiJk"))
        XCTAssertEqual(c("https://www.youtube.com/embed/aBcDeFgHiJk"), .youtube(videoId: "aBcDeFgHiJk"))
        XCTAssertEqual(c("https://www.youtube.com/live/aBcDeFgHiJk?feature=shared"), .youtube(videoId: "aBcDeFgHiJk"))
        XCTAssertEqual(c("https://music.youtube.com/watch?v=aBcDeFgHiJk&list=RD"), .youtube(videoId: "aBcDeFgHiJk"))
        XCTAssertEqual(c("https://www.youtube-nocookie.com/embed/aBcDeFgHiJk"), .youtube(videoId: "aBcDeFgHiJk"))
        // a channel or a bad id is a web page
        XCTAssertEqual(c("https://www.youtube.com/@somechannel"), .web)
        XCTAssertEqual(c("https://www.youtube.com/watch?v=short"), .web)
    }

    func testSocialNetworks() {
        XCTAssertEqual(c("https://www.instagram.com/p/C1a2B3c4D5e/?igsh=xyz"), .instagram(shortcode: "C1a2B3c4D5e"))
        XCTAssertEqual(c("https://instagram.com/reel/C9x8Y7z6W5v/"), .instagram(shortcode: "C9x8Y7z6W5v"))
        XCTAssertEqual(c("https://www.instagram.com/someone/p/C1a2B3c4D5e/"), .instagram(shortcode: "C1a2B3c4D5e"))
        XCTAssertEqual(c("https://www.instagram.com/someone/"), .instagram(shortcode: nil))
        XCTAssertEqual(c("https://www.instagram.com/share/reel/BAbCdEf123"), .instagram(shortcode: nil), "a share token is not a post code")
        XCTAssertEqual(c("https://www.tiktok.com/@user/video/7300000000000000000"), .tiktok)
        XCTAssertEqual(c("https://vm.tiktok.com/ZMabc123/"), .tiktok)
        XCTAssertEqual(c("https://x.com/someone/status/1790000000000000000?s=20"), .x(statusId: "1790000000000000000"))
        XCTAssertEqual(c("https://twitter.com/someone/status/20"), .x(statusId: "20"))
        XCTAssertEqual(c("https://mobile.twitter.com/someone/statuses/20"), .x(statusId: "20"))
        XCTAssertEqual(c("https://fxtwitter.com/someone/status/20"), .x(statusId: "20"))
        XCTAssertEqual(c("https://x.com/someone"), .x(statusId: nil))
        XCTAssertEqual(c("https://www.reddit.com/r/swift/comments/abc123/a_title/"), .reddit)
        XCTAssertEqual(c("https://old.reddit.com/r/swift/comments/abc123/"), .reddit)
        XCTAssertEqual(c("https://redd.it/abc123"), .reddit)
    }

    func testFilesByExtension() {
        XCTAssertEqual(c("https://example.com/papers/report.PDF?download=1"), .pdf)
        XCTAssertEqual(c("https://example.com/a/photo.jpg"), .image)
        XCTAssertEqual(c("https://example.com/a/clip.mp4"), .video)
        XCTAssertEqual(c("https://example.com/a/archive.zip"), .file)
        XCTAssertEqual(c("https://example.com/article/today"), .web)
        XCTAssertEqual(c("https://example.com/"), .web)
        XCTAssertEqual(c("https://example.com/page.html"), .web)
        XCTAssertEqual(c("https://example.com/index.php?id=3"), .web)
    }

    func testKindOfEachSource() {
        XCTAssertEqual(SavedSource.youtube(videoId: "x").kind, .youtube)
        XCTAssertEqual(SavedSource.instagram(shortcode: nil).kind, .instagram)
        XCTAssertEqual(SavedSource.tiktok.kind, .tiktok)
        XCTAssertEqual(SavedSource.x(statusId: nil).kind, .x)
        XCTAssertEqual(SavedSource.reddit.kind, .reddit)
        XCTAssertEqual(SavedSource.pdf.kind, .pdf)
        XCTAssertEqual(SavedSource.image.kind, .image)
        XCTAssertEqual(SavedSource.video.kind, .video)
        XCTAssertEqual(SavedSource.file.kind, .file)
        XCTAssertEqual(SavedSource.web.kind, .article)
    }

    func testKindGroupsForTheFilter() {
        XCTAssertEqual(SavedKind.article.group, .articles)
        XCTAssertEqual(SavedKind.youtube.group, .videos)
        XCTAssertEqual(SavedKind.video.group, .videos)
        for k in [SavedKind.instagram, .tiktok, .x, .reddit] { XCTAssertEqual(k.group, .social) }
        for k in [SavedKind.pdf, .file, .image] { XCTAssertEqual(k.group, .files) }
    }

    // MARK: Send to nowfrog

    func testWebLinksDefaultToSaved() {
        func r(_ s: String) -> ShareRoute { ShareRouter.route(.link(URL(string: s)!, title: nil)) }
        let web = r("https://example.com/post/1")
        XCTAssertEqual(web.guess, .saved)
        XCTAssertTrue(web.options.contains(.socialQueue))
        XCTAssertTrue(web.options.contains(.rss))
        XCTAssertTrue(web.options.contains(.reminders))
        XCTAssertFalse(web.needsChoice)
        XCTAssertEqual(r("https://youtu.be/dQw4w9WgXcQ").guess, .saved)
        XCTAssertEqual(r("https://www.instagram.com/p/C1a2B3c4D5e/").guess, .saved)
        XCTAssertEqual(r("https://example.com/paper.pdf").guess, .saved)
    }

    func testSpecificLinksKeepTheirSectionAndOfferSaved() {
        func r(_ s: String) -> ShareRoute { ShareRouter.route(.link(URL(string: s)!, title: nil)) }
        for s in ["https://www.themoviedb.org/movie/550", "https://www.tvmaze.com/shows/82", "https://example.com/feed.xml",
                  "https://www.vinted.it/items/1-x", "https://www.imdb.com/title/tt0944947/"] {
            let route = r(s)
            XCTAssertNotEqual(route.guess, .saved, s)
            XCTAssertTrue(route.options.contains(.saved), s)
        }
    }

    func testFilesCanBeSaved() {
        XCTAssertTrue(ShareRouter.route(.file(kind: .pdf, filename: "a.pdf")).options.contains(.saved))
        XCTAssertEqual(ShareRouter.route(.file(kind: .pdf, filename: "a.pdf")).guess, .books)
        XCTAssertTrue(ShareRouter.route(.file(kind: .image, filename: "a.jpg")).options.contains(.saved))
        XCTAssertTrue(ShareRouter.route(.file(kind: .video, filename: "a.mov")).options.contains(.saved))
        let other = ShareRouter.route(.file(kind: .other, filename: "a.doc"))
        XCTAssertEqual(other.guess, .saved, "anything else is kept in Saved")
        XCTAssertEqual(ShareDestination.saved.section, .saved)
        XCTAssertEqual(ShareDestination.saved.title, "Saved")
    }

    // MARK: Routes

    func testItemRouteAndSearchHitsOpenTheItem() {
        XCTAssertEqual(ItemRoute.saved("20261210-101500-ab12").string, "nowfrog://open/saved/20261210-101500-ab12")
        XCTAssertEqual(AssistantRoutes.route(searchID: "saved:20261210-101500-ab12"), .saved("20261210-101500-ab12"))
        XCTAssertTrue(AssistantRoutes.exposes(.saved))
        XCTAssertEqual(UserFolder.saved.rawValue, "Saved")
    }

    // MARK: Trailers

    func testATrailerTitleGivesTheFilm() {
        XCTAssertEqual(SavedTrailer.film(fromTitle: "DUNE: PART TWO | Official Trailer 3"), SavedTrailer.Film(title: "DUNE: PART TWO", year: nil))
        XCTAssertEqual(SavedTrailer.film(fromTitle: "Oppenheimer (2023) - Official Trailer - Universal Pictures")?.title, "Oppenheimer")
        XCTAssertEqual(SavedTrailer.film(fromTitle: "Oppenheimer (2023) - Official Trailer - Universal Pictures")?.year, 2023)
        XCTAssertEqual(SavedTrailer.film(fromTitle: "The Batman – Main Trailer")?.title, "The Batman")
        XCTAssertEqual(SavedTrailer.film(fromTitle: "Nosferatu | Official Teaser HD | Focus Features")?.title, "Nosferatu")
        XCTAssertEqual(SavedTrailer.film(fromTitle: "Trailer ufficiale: Il Gladiatore II")?.title, "Il Gladiatore II")
        XCTAssertNil(SavedTrailer.film(fromTitle: "How to bake bread"))
    }

    func testFilmLinksAndTrailersOfferTheWatchlist() {
        var item = SavedItem(id: "a", url: "https://www.youtube.com/watch?v=aBcDeFgHiJk", kind: .youtube, title: "Alien: Romulus | Official Trailer",
                             savedAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(SavedTrailer.watchlistTarget(item), .search(SavedTrailer.Film(title: "Alien: Romulus", year: nil)))
        item.title = "Cooking pasta"
        XCTAssertNil(SavedTrailer.watchlistTarget(item))
        item.url = "https://www.themoviedb.org/movie/550-fight-club"
        item.kind = .article
        XCTAssertEqual(SavedTrailer.watchlistTarget(item), .link(URL(string: "https://www.themoviedb.org/movie/550-fight-club")!))
        item.url = "https://www.imdb.com/title/tt0137523/"
        XCTAssertEqual(SavedTrailer.watchlistTarget(item), .link(URL(string: "https://www.imdb.com/title/tt0137523/")!))
    }
}
