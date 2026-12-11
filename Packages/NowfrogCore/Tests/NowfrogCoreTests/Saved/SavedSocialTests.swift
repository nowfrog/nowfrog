import XCTest
@testable import NowfrogCore

/// Public endpoints and page data of Reddit, X, TikTok and Instagram, parsed from fixture answers.
final class SavedSocialTests: XCTestCase {
    // MARK: Reddit

    static let redditImage = """
    [{"kind":"Listing","data":{"children":[{"kind":"t3","data":{
      "title":"Sunset over the lake","author":"froggy","subreddit_name_prefixed":"r/pics","selftext":"Taken last night.",
      "created_utc":1765360800.0,"url":"https://i.redd.it/abc123.jpg","post_hint":"image","is_video":false,
      "permalink":"/r/pics/comments/xyz/sunset_over_the_lake/",
      "preview":{"images":[{"source":{"url":"https://preview.redd.it/abc123.jpg?width=1080&amp;s=sig","width":1080,"height":720}}]}
    }}]}},{"kind":"Listing","data":{"children":[]}}]
    """

    func testRedditImagePost() throws {
        let post = try XCTUnwrap(RedditPost.parse(Data(Self.redditImage.utf8)))
        XCTAssertEqual(post.site, "Reddit")
        XCTAssertEqual(post.title, "Sunset over the lake")
        XCTAssertEqual(post.author, "u/froggy · r/pics")
        XCTAssertEqual(post.caption, "Taken last night.")
        XCTAssertEqual(post.published, Date(timeIntervalSince1970: 1765360800))
        XCTAssertEqual(post.media, [SavedPostMedia(kind: .image, url: URL(string: "https://i.redd.it/abc123.jpg")!)])
        XCTAssertEqual(post.thumbnail, URL(string: "https://preview.redd.it/abc123.jpg?width=1080&s=sig"))
    }

    func testRedditVideoGalleryAndCrosspost() throws {
        let video = """
        [{"data":{"children":[{"data":{"title":"Clip","author":"a","subreddit_name_prefixed":"r/v","created_utc":1,"is_video":true,
          "url":"https://v.redd.it/vid42","secure_media":{"reddit_video":{"fallback_url":"https://v.redd.it/vid42/DASH_720.mp4?source=fallback","has_audio":true,"duration":12}}}}]}}]
        """
        let v = try XCTUnwrap(RedditPost.parse(Data(video.utf8)))
        XCTAssertEqual(v.media.count, 1)
        XCTAssertEqual(v.media[0].kind, .video)
        XCTAssertEqual(v.media[0].url, URL(string: "https://v.redd.it/vid42/DASH_720.mp4"))
        XCTAssertEqual(v.media[0].audioCandidates, [URL(string: "https://v.redd.it/vid42/DASH_AUDIO_128.mp4")!,
                                                    URL(string: "https://v.redd.it/vid42/DASH_AUDIO_64.mp4")!,
                                                    URL(string: "https://v.redd.it/vid42/DASH_audio.mp4")!])

        let gallery = """
        [{"data":{"children":[{"data":{"title":"Album","author":"b","subreddit_name_prefixed":"r/g","created_utc":2,"is_gallery":true,
          "gallery_data":{"items":[{"media_id":"m2"},{"media_id":"m1"}]},
          "media_metadata":{"m1":{"status":"valid","e":"Image","m":"image/png","s":{"u":"https://preview.redd.it/m1.png?width=800&amp;s=a"}},
                            "m2":{"status":"valid","e":"AnimatedImage","m":"image/gif","s":{"mp4":"https://preview.redd.it/m2.gif?format=mp4&amp;s=b","gif":"https://i.redd.it/m2.gif"}}}}}]}}]
        """
        let g = try XCTUnwrap(RedditPost.parse(Data(gallery.utf8)))
        XCTAssertEqual(g.media.map(\.kind), [.video, .image], "gallery order kept")
        XCTAssertEqual(g.media.map(\.url.absoluteString), ["https://preview.redd.it/m2.gif?format=mp4&s=b", "https://i.redd.it/m1.png"])

        let cross = """
        [{"data":{"children":[{"data":{"title":"Shared","author":"c","subreddit_name_prefixed":"r/c","created_utc":3,"is_video":false,
          "url":"https://www.reddit.com/r/v/comments/1/clip/","crosspost_parent_list":[{"is_video":true,
          "secure_media":{"reddit_video":{"fallback_url":"https://v.redd.it/orig/DASH_480.mp4?source=fallback","has_audio":false}}}]}}]}}]
        """
        let c = try XCTUnwrap(RedditPost.parse(Data(cross.utf8)))
        XCTAssertEqual(c.media.first?.url, URL(string: "https://v.redd.it/orig/DASH_480.mp4"))
        XCTAssertEqual(c.media.first?.audioCandidates, [], "no audio track")
    }

