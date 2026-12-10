import XCTest
@testable import NowfrogCore

final class ShareSupportTests: XCTestCase {
    // MARK: Summary banner

    func testSummaryListsTheBiggestFirst() {
        var s = ShareSummary()
        for _ in 0..<9 { s.added(.smileAI) }
        s.added(.voiceMemos)
        s.added(.voiceMemos)
        s.added(.books)
        XCTAssertEqual(s.total, 12)
        XCTAssertEqual(s.text, "12 items added: 9 SmileAI, 2 Voice Memos, 1 Books")
    }

    func testSummaryTiesFollowTheSectionOrderAndMentionProblems() {
        var s = ShareSummary()
        s.added(.books)
        s.added(.smileAI)
        s.waiting += 2
        s.failed.append("x.doc")
        XCTAssertEqual(s.text, "2 items added: 1 SmileAI, 1 Books · 2 waiting for a connection · 1 failed")
    }

    func testSummaryForOneItemAndForNothing() {
        var s = ShareSummary()
        XCTAssertNil(s.text)
        s.added(.rss)
        XCTAssertEqual(s.text, "1 item added: 1 RSS")
        var w = ShareSummary()
        w.waiting = 1
        XCTAssertEqual(w.text, "1 waiting for a connection")
        var c = ShareSummary()
        c.copied = 1
        c.added(.socialQueue)
        XCTAssertEqual(c.text, "1 item added: 1 Social Queue · 1 copied to the clipboard")
    }

    // MARK: Books

    func testBookNamesFollowCalibre() {
        XCTAssertEqual(ShareBookName.parse("Project Hail Mary - Andy Weir.epub").title, "Project Hail Mary")
        XCTAssertEqual(ShareBookName.parse("Project Hail Mary - Andy Weir.epub").author, "Andy Weir")
        XCTAssertEqual(ShareBookName.parse("the_martian.pdf").title, "the martian")
        XCTAssertNil(ShareBookName.parse("the_martian.pdf").author)
        XCTAssertEqual(ShareBookName.parse(".pdf").title, "Untitled")
    }

    // MARK: Finance

    func testFinanceAccountGuess() {
        let a = UUID(), b = UUID(), c = UUID()
        let accounts = [(id: a, name: "Revolut"), (id: b, name: "Intesa Sanpaolo"), (id: c, name: "Cash")]
        XCTAssertEqual(ShareFinanceGuess.account(filename: "revolut-statement_2026.csv", accounts: accounts), a)
        XCTAssertEqual(ShareFinanceGuess.account(filename: "Movimenti_Intesa_2026.ofx", accounts: accounts), b)
        XCTAssertNil(ShareFinanceGuess.account(filename: "export.csv", accounts: accounts))
        XCTAssertEqual(ShareFinanceGuess.account(filename: "export.csv", accounts: [(id: c, name: "Only")]), c)
        XCTAssertNil(ShareFinanceGuess.account(filename: "export.csv", accounts: []))
    }

    // MARK: Links

    func testLetterboxdPagesCarryTheTMDBId() {
        let html = #"<body class="film" data-tmdb-type="movie" data-tmdb-id="438631"> <a href="https://www.themoviedb.org/movie/438631/">"#
        XCTAssertEqual(ShareLinkResolve.tmdbFromLetterboxd(html: html)?.id, 438631)
        XCTAssertEqual(ShareLinkResolve.tmdbFromLetterboxd(html: html)?.isTV, false)
        let tv = #"<a href="https://www.themoviedb.org/tv/1399/" class="micro-button">TMDB</a>"#
        XCTAssertEqual(ShareLinkResolve.tmdbFromLetterboxd(html: tv)?.id, 1399)
        XCTAssertEqual(ShareLinkResolve.tmdbFromLetterboxd(html: tv)?.isTV, true)
        XCTAssertNil(ShareLinkResolve.tmdbFromLetterboxd(html: "<html></html>"))
    }

    func testTVMazeLookupAddress() {
        XCTAssertEqual(ShareLinkResolve.tvmazeLookup(imdb: "tt0944947")?.absoluteString, "https://api.tvmaze.com/lookup/shows?imdb=tt0944947")
        XCTAssertNil(ShareLinkResolve.tvmazeLookup(imdb: "nope"))
        XCTAssertEqual(ShareLinkResolve.tvmazeId(json: Data(#"{"id":82,"name":"Game of Thrones"}"#.utf8)), 82)
        XCTAssertNil(ShareLinkResolve.tvmazeId(json: Data("[]".utf8)))
    }

    func testReminderTextSplitsTitleAndNotes() {
        let r = ShareText.reminder("Call the plumber\nabout the kitchen sink\n")
        XCTAssertEqual(r.title, "Call the plumber")
        XCTAssertEqual(r.notes, "about the kitchen sink")
        XCTAssertEqual(ShareText.reminder(String(repeating: "a", count: 300)).title.count, 200)
    }

    // MARK: App group

    func testAppGroupCandidatesPreferTheSideStoreName() {
        let groups = ShareAppGroup.candidates(configured: "group.com.nowfrog.app",
                                              sideloaded: ["group.other.ABC", "group.com.nowfrog.app.ABCDE12345"])
        XCTAssertEqual(groups, ["group.com.nowfrog.app.ABCDE12345", "group.com.nowfrog.app"])
        XCTAssertEqual(ShareAppGroup.candidates(configured: "group.com.nowfrog.app", sideloaded: nil), ["group.com.nowfrog.app"])
    }
}
