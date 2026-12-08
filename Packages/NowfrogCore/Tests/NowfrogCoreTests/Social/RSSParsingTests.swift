import Foundation
import XCTest
@testable import NowfrogCore

final class RSSParsingTests: XCTestCase {
    private func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }

    // MARK: Dates

    func testParsesRFC822Dates() {
        XCTAssertEqual(FeedDates.parse("Tue, 08 Dec 2026 10:00:00 +0000"), utc(2026, 12, 8, 10))
        XCTAssertEqual(FeedDates.parse("Tue, 8 Dec 2026 10:00:00 GMT"), utc(2026, 12, 8, 10))
        XCTAssertEqual(FeedDates.parse("08 Dec 2026 10:00 +0100"), utc(2026, 12, 8, 9))
        XCTAssertEqual(FeedDates.parse("Tue, 08 Dec 2026 10:00:00 EST"), utc(2026, 12, 8, 15))
        XCTAssertEqual(FeedDates.parse("Tuesday, 08-Dec-26 10:00:00 PDT"), utc(2026, 12, 8, 17))
        XCTAssertEqual(FeedDates.parse("Tue, 08 December 2026 10:00:00 +0000"), utc(2026, 12, 8, 10))
    }

    func testParsesISODates() {
        XCTAssertEqual(FeedDates.parse("2026-12-08T10:00:00Z"), utc(2026, 12, 8, 10))
        XCTAssertEqual(FeedDates.parse("2026-12-08T10:00:00+01:00"), utc(2026, 12, 8, 9))
        XCTAssertEqual(FeedDates.parse("2026-12-08T10:00:00.250-0200")?.timeIntervalSince1970,
                       utc(2026, 12, 8, 12).timeIntervalSince1970 + 0.25)
        XCTAssertEqual(FeedDates.parse("2026-12-08"), utc(2026, 12, 8))
        XCTAssertEqual(FeedDates.parse("2026-12-08 10:00:00"), utc(2026, 12, 8, 10))
        XCTAssertNil(FeedDates.parse("yesterday"))
        XCTAssertNil(FeedDates.parse(""))
    }

    // MARK: Feeds

    func testParsesRSS2() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:media="http://search.yahoo.com/mrss/">
        <channel><title>Frog &amp; Co</title><link>https://frog.example/</link>
          <item><title>First &lt;post&gt;</title><link>https://frog.example/1</link><guid isPermaLink="false">id-1</guid>
            <description>Short &lt;b&gt;summary&lt;/b&gt;</description>
            <content:encoded><![CDATA[<p>Full <b>text</b></p><img src="/img/a.jpg">]]></content:encoded>
            <pubDate>Tue, 08 Dec 2026 10:00:00 +0000</pubDate><dc:creator>Andrea</dc:creator>
            <media:thumbnail url="https://frog.example/t.jpg"/></item>
          <item><title>Second</title><link>https://frog.example/2</link>
            <enclosure url="https://frog.example/e.png" type="image/png" length="1"/></item>
        </channel></rss>
        """
        let feed = try FeedParser.parse(Data(xml.utf8))
        XCTAssertEqual(feed.title, "Frog & Co")
        XCTAssertEqual(feed.homeURL, "https://frog.example/")
        XCTAssertEqual(feed.items.count, 2)
        let a = feed.items[0]
        XCTAssertEqual(a.externalID, "id-1")
        XCTAssertEqual(a.title, "First <post>")
        XCTAssertEqual(a.link, "https://frog.example/1")
        XCTAssertEqual(a.summaryHTML, "Short <b>summary</b>")
        XCTAssertEqual(a.contentHTML, "<p>Full <b>text</b></p><img src=\"/img/a.jpg\">")
        XCTAssertEqual(a.author, "Andrea")
        XCTAssertEqual(a.published, utc(2026, 12, 8, 10))
        XCTAssertEqual(a.imageURL, "https://frog.example/t.jpg")
        XCTAssertEqual(feed.items[1].externalID, "https://frog.example/2", "no guid: the link identifies it")
        XCTAssertEqual(feed.items[1].imageURL, "https://frog.example/e.png")
    }

    func testParsesAtomWithXHTMLContent() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title type="text">Atom Frog</title>
          <link rel="self" href="https://a.example/feed.xml"/><link rel="alternate" href="https://a.example/"/>
          <entry><title>Hello</title><id>tag:a.example,2026:1</id>
            <link rel="alternate" type="text/html" href="https://a.example/hello"/>
            <published>2026-12-08T10:00:00Z</published><updated>2026-12-08T11:00:00Z</updated>
            <author><name>Ann</name></author>
            <summary>Sum</summary>
            <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Body <a href="x">link</a></p></div></content>
          </entry>
        </feed>
        """
        let feed = try FeedParser.parse(Data(xml.utf8))
        XCTAssertEqual(feed.title, "Atom Frog")
        XCTAssertEqual(feed.homeURL, "https://a.example/")
        let e = try XCTUnwrap(feed.items.first)
        XCTAssertEqual(e.externalID, "tag:a.example,2026:1")
        XCTAssertEqual(e.link, "https://a.example/hello")
        XCTAssertEqual(e.author, "Ann")
        XCTAssertEqual(e.published, utc(2026, 12, 8, 10))
        XCTAssertEqual(e.updated, utc(2026, 12, 8, 11))
        XCTAssertEqual(e.summaryHTML, "Sum")
        XCTAssertTrue(e.contentHTML?.contains("<p>Body <a href=\"x\">link</a></p>") == true, e.contentHTML ?? "nil")
    }

    func testParsesRSS1RDF() throws {
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel rdf:about="https://r.example/"><title>RDF</title><link>https://r.example/</link></channel>
          <item rdf:about="https://r.example/1"><title>One</title><link>https://r.example/1</link><dc:date>2026-12-08T10:00:00Z</dc:date></item>
        </rdf:RDF>
        """
        let feed = try FeedParser.parse(Data(xml.utf8))
        XCTAssertEqual(feed.title, "RDF")
        XCTAssertEqual(feed.items.map(\.title), ["One"])
        XCTAssertEqual(feed.items[0].published, utc(2026, 12, 8, 10))
    }

    func testParsesJSONFeed() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"JF","home_page_url":"https://j.example/",
         "items":[{"id":"1","url":"https://j.example/1","title":"Hi","content_html":"<p>x</p>","date_published":"2026-12-08T10:00:00Z",
                   "image":"https://j.example/i.png","authors":[{"name":"Jo"}]}]}
        """
        let feed = try FeedParser.parse(Data(json.utf8))
        XCTAssertEqual(feed.title, "JF")
        XCTAssertEqual(feed.items.first?.externalID, "1")
        XCTAssertEqual(feed.items.first?.author, "Jo")
        XCTAssertEqual(feed.items.first?.imageURL, "https://j.example/i.png")
        XCTAssertEqual(feed.items.first?.published, utc(2026, 12, 8, 10))
    }

    func testToleratesHTMLEntitiesThatXMLDoesNotKnow() throws {
        let xml = "<rss><channel><title>A&nbsp;B &hellip;</title><item><title>caf&eacute; &mdash; ok</title><link>https://x.example/1</link></item></channel></rss>"
        let feed = try FeedParser.parse(Data(xml.utf8))
        XCTAssertEqual(feed.title, "A\u{a0}B …")
        XCTAssertEqual(feed.items.first?.title, "café — ok")
    }

    func testAPageInsteadOfAFeedOffersItsFeedLinks() {
        let html = """
        <html><head><link rel="alternate" type="application/rss+xml" title="RSS" href="/feed.xml">
        <link rel="stylesheet" href="/s.css"><link href="https://b.example/atom" rel="alternate" type="application/atom+xml"></head><body></body></html>
        """
        XCTAssertThrowsError(try FeedParser.parse(Data(html.utf8))) { error in
            XCTAssertEqual(error as? FeedParserError, .notAFeed)
        }
        XCTAssertEqual(FeedDiscovery.feedLinks(html: html, base: URL(string: "https://b.example/blog/")!).map(\.absoluteString),
                       ["https://b.example/feed.xml", "https://b.example/atom"])
    }

    // MARK: OPML

    func testOPMLReadsFoldersAndFeeds() throws {
        let opml = """
        <?xml version="1.0"?><opml version="1.1"><head><title>x</title></head><body>
          <outline text="Top" type="rss" xmlUrl="https://t.example/feed" htmlUrl="https://t.example/"/>
          <outline text="Science" title="Science">
            <outline text="Nature" xmlUrl="https://n.example/rss"/>
            <outline text="Deeper"><outline title="Arxiv" xmlUrl="https://arxiv.example/rss"/></outline>
          </outline>
          <outline text="Empty"/>
          <outline text="Dup" xmlUrl="https://t.example/feed"/>
        </body></opml>
        """
        let subs = try OPML.parse(Data(opml.utf8))
        XCTAssertEqual(subs.folders, ["Science", "Empty"])
        XCTAssertEqual(subs.feeds.map(\.title), ["Top", "Nature", "Arxiv"])
        XCTAssertEqual(subs.feeds.map(\.folder), [nil, "Science", "Science"])
        XCTAssertEqual(subs.feeds[0].homeURL, "https://t.example/")
        XCTAssertEqual(subs.feeds[0].id, RSSFeed.makeID("https://t.example/feed"))
    }

    func testOPMLRoundTrip() throws {
        let subs = RSSSubscriptions(feeds: [
            RSSFeed(url: "https://t.example/feed?a=1&b=2", title: "Tom \"&\" Jerry", homeURL: "https://t.example/", folder: nil),
            RSSFeed(url: "https://n.example/rss", title: "Nature", homeURL: nil, folder: "Science <1>"),
        ], folders: ["Science <1>", "Empty"])
        let data = OPML.export(subs, title: "nowfrog")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"), text)
        XCTAssertTrue(text.contains("xmlUrl=\"https://t.example/feed?a=1&amp;b=2\""), text)
        let back = try OPML.parse(data)
        XCTAssertEqual(back, subs)
    }

    func testOPMLRejectsGarbage() {
        XCTAssertThrowsError(try OPML.parse(Data("not xml".utf8)))
    }

    // MARK: HTML

    func testPlainTextFromHTML() {
        let html = "<p>Hello&nbsp;<b>world</b> &amp; frogs&#33;</p><script>x()</script><style>p{}</style><p>Second&#x2014;line<br>third</p>"
        XCTAssertEqual(HTMLText.plainText(html), "Hello world & frogs!\nSecond—line\nthird")
    }

    func testReaderBlocks() {
        let html = """
        <h2>Title</h2><p>One <a href="/x">two</a></p><img src="/a.jpg" alt="A"><img src="https://t.example/p.gif" width="1" height="1">
        <blockquote>Quote</blockquote><ul><li>First</li><li>Second</li></ul><p>  </p><figure><img src="//cdn.example/b.png"></figure>
        """
        let blocks = HTMLText.blocks(html, base: URL(string: "https://s.example/post/1")!)
        XCTAssertEqual(blocks, [
            .heading("Title"),
            .paragraph("One two"),
            .image(URL(string: "https://s.example/a.jpg")!, alt: "A"),
            .quote("Quote"),
            .bullet("First"),
            .bullet("Second"),
            .image(URL(string: "https://cdn.example/b.png")!, alt: ""),
        ])
        XCTAssertEqual(HTMLText.firstImage(html, base: URL(string: "https://s.example/")!)?.absoluteString, "https://s.example/a.jpg")
    }

    func testPlainTextWithoutTagsIsKept() {
        XCTAssertEqual(HTMLText.blocks("Just text\n\nand more", base: nil), [.paragraph("Just text"), .paragraph("and more")])
    }
}
