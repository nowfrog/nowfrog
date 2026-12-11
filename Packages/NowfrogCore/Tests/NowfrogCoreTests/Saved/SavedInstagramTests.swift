import XCTest
@testable import NowfrogCore

/// Instagram's embed page, API and GraphQL answers, from synthetic fixtures shaped like the real ones (checked live on
/// 2026-12-11: see SavedInstagram.swift).
final class SavedInstagramTests: XCTestCase {
    /// The embed page as Instagram builds it: `contextJSON` is a JSON string inside a script's JSON.
    static func embedPage(_ shortcodeMedia: [String: Any]?) -> String {
        let context: Any = shortcodeMedia.map { ["context": ["type": "x"], "gql_data": ["shortcode_media": $0]] } ?? NSNull()
        let contextString: Any
        if context is NSNull {
            contextString = NSNull()
        } else {
            contextString = String(decoding: try! JSONSerialization.data(withJSONObject: context), as: UTF8.self)
        }
        let script = String(decoding: try! JSONSerialization.data(withJSONObject: [
            "require": [["PolarisEmbedSimple", "init", [], [["isSidecar": false, "contextJSON": contextString]]]],
        ]), as: UTF8.self)
        return "<html><body><script>requireLazy([],function(){s.handle(\(script))});</script></body></html>"
    }

    static var carousel: [String: Any] { [
        "__typename": "GraphSidecar", "id": "3000000000000000001", "owner": ["username": "froglover"],
        "taken_at_timestamp": 1_765_000_000, "display_url": "https://scontent-xx.cdninstagram.com/v/cover.jpg?x=1",
        "edge_media_to_caption": ["edges": [["node": ["text": "Pond day 🐸"]]]],
        "edge_sidecar_to_children": ["edges": [
            ["node": ["is_video": false, "display_url": "https://scontent-xx.cdninstagram.com/v/1.jpg?a=1&b=2",
                      "display_resources": [["src": "https://scontent-xx.cdninstagram.com/v/1-640.jpg", "config_width": 640],
                                            ["src": "https://scontent-xx.cdninstagram.com/v/1-1080.jpg", "config_width": 1080]]]],
            ["node": ["is_video": true, "display_url": "https://scontent-xx.cdninstagram.com/v/2-still.jpg",
                      "video_url": "https://scontent-xx.cdninstagram.com/o1/v/2.mp4?efg=1"]],
            ["node": ["is_video": false, "display_url": "https://scontent-xx.cdninstagram.com/v/3.jpg"]],
        ]],
    ] }

    static var reelWithoutAddress: [String: Any] { [
        "__typename": "GraphVideo", "id": "3000000000000000002", "is_video": true, "product_type": "clips",
        "owner": ["username": "froglover"], "display_url": "https://scontent-xx.cdninstagram.com/v/reel-still.jpg",
        "edge_media_to_caption": ["edges": [["node": ["text": "Jump!"]]]],
    ] }

    // MARK: Embed