    func testRedditTextPostHasNoMedia() throws {
        let text = """
        [{"data":{"children":[{"data":{"title":"Question","author":"d","subreddit_name_prefixed":"r/swift","created_utc":4,"is_self":true,
          "selftext":"How do actors work?","url":"https://www.reddit.com/r/swift/comments/q/question/","is_video":false}}]}}]
        """
        let p = try XCTUnwrap(RedditPost.parse(Data(text.utf8)))
        XCTAssertTrue(p.media.isEmpty)
        XCTAssertEqual(p.caption, "How do actors work?")
        XCTAssertNil(RedditPost.parse(Data("<html>blocked</html>".utf8)))
    }

    func testRedditJSONAddress() {
        XCTAssertEqual(RedditPost.jsonURL(URL(string: "https://www.reddit.com/r/pics/comments/xyz/sunset/?utm_source=share")!),
                       URL(string: "https://www.reddit.com/r/pics/comments/xyz/sunset.json?raw_json=1"))
        XCTAssertEqual(RedditPost.jsonURL(URL(string: "https://old.reddit.com/r/pics/comments/xyz/")!),
                       URL(string: "https://www.reddit.com/r/pics/comments/xyz.json?raw_json=1"))
        XCTAssertEqual(RedditPost.jsonURL(URL(string: "https://redd.it/xyz")!), URL(string: "https://www.reddit.com/comments/xyz.json?raw_json=1"))
        XCTAssertNil(RedditPost.jsonURL(URL(string: "https://www.reddit.com/r/pics/s/AbCdEf")!), "share links need the page first")
    }

    // MARK: X

    func testXTokenMatchesTheWebEmbed() {
        // the values JavaScript gives for ((id / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, '')
        XCTAssertEqual(XPost.token(for: "1790000000000000000"), "4c7g8auqyik")
        XCTAssertEqual(XPost.token(for: "20"), "6dq1a2xwd93")
        XCTAssertEqual(XPost.token(for: "1234567890123456789"), "2zqic77uqyk")
        XCTAssertEqual(XPost.token(for: "1866000000000000001"), "4iu7mmiovn")
        XCTAssertEqual(XPost.syndicationURL(id: "20").absoluteString,
                       "https://cdn.syndication.twimg.com/tweet-result?id=20&lang=en&token=6dq1a2xwd93")
    }

