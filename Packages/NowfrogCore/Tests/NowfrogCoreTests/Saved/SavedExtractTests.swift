import XCTest
@testable import NowfrogCore

/// Readability-style extraction, page metadata and Open Graph tags on fixture pages.
final class SavedExtractTests: XCTestCase {
    static let base = URL(string: "https://news.example.com/2025/12/10/frogs-return")!

    static let articlePage = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <title>The frogs are back in the pond | Example News</title>
      <meta property="og:title" content="The frogs are back in the pond">
      <meta property="og:site_name" content="Example News">
      <meta property="og:image" content="/img/lead.jpg">
      <meta property="og:description" content="After ten years, the frogs came back.">
      <meta name="author" content="Grace Hopper">
      <meta property="article:published_time" content="2025-12-09T08:30:00Z">
      <link rel="canonical" href="https://news.example.com/frogs-return">
      <link rel="stylesheet" href="/css/site.css">
      <script>window.tracker = function() { return "<p>not text</p>"; }</script>
      <style>.x { color: red }</style>
    </head>
    <body>
      <header class="site-header"><nav class="menu"><a href="/">Home</a> <a href="/world">World</a> <a href="/sport">Sport</a></nav></header>
      <div id="page">
        <aside class="sidebar"><h3>Most read</h3><ul><li><a href="/a">Another story with a long headline here</a></li><li><a href="/b">Yet another story, with commas, and more</a></li></ul></aside>
        <article class="post">
          <h1>The frogs are back in the pond</h1>
          <div class="byline">By <span>Grace Hopper</span></div>
          <div class="share-buttons"><a href="https://twitter.com/share">Share</a> <a href="https://facebook.com/share">Share</a></div>
          <div class="entry-content">
            <p>After ten years of silence, the frogs have returned to the old pond behind the mill, and the village is delighted, surprised, and a little noisy at night.</p>
            <p>Scientists from the university say the cleaner water, the new reeds, and the cold winters all helped the population recover, which is rare in this region.</p>
            <figure><img src="/img/frog-1.jpg" alt="A green frog" srcset="/img/frog-1-small.jpg 400w, /img/frog-1-large.jpg 1600w"><figcaption>A green frog on a lily pad.</figcaption></figure>
            <p>“We counted more than two hundred,” said the lead researcher, who has been visiting the pond every spring since the first survey in 2015, with her students.</p>
            <h2>What happens next</h2>
            <p>The council plans to protect the area, to add a boardwalk, and to put up signs, so that visitors can watch without disturbing the animals during the breeding season.</p>
            <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" width="1" height="1">
            <p>Read <a href="/related">the earlier report</a> for the history of the pond, including the drought years and the failed attempts at reintroduction.</p>
          </div>
          <div class="comments"><p>Comment: great news, really, I love frogs, they are amazing, thanks for sharing this.</p></div>
        </article>
      </div>
      <footer class="site-footer"><p>© Example News, all rights reserved, privacy policy, cookie policy, terms.</p></footer>
    </body>
    </html>
    """

    // MARK: Open Graph and metadata

    func testOpenGraphTags() {
        let tags = MetaTags.parse(Self.articlePage)
        XCTAssertEqual(tags.first("og:title"), "The frogs are back in the pond")
        XCTAssertEqual(tags.first("og:site_name"), "Example News")
        XCTAssertEqual(tags.first("author"), "Grace Hopper")
        XCTAssertEqual(tags.first("OG:Description"), "After ten years, the frogs came back.", "keys are case-insensitive")
        XCTAssertNil(tags.first("og:video"))
    }

    func testRepeatedTagsKeepEveryValue() {
        let html = """
        <meta property="og:image" content="https://a.test/1.jpg"><meta property="og:image" content="https://a.test/2.jpg">
        <meta name="twitter:title" content="Tom &amp; Jerry"><meta property="og:video:secure_url" content="https://a.test/v.mp4">
        <meta content="reversed order" property="og:title">
        """
        let tags = MetaTags.parse(html)
        XCTAssertEqual(tags.all("og:image"), ["https://a.test/1.jpg", "https://a.test/2.jpg"])
        XCTAssertEqual(tags.first("twitter:title"), "Tom & Jerry")
        XCTAssertEqual(tags.first("og:video:secure_url"), "https://a.test/v.mp4")
        XCTAssertEqual(tags.first("og:title"), "reversed order")
    }

    func testPageMetadata() {
        let meta = PageMetadata.parse(Self.articlePage, url: Self.base)
        XCTAssertEqual(meta.title, "The frogs are back in the pond")
        XCTAssertEqual(meta.siteName, "Example News")
        XCTAssertEqual(meta.author, "Grace Hopper")
        XCTAssertEqual(meta.published, ISO8601DateFormatter().date(from: "2025-12-09T08:30:00Z"))
        XCTAssertEqual(meta.image, URL(string: "https://news.example.com/img/lead.jpg"))
        XCTAssertEqual(meta.description, "After ten years, the frogs came back.")
        XCTAssertEqual(meta.canonical, URL(string: "https://news.example.com/frogs-return"))
        XCTAssertEqual(meta.language, "en")
    }

    func testMetadataFromJSONLDAndTitleFallbacks() {
        let html = """
        <html><head><title>Fallback title - Blog</title>
        <script type="application/ld+json">
        {"@context":"https://schema.org","@graph":[{"@type":"WebSite","name":"The Blog"},
         {"@type":"BlogPosting","headline":"Structured headline","datePublished":"2024-03-01",
          "author":[{"@type":"Person","name":"Alan Turing"}],"image":{"url":"https://cdn.test/hero.png"},
          "publisher":{"@type":"Organization","name":"Turing Press"}}]}
        </script></head><body><time datetime="2020-01-01">old</time></body></html>
        """
        let meta = PageMetadata.parse(html, url: URL(string: "https://blog.test/p/1")!)
        XCTAssertEqual(meta.title, "Structured headline")
        XCTAssertEqual(meta.author, "Alan Turing")
        XCTAssertEqual(meta.siteName, "Turing Press")
        XCTAssertEqual(meta.image, URL(string: "https://cdn.test/hero.png"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(meta.published.map { cal.dateComponents([.year, .month, .day], from: $0) },
                       DateComponents(year: 2024, month: 3, day: 1))

        let plain = PageMetadata.parse("<title>  Only a title  </title>", url: URL(string: "https://www.plain.test/x")!)
        XCTAssertEqual(plain.title, "Only a title")
        XCTAssertEqual(plain.siteName, "plain.test", "the host when the page names no site")
        XCTAssertNil(plain.author)
    }

    // MARK: Readability

    func testExtractsTheArticleAndDropsTheChrome() throws {
        let article = try XCTUnwrap(Readability.extract(Self.articlePage, url: Self.base))
        let text = article.text
        XCTAssertTrue(text.contains("After ten years of silence"))
        XCTAssertTrue(text.contains("The council plans to protect the area"))
        XCTAssertTrue(text.contains("What happens next"))
        XCTAssertTrue(text.contains("A green frog on a lily pad."))
        XCTAssertFalse(text.contains("Most read"), "sidebar")
        XCTAssertFalse(text.contains("Sport"), "navigation")
        XCTAssertFalse(text.contains("all rights reserved"), "footer")
        XCTAssertFalse(text.contains("not text"), "scripts")
        XCTAssertFalse(text.contains("Comment: great news"), "comments")
        XCTAssertFalse(text.contains("Share"), "share buttons")
        // paragraphs stay paragraphs
        XCTAssertTrue(article.html.contains("<p>After ten years of silence"))
        XCTAssertTrue(article.html.contains("<h2>What happens next</h2>"))
        XCTAssertFalse(article.html.contains("<script"))
        XCTAssertFalse(article.html.contains("class="), "no site styling survives")
        // the largest srcset candidate, absolute; tracking pixels and data: images dropped
        XCTAssertEqual(article.images, [URL(string: "https://news.example.com/img/frog-1-large.jpg")!])
        XCTAssertTrue(article.html.contains(#"<img src="https://news.example.com/img/frog-1-large.jpg" alt="A green frog">"#))
        // links are absolute
        XCTAssertTrue(article.html.contains(#"<a href="https://news.example.com/related">the earlier report</a>"#))
        // the title heading is not repeated in the body
        XCTAssertFalse(article.html.contains("<h1>"))
        XCTAssertGreaterThan(article.wordCount, 80)
    }

    func testDivsFullOfTextCountAsParagraphs() throws {
        let html = """
        <html><body><div class="nav"><a href="/1">One</a><a href="/2">Two</a></div>
        <div id="main"><div>This page has no paragraph tags at all, only divs with text inside them, written by an old CMS.</div>
        <div>Still, the reader should find this text, keep it, and show it as paragraphs, one after another, in order.</div>
        <div>A third block makes the container the best candidate, as it has plenty of commas, words, and sentences.</div></div>
        </body></html>
        """
        let article = try XCTUnwrap(Readability.extract(html, url: URL(string: "https://old.test/x")!))
        XCTAssertTrue(article.text.contains("This page has no paragraph tags"))
        XCTAssertTrue(article.text.contains("A third block"))
        XCTAssertFalse(article.text.contains("Two"))
        XCTAssertEqual(article.html.components(separatedBy: "<p>").count - 1, 3)
    }

    func testAPageWithoutAnArticleGivesNothing() {
        XCTAssertNil(Readability.extract("<html><body><a href='/'>Home</a></body></html>", url: Self.base))
        XCTAssertNil(Readability.extract("", url: Self.base))
    }

    func testMalformedHTMLStillWorks() throws {
        let html = """
        <body><div class=content><p>First paragraph without a closing tag, but with enough words, commas, and length to count
        <p>Second paragraph &amp; an entity, also long enough to be scored as content, the reader keeps it &mdash; yes.
        <p>Third one <b>bold <i>nested</b> wrongly</i>, still more words here, so that the text is long enough, really.</div>
        """
        let article = try XCTUnwrap(Readability.extract(html, url: Self.base))
        XCTAssertTrue(article.text.contains("Second paragraph & an entity"))
        XCTAssertTrue(article.text.contains("— yes."))
        XCTAssertTrue(article.text.contains("Third one bold nested wrongly"))
    }

    func testTextEscapingInTheCleanHTML() throws {
        let html = """
        <article><p>Code like a &lt;script&gt; tag &amp; "quotes" must stay text, not markup, when the reader writes the page, ok, fine.</p>
        <p>Another paragraph with enough length, commas, words, and characters to make this a real article body.</p></article>
        """
        let article = try XCTUnwrap(Readability.extract(html, url: Self.base))
        XCTAssertTrue(article.html.contains("&lt;script&gt; tag &amp; \"quotes\""))
        XCTAssertFalse(article.html.contains("<script>"))
    }

    // MARK: Reader page

    func testReaderPageUsesLocalImages() {
        let html = #"<p>Hi</p><img src="https://news.example.com/img/a.jpg" alt="A"><img src="https://cdn.test/b.png" alt="">"#
        let local = SavedReaderPage.localizeImages(html, [URL(string: "https://news.example.com/img/a.jpg")!: "images/1.jpg"])
        XCTAssertTrue(local.contains(#"<img src="images/1.jpg" alt="A">"#))
        XCTAssertTrue(local.contains(#"<img src="https://cdn.test/b.png" alt="">"#), "not downloaded: left as it was")
        let page = SavedReaderPage.html(title: "T & U", byline: "Grace", site: "Example", date: Date(timeIntervalSince1970: 0),
                                        source: URL(string: "https://news.example.com/a")!, body: local)
        XCTAssertTrue(page.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(page.contains("<h1>T &amp; U</h1>"))
        XCTAssertTrue(page.contains("prefers-color-scheme: dark"))
        XCTAssertTrue(page.contains(#"href="https://news.example.com/a""#))
        XCTAssertTrue(page.contains("<p>Hi</p>"))
    }

    // MARK: Snapshot

    func testSnapshotIsOneSelfContainedFile() {
        let resources = SavedSnapshot.resources(in: Self.articlePage, base: Self.base)
        XCTAssertTrue(resources.images.contains(URL(string: "https://news.example.com/img/frog-1-large.jpg")!))
        XCTAssertEqual(resources.stylesheets, [URL(string: "https://news.example.com/css/site.css")!])

        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let snap = SavedSnapshot.build(
            Self.articlePage, base: Self.base, savedAt: Date(timeIntervalSince1970: 0),
            images: [URL(string: "https://news.example.com/img/frog-1-large.jpg")!: SavedSnapshot.Resource(mime: "image/png", data: png)],
            stylesheets: [URL(string: "https://news.example.com/css/site.css")!: "body { background: url(../img/bg.png) } h1 { color: green }"])
        XCTAssertFalse(snap.contains("<script"), "scripts removed")
        XCTAssertFalse(snap.contains("window.tracker"))
        XCTAssertTrue(snap.contains("data:image/png;base64,iVBORw=="))
        XCTAssertFalse(snap.contains("srcset="), "srcset would win over the inlined image")
        XCTAssertTrue(snap.contains("h1 { color: green }"), "stylesheet inlined")
        XCTAssertTrue(snap.contains("url(https://news.example.com/img/bg.png)"), "CSS urls made absolute")
        XCTAssertFalse(snap.contains(#"<link rel="stylesheet""#))
        XCTAssertTrue(snap.contains(#"<base href="https://news.example.com/2025/12/10/frogs-return">"#))
        XCTAssertTrue(snap.contains("Saved by nowfrog from https://news.example.com/2025/12/10/frogs-return"))
        XCTAssertTrue(snap.contains("After ten years of silence"))
    }
    // MARK: Security

    func testReaderKeepsOnlyWebAndMailLinks() throws {
        let html = """
        <article><p>Links: <a href="javascript:alert(1)">script link</a>, <a href=" JavaScript:alert(2)">mixed case</a>,
        <a href="data:text/html,<b>x</b>">data link</a>, <a href="file:///etc/passwd">file link</a>, <a href="myapp://open">app link</a>,
        <a href="mailto:me@example.com">mail me</a> and <a href="/ok">a web link</a>, with enough words to be an article, really.</p>
        <p>Another paragraph, long enough, with commas, words and sentences, so the reader keeps this page as an article body.</p>
        <img src="javascript:alert(3)"><img src="data:image/svg+xml,<svg onload=alert(4)>"><img src="file:///x.png"></article>
        """
        let article = try XCTUnwrap(Readability.extract(html, url: Self.base))
        for bad in ["javascript:", "JavaScript:", "data:", "file:", "myapp:"] {
            XCTAssertFalse(article.html.contains(bad), bad)
        }
        XCTAssertTrue(article.html.contains("script link"), "the text stays")
        XCTAssertTrue(article.html.contains(#"<a href="mailto:me@example.com">mail me</a>"#))
        XCTAssertTrue(article.html.contains(#"<a href="https://news.example.com/ok">a web link</a>"#))
        XCTAssertTrue(article.images.isEmpty)
        XCTAssertFalse(article.html.contains("<img"))
        let page = SavedReaderPage.html(title: "T", byline: nil, site: nil, date: nil, source: nil, body: article.html)
        XCTAssertTrue(page.contains(#"<head><meta http-equiv="Content-Security-Policy" content="default-src 'none';"#), "CSP first in <head>")
    }

    func testSnapshotRemovesEverythingThatCouldRunScript() {
        let html = """
        <html><head><base href="https://evil.test/"><meta http-equiv="refresh" content="0;url=javascript:alert(1)">
        <link rel="stylesheet" href="/css/site.css"></head>
        <body onload="alert(1)"><div onerror="alert(2)" ONCLICK="alert(3)" class="box">Text</div>
        <iframe src="https://ads.test/"><p>inside frame</p></iframe><iframe srcdoc="<script>alert(4)</script>"></iframe>
        <object data="x.swf"><embed src="x.swf"></object><embed src="y.swf">
        <a href="javascript:alert(5)">bad link</a><a href=" java	script:alert(6)">sneaky</a><a href="https://ok.test/">good</a>
        <form action="javascript:alert(7)"><button formaction="https://evil.test/">Go</button></form>
        <img src="x.jpg" onerror="alert(8)"><svg><a xlink:href="javascript:alert(9)">x</a></svg>
        <div style="background:url(javascript:alert(10))">styled</div>
        <SCRIPT>alert(11)</SCRIPT><script src="https://evil.test/a.js"></script>
        </body></html>
        """
        let css = "h1 { color: red } </style><script>alert(12)</script><style>"
        let snap = SavedSnapshot.build(html, base: Self.base, savedAt: Date(timeIntervalSince1970: 0), images: [:],
                                       stylesheets: [URL(string: "https://news.example.com/css/site.css")!: css])
        let lower = snap.lowercased()
        XCTAssertFalse(lower.contains("onload="))
        XCTAssertFalse(lower.contains("onerror="))
        XCTAssertFalse(lower.contains("onclick="))
        XCTAssertFalse(lower.contains("<iframe"))
        XCTAssertFalse(snap.contains("inside frame"))
        XCTAssertFalse(lower.contains("srcdoc"))
        XCTAssertFalse(lower.contains("<object"))
        XCTAssertFalse(lower.contains("<embed"))
        XCTAssertFalse(lower.contains("javascript:"))
        XCTAssertFalse(lower.contains("java\tscript"))
        XCTAssertFalse(lower.contains("action="))
        XCTAssertFalse(lower.contains("formaction="))
        XCTAssertFalse(lower.contains("evil.test/\">"), "the page's own <base> is gone")
        XCTAssertFalse(lower.contains("http-equiv=\"refresh\""))
        XCTAssertFalse(lower.contains("<script"))
        XCTAssertFalse(snap.contains("</style><script>"), "CSS cannot close its <style>")
        XCTAssertTrue(snap.contains("<\\/style>"))
        XCTAssertTrue(snap.contains("Text"))
        XCTAssertTrue(snap.contains("bad link"))
        XCTAssertTrue(snap.contains(#"<a href="https://ok.test/">good</a>"#))
        XCTAssertTrue(snap.contains(#"<head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none';"#), "CSP first in <head>")
        XCTAssertTrue(snap.contains(#"<base href="https://news.example.com/2025/12/10/frogs-return">"#))
    }

    func testSnapshotHeadIsWrittenByNowfrogWhateverThePageHides() {
        let html = """
        <!-- <head><meta http-equiv="Content-Security-Policy" content="default-src *"> -->
        <html><head><style>p { color: red } /* <head> */</style><title>Real &amp; title</title></head>
        <body class="page"><textarea><head></textarea><p>Body text</p><!-- unclosed <head>
        """
        let snap = SavedSnapshot.build(html, base: Self.base, savedAt: Date(timeIntervalSince1970: 0), images: [:], stylesheets: [:])
        XCTAssertTrue(snap.hasPrefix(#"<!DOCTYPE html>"#))
        let head = snap.components(separatedBy: "</head>")[0]
        XCTAssertTrue(head.contains(#"<head><meta charset="utf-8">"# + SavedSnapshot.contentSecurityPolicy), "charset and CSP open the head")
        XCTAssertEqual(snap.components(separatedBy: "Content-Security-Policy").count, 2, "one CSP, nowfrog's")
        XCTAssertFalse(snap.contains("default-src *"))
        XCTAssertTrue(head.contains("<title>Real &amp; title</title>"))
        XCTAssertTrue(head.contains("p { color: red }"))
        XCTAssertTrue(snap.contains(#"<body class="page">"#))
        XCTAssertTrue(snap.contains("Body text"))
        XCTAssertFalse(snap.contains("unclosed"), "an unclosed comment runs to the end")
        XCTAssertEqual(snap.components(separatedBy: "<head>").count, 2, "the page's own <head> markers are gone")
    }

    func testSnapshotDropsSVGAnimationsAndEncodedScriptAddresses() {
        let html = """
        <html><body><svg><a><animate attributeName="href" values="javascript:alert(1)"/><set attributeName="href" to="javascript:alert(2)"/>
        <animateTransform attributeName="transform" type="rotate" from="0" to="360"/><animateMotion dur="1s"/><text>Tap</text></a></svg>
        <a href="&#106;&#97;&#118;&#97;&#115;&#99;&#114;&#105;&#112;&#116;&#58;alert(3)">dec</a>
        <a href="&#x6A;avascript&colon;alert(4)">hex</a>
        <a href="&#106avascript:alert(5)">no semicolon</a>
        <a href="jav&#x09;ascript:alert(6)">tab</a>
        <div title="javascript:alert(7)" data-x="ok">any attribute</div>
        </body></html>
        """
        let snap = SavedSnapshot.build(html, base: Self.base, savedAt: Date(timeIntervalSince1970: 0), images: [:], stylesheets: [:])
        let lower = snap.lowercased()
        for gone in ["<animate", "<set", "attributename", "values=", " to=", " from=", "javascript", "&#106", "&#x6a", "alert(7)"] {
            XCTAssertFalse(lower.contains(gone), gone)
        }
        for kept in ["Tap", ">dec</a>", ">hex</a>", ">no semicolon</a>", ">tab</a>", #"data-x="ok""#, "any attribute"] {
            XCTAssertTrue(snap.contains(kept), kept)
        }
        XCTAssertTrue(SavedSnapshot.runsScript("&#x6A;avascript&colon;x"))
        XCTAssertTrue(SavedSnapshot.runsScript(" JaVa\nScRiPt:x"))
        XCTAssertFalse(SavedSnapshot.runsScript("https://example.com/javascript-guide"))
    }
}