    func testCarouselKeepsEveryItemInOrderMixed() throws {
        let e = try XCTUnwrap(InstagramPost.embed(html: Self.embedPage(Self.carousel)))
        XCTAssertEqual(e.source, "data")
        XCTAssertEqual(e.mediaID, "3000000000000000001")
        XCTAssertEqual(e.hiddenVideos, 0)
        XCTAssertEqual(e.post.author, "@froglover")
        XCTAssertEqual(e.post.caption, "Pond day 🐸")
        XCTAssertEqual(e.post.published, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(e.post.media.map(\.kind), [.image, .video, .image])
        XCTAssertEqual(e.post.media[0].url.absoluteString, "https://scontent-xx.cdninstagram.com/v/1-1080.jpg", "the widest display resource")
        XCTAssertEqual(e.post.media[1].url.absoluteString, "https://scontent-xx.cdninstagram.com/o1/v/2.mp4?efg=1")
        XCTAssertEqual(e.post.media[2].url.absoluteString, "https://scontent-xx.cdninstagram.com/v/3.jpg")
    }

    func testAReelWhoseEmbedHidesTheVideoKeepsTheStillAndCountsIt() throws {
        let e = try XCTUnwrap(InstagramPost.embed(html: Self.embedPage(Self.reelWithoutAddress)))
        XCTAssertEqual(e.hiddenVideos, 1)
        XCTAssertEqual(e.post.media, [SavedPostMedia(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/reel-still.jpg")!)])
    }

    func testASinglePhotoHasNoDataOnlyItsImageWithSrcset() throws {
        // contextJSON is null; the photo is the EmbeddedMediaImage, its srcset has the sizes
        let html = Self.embedPage(nil) + """
        <div class="Embed"><img class="EmbeddedMediaImage" alt="Instagram post shared by &#064;froglover"
          src="https://scontent-xx.cdninstagram.com/v/p.jpg?stp=dst-jpg&amp;_nc_cat=1"
          srcset="https://scontent-xx.cdninstagram.com/v/p640.jpg?a=1&amp;b=2 640w,https://scontent-xx.cdninstagram.com/v/p1440.jpg?a=1&amp;b=2 1440w,https://scontent-xx.cdninstagram.com/v/p1080.jpg 1080w">
        <div class="Caption"><a class="CaptionUsername" href="https://www.instagram.com/froglover/">froglover</a><br><br>Lily pads<div class="CaptionComments">View all</div></div></div>
        """
        let e = try XCTUnwrap(InstagramPost.embed(html: html))
        XCTAssertEqual(e.source, "markup")
        XCTAssertEqual(e.post.author, "@froglover")
        XCTAssertEqual(e.post.caption, "Lily pads")
        XCTAssertEqual(e.post.media, [SavedPostMedia(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/p1440.jpg?a=1&b=2")!)])
    }

    func testALoginPageIsNoEmbed() {
        XCTAssertNil(InstagramPost.embed(html: "<html><body><a href=\"/accounts/login/\">Log in</a></body></html>"))
    }

    // MARK: Ids and requests

    func testShortcodeToMediaID() {
        // a public post's pair, as the embed reports it
        XCTAssertEqual(InstagramPost.mediaID(shortcode: "DgnVN8gvDk7"), "4046296107519326523")
        XCTAssertEqual(InstagramPost.mediaID(shortcode: "B"), "1")
        XCTAssertNil(InstagramPost.mediaID(shortcode: "bad!code"))
        XCTAssertEqual(InstagramPost.infoURL(mediaID: "42").absoluteString, "https://www.instagram.com/api/v1/media/42/info/")
    }

    func testAPIHeadersCarryTheCookiesOnlyWhenSignedIn() {
        let anonymous = InstagramPost.apiHeaders(shortcode: "abc", cookies: nil)
        XCTAssertEqual(anonymous["X-IG-App-ID"], "936619743392459")
        XCTAssertNil(anonymous["Cookie"])
        XCTAssertNil(anonymous["X-CSRFToken"])
        let signed = InstagramPost.apiHeaders(shortcode: "abc", cookies: ["sessionid": "S", "csrftoken": "C"])
        XCTAssertEqual(signed["Cookie"], "csrftoken=C; sessionid=S")
        XCTAssertEqual(signed["X-CSRFToken"], "C")
        let body = String(decoding: InstagramPost.graphQLBody(shortcode: "abc"), as: UTF8.self)
        XCTAssertTrue(body.contains("doc_id=8845758582119845"))
        XCTAssertTrue(body.contains("%22shortcode%22%3A%22abc%22") || body.contains("%22shortcode%22:%22abc%22"), body)
    }

    // MARK: Signed-in answers

    static let infoCarousel = """
    {"items":[{"media_type":8,"taken_at":1765000000,"user":{"username":"froglover"},"caption":{"text":"Three frogs"},
      "carousel_media":[
        {"media_type":1,"image_versions2":{"candidates":[{"width":640,"height":640,"url":"https://scontent-xx.cdninstagram.com/a640.jpg"},{"width":1440,"height":1440,"url":"https://scontent-xx.cdninstagram.com/a1440.jpg"}]}},
        {"media_type":2,"video_versions":[{"width":720,"height":1280,"url":"https://scontent-xx.cdninstagram.com/b.mp4"},{"width":480,"height":854,"url":"https://scontent-xx.cdninstagram.com/b-small.mp4"}],
         "image_versions2":{"candidates":[{"width":720,"height":1280,"url":"https://scontent-xx.cdninstagram.com/b.jpg"}]}},
        {"media_type":1,"image_versions2":{"candidates":[{"width":1080,"height":1350,"url":"https://scontent-xx.cdninstagram.com/c.jpg"}]}}
      ]}],"status":"ok"}
    """

    func testInfoAnswerWithAMixedCarousel() throws {
        let p = try XCTUnwrap(InstagramPost.parseInfo(Data(Self.infoCarousel.utf8)))
        XCTAssertEqual(p.author, "@froglover")
        XCTAssertEqual(p.caption, "Three frogs")
        XCTAssertEqual(p.media.map(\.kind), [.image, .video, .image])
        XCTAssertEqual(p.media.map { $0.url.lastPathComponent }, ["a1440.jpg", "b.mp4", "c.jpg"])
    }

    func testInfoAnswerWithAReel() throws {
        let reel = #"{"items":[{"media_type":2,"user":{"username":"f"},"video_versions":[{"width":1080,"height":1920,"url":"https://scontent-xx.cdninstagram.com/r.mp4"}],"image_versions2":{"candidates":[{"width":1080,"height":1920,"url":"https://scontent-xx.cdninstagram.com/r.jpg"}]}}]}"#
        let p = try XCTUnwrap(InstagramPost.parseInfo(Data(reel.utf8)))
        XCTAssertEqual(p.media, [SavedPostMedia(kind: .video, url: URL(string: "https://scontent-xx.cdninstagram.com/r.mp4")!)])
        XCTAssertEqual(p.thumbnail?.lastPathComponent, "r.jpg")
        XCTAssertNil(InstagramPost.parseInfo(Data(#"{"message":"Please wait a few minutes before you try again.","require_login":true,"status":"fail"}"#.utf8)))
    }

    func testGraphQLAnswer() throws {
        let data = try JSONSerialization.data(withJSONObject: ["data": ["xdt_shortcode_media": Self.carousel]])
        let parsed = try XCTUnwrap(InstagramPost.parseGraphQL(data))
        XCTAssertEqual(parsed.post.media.count, 3)
        XCTAssertEqual(parsed.hidden, 0)
    }

    // MARK: Web view

    func testHarvestKeepsThePostsOwnMediaInOrder() {
        let h = SavedHarvest(items: [
            .init(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/t51.2885-19/profile.jpg")!),
            .init(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/t51.29350-15/one.jpg?size=1")!),
            .init(kind: .video, url: URL(string: "https://instagram.fxyz1-1.fna.fbcdn.net/o1/v/two.mp4")!),
            .init(kind: .image, url: URL(string: "https://scontent-xx.cdninstagram.com/v/t51.29350-15/one.jpg?size=2")!),
            .init(kind: .image, url: URL(string: "https://static.cdninstagram.com/rsrc/logo.png")!),
            .init(kind: .image, url: URL(string: "https://evil.example/x.jpg")!),
            .init(kind: .image, url: URL(string: "http://scontent-xx.cdninstagram.com/insecure.jpg")!),
        ], blobVideos: 1)
        XCTAssertEqual(InstagramPost.media(fromHarvest: h).map { $0.url.lastPathComponent }, ["one.jpg", "two.mp4"])
    }
}