    func testXPostWithPhotosAndVideo() throws {
        let json = """
        {"__typename":"Tweet","created_at":"2025-12-01T10:00:00.000Z","id_str":"1790000000000000000",
         "text":"Look at this frog https://t.co/abc https://t.co/def",
         "user":{"name":"Frog Fan","screen_name":"frogfan"},
         "mediaDetails":[
           {"type":"photo","media_url_https":"https://pbs.twimg.com/media/AAA.jpg"},
           {"type":"video","media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/BBB.jpg",
            "video_info":{"variants":[{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/a.m3u8"},
              {"bitrate":632000,"content_type":"video/mp4","url":"https://video.twimg.com/ext_tw_video/1/pu/vid/480x270/low.mp4?tag=12"},
              {"bitrate":2176000,"content_type":"video/mp4","url":"https://video.twimg.com/ext_tw_video/1/pu/vid/1280x720/high.mp4?tag=12"}]}}]}
        """
        let p = try XCTUnwrap(XPost.parse(Data(json.utf8)))
        XCTAssertEqual(p.site, "X")
        XCTAssertEqual(p.author, "Frog Fan (@frogfan)")
        XCTAssertEqual(p.caption, "Look at this frog")
        XCTAssertEqual(p.published, ISO8601DateFormatter().date(from: "2025-12-01T10:00:00Z"))
        XCTAssertEqual(p.media, [SavedPostMedia(kind: .image, url: URL(string: "https://pbs.twimg.com/media/AAA.jpg?name=orig")!),
                                 SavedPostMedia(kind: .video, url: URL(string: "https://video.twimg.com/ext_tw_video/1/pu/vid/1280x720/high.mp4?tag=12")!)])
        XCTAssertEqual(p.thumbnail, URL(string: "https://pbs.twimg.com/media/AAA.jpg"))
        XCTAssertNil(XPost.parse(Data("{}".utf8)), "a missing or deleted post")
    }

    func testXOEmbedFallback() throws {
        let json = #"{"author_name":"Frog Fan","author_url":"https://twitter.com/frogfan","html":"<blockquote class=\"twitter-tweet\"><p lang=\"en\" dir=\"ltr\">Look at this frog &amp; friends <a href=\"https://t.co/x\">pic.twitter.com/x</a></p>&mdash; Frog Fan (@frogfan) <a href=\"https://twitter.com/frogfan/status/1\">December 1, 2025</a></blockquote>"}"#
        let p = try XCTUnwrap(XPost.parseOEmbed(Data(json.utf8)))
        XCTAssertEqual(p.author, "Frog Fan")
        XCTAssertEqual(p.caption, "Look at this frog & friends")
        XCTAssertTrue(p.media.isEmpty)
    }

    // MARK: TikTok

    func testTikTokPageData() throws {
        let html = """
        <html><head></head><body><script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">
        {"__DEFAULT_SCOPE__":{"webapp.video-detail":{"itemInfo":{"itemStruct":{"id":"7300000000000000000","desc":"Frog dance #frog",
         "createTime":"1700000000","author":{"uniqueId":"froggy","nickname":"Froggy"},
         "video":{"playAddr":"https://v16-webapp.tiktok.com/play.mp4?a=1\\u0026b=2","downloadAddr":"https://v16-webapp.tiktok.com/dl.mp4","cover":"https://p16.tiktokcdn.com/cover.jpg","duration":15}}}}}}
        </script></body></html>
        """
        let p = try XCTUnwrap(TikTokPost.parse(html: html))
        XCTAssertEqual(p.site, "TikTok")
        XCTAssertEqual(p.author, "Froggy (@froggy)")
        XCTAssertEqual(p.caption, "Frog dance #frog")
        XCTAssertEqual(p.published, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(p.media.count, 1)
        XCTAssertEqual(p.media[0].kind, .video)
        XCTAssertEqual(p.media[0].url, URL(string: "https://v16-webapp.tiktok.com/play.mp4?a=1&b=2"))
        XCTAssertEqual(p.media[0].headers["Referer"], "https://www.tiktok.com/")
        XCTAssertEqual(p.thumbnail, URL(string: "https://p16.tiktokcdn.com/cover.jpg"))
    }

    func testTikTokPhotoPostAndOEmbed() throws {
        let html = """
        <script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">{"__DEFAULT_SCOPE__":{"webapp.video-detail":{"itemInfo":{"itemStruct":{
         "desc":"Two photos","author":{"uniqueId":"u"},"video":{"playAddr":""},
         "imagePost":{"images":[{"imageURL":{"urlList":["https://p16.test/1.jpeg","https://p19.test/1.jpeg"]}},{"imageURL":{"urlList":["https://p16.test/2.jpeg"]}}]}}}}}}</script>
        """
        let p = try XCTUnwrap(TikTokPost.parse(html: html))
        XCTAssertEqual(p.media.map(\.url.absoluteString), ["https://p16.test/1.jpeg", "https://p16.test/2.jpeg"])
        XCTAssertEqual(p.media.map(\.kind), [.image, .image])
        XCTAssertNil(TikTokPost.parse(html: "<html>captcha</html>"))

        let oembed = #"{"title":"Frog dance #frog","author_name":"Froggy","author_unique_id":"froggy","thumbnail_url":"https://p16.test/t.jpg"}"#
        let o = try XCTUnwrap(TikTokPost.parseOEmbed(Data(oembed.utf8)))
        XCTAssertEqual(o.caption, "Frog dance #frog")
        XCTAssertEqual(o.author, "Froggy (@froggy)")
        XCTAssertEqual(o.thumbnail, URL(string: "https://p16.test/t.jpg"))
        XCTAssertTrue(o.media.isEmpty)
    }

    // MARK: Instagram

    func testInstagramEmbedWithCarousel() throws {
        let context = #"{"context":{"media_id":"1"},"gql_data":{"shortcode_media":{"__typename":"GraphSidecar","owner":{"username":"froglover"},"taken_at_timestamp":1765000000,"display_url":"https://scontent.test/cover.jpg","edge_media_to_caption":{"edges":[{"node":{"text":"Pond day 🐸"}}]},"edge_sidecar_to_children":{"edges":[{"node":{"is_video":false,"display_url":"https://scontent.test/1.jpg?a=1&b=2"}},{"node":{"is_video":true,"display_url":"https://scontent.test/2-thumb.jpg","video_url":"https://scontent.test/2.mp4"}}]}}}}"#
        let escaped = context.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "/", with: "\\/").replacingOccurrences(of: "&", with: "\\u0026")
        let html = #"<html><body><script>window.__additionalDataLoaded('extra',{"contextJSON":"\#(escaped)"});</script></body></html>"#
        let p = try XCTUnwrap(InstagramPost.parseEmbed(html: html))
        XCTAssertEqual(p.site, "Instagram")
        XCTAssertEqual(p.author, "@froglover")
        XCTAssertEqual(p.caption, "Pond day 🐸")
        XCTAssertEqual(p.published, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(p.media, [SavedPostMedia(kind: .image, url: URL(string: "https://scontent.test/1.jpg?a=1&b=2")!),
                                 SavedPostMedia(kind: .video, url: URL(string: "https://scontent.test/2.mp4")!)])
        XCTAssertEqual(p.thumbnail, URL(string: "https://scontent.test/cover.jpg"))
    }

    func testInstagramEmbedMarkupWithoutData() throws {
        let html = """
        <div class="Embed"><img class="EmbeddedMediaImage" alt="Photo by Frog" src="https://scontent.test/only.jpg?x=1&amp;y=2">
        <div class="Caption"><a class="CaptionUsername" href="https://www.instagram.com/froglover/">froglover</a><br><br>Pond day &amp; sun<div class="CaptionComments">View all</div></div></div>
        """
        let p = try XCTUnwrap(InstagramPost.parseEmbed(html: html))
        XCTAssertEqual(p.author, "@froglover")
        XCTAssertEqual(p.caption, "Pond day & sun")
        XCTAssertEqual(p.media, [SavedPostMedia(kind: .image, url: URL(string: "https://scontent.test/only.jpg?x=1&y=2")!)])
        XCTAssertNil(InstagramPost.parseEmbed(html: "<html><body>Log in</body></html>"))
        XCTAssertEqual(InstagramPost.embedURL(shortcode: "C1a2B3c4D5e"), URL(string: "https://www.instagram.com/p/C1a2B3c4D5e/embed/captioned/"))
    }

    // MARK: Open Graph fallback

    func testOpenGraphFallbackGivesCaptionAuthorAndPreview() {
        let html = """
        <meta property="og:title" content="Frog Lover on Instagram: &quot;Pond day&quot;">
        <meta property="og:description" content="1,234 likes, 56 comments - froglover on December 1, 2025: &quot;Pond day, sunny and warm&quot;. ">
        <meta property="og:image" content="https://scontent.test/preview.jpg">
        """
        let p = SavedPost.fromOpenGraph(MetaTags.parse(html), site: "Instagram", base: URL(string: "https://www.instagram.com/p/x/")!)
        XCTAssertEqual(p.caption, "Pond day, sunny and warm")
        XCTAssertEqual(p.author, "@froglover")
        XCTAssertEqual(p.thumbnail, URL(string: "https://scontent.test/preview.jpg"))
        XCTAssertTrue(p.media.isEmpty, "a preview image is not the post's media")

        let video = SavedPost.fromOpenGraph(MetaTags.parse(#"<meta property="og:video:secure_url" content="https://cdn.test/v.mp4"><meta property="og:description" content="Plain text">"#),
                                             site: "Site", base: URL(string: "https://site.test/")!)
        XCTAssertEqual(video.media, [SavedPostMedia(kind: .video, url: URL(string: "https://cdn.test/v.mp4")!)])
        XCTAssertEqual(video.caption, "Plain text")
    }

    // MARK: YouTube engine answer

    func testYouTubeEngineAnswerDecodes() throws {
        let json = """
        {"id":"aqz-KE-bpKQ","title":"Big Buck Bunny","author":"Blender","channelId":"UCSMOQeBJ2RAnuFungnQOxLg","durationSec":635,
         "description":"A short film.","thumbnail":"https://i.ytimg.com/vi/aqz-KE-bpKQ/maxresdefault.jpg",
         "captions":[{"lang":"en","name":"English (auto-generated)","url":"https://www.youtube.com/api/timedtext?v=aqz","auto":true}],
         "video":{"url":"https://rr1.googlevideo.com/v?itag=299","mimeType":"video/mp4; codecs=\\"avc1.64002a\\"","itag":299,"height":1080,"contentLength":282209171},
         "audio":{"url":"https://rr1.googlevideo.com/a?itag=140","mimeType":"audio/mp4","itag":140,"contentLength":10276186},
         "muxed":null,"client":"VISIONOS"}
        """
        let v = try JSONDecoder().decode(SavedYouTubeVideo.self, from: Data(json.utf8))
        XCTAssertEqual(v.title, "Big Buck Bunny")
        XCTAssertEqual(v.video?.height, 1080)
        XCTAssertEqual(v.audio?.itag, 140)
        XCTAssertNil(v.muxed)
        XCTAssertEqual(v.captions.first?.auto, true)
        XCTAssertNil(v.publishDate)
    }

    func testYouTubeOEmbedFallback() throws {
        let json = #"{"title":"Big Buck Bunny","author_name":"Blender","thumbnail_url":"https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg"}"#
        let p = try XCTUnwrap(SavedPost.parseYouTubeOEmbed(Data(json.utf8)))
        XCTAssertEqual(p.title, "Big Buck Bunny")
        XCTAssertEqual(p.author, "Blender")
        XCTAssertEqual(p.thumbnail, URL(string: "https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg"))
    }

    func testWebVTTToText() {
        let vtt = """
        WEBVTT
        Kind: captions
        Language: en

        00:00:00.000 --> 00:00:02.000 align:start position:0%
        Hello <c>there</c>

        00:00:02.000 --> 00:00:04.000
        Hello there
        general Kenobi
        """
        XCTAssertEqual(SavedCaptions.text(fromVTT: vtt), "Hello there\ngeneral Kenobi")
    }
}
