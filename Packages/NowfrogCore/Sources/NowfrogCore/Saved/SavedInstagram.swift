import Foundation

// Instagram, verified from a PC on 2026-12-11 (Safari iPhone user agent, no login):
// - `/p/<code>/embed/captioned/` answers 200. Carousels and most reels carry their data in `contextJSON` →
//   `gql_data.shortcode_media` (`edge_sidecar_to_children`, `display_url`, `video_url`); a single photo has
//   `contextJSON: null` and only its `<img class="EmbeddedMediaImage" srcset>`; some reels have `is_video` but no
//   `video_url` (the embed shows a still).
// - `/api/v1/media/<id>/info/` and `/graphql/query` answer 401 `require_login` without a session: they need Andrea's
//   cookies (Saved › Sign in to Instagram).
// - The CDN (`*.cdninstagram.com`, `*.fbcdn.net`) serves `display_url` and `video_url` (MP4 with its sound) to anyone.

/// What the public embed page gave.
public struct InstagramEmbed: Equatable, Sendable {
    public var post: SavedPost
    /// The media id (`gql_data.shortcode_media.id`), for the API.
    public var mediaID: String?
    /// Videos the embed shows only as a still: their file needs a signed-in request.
    public var hiddenVideos: Int
    /// "data" (contextJSON) or "markup" (the page's image only).
    public var source: String
}

public enum InstagramPost {
    /// The web app's id, sent by instagram.com's own pages with every API call.
    public static let appID = "936619743392459"
    /// `PolarisPostActionLoadPostQueryQuery`, the post page's own query (it may change: the API is tried first).
    public static let postDocID = "8845758582119845"

    public static func embedURL(shortcode: String) -> URL {
        URL(string: "https://www.instagram.com/p/\(shortcode)/embed/captioned/")!
    }

    public static func infoURL(mediaID: String) -> URL {
        URL(string: "https://www.instagram.com/api/v1/media/\(mediaID)/info/")!
    }

    public static let graphQLURL = URL(string: "https://www.instagram.com/graphql/query")!

    /// The shortcode is the media id in base 64 (`A–Z a–z 0–9 - _`). Longer codes (private posts) start with it.
    public static func mediaID(shortcode: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let code = shortcode.count > 11 ? String(shortcode.prefix(11)) : shortcode
        guard !code.isEmpty else { return nil }
        var id: UInt64 = 0
        for ch in code {
            guard let i = alphabet.firstIndex(of: ch) else { return nil }
            let (m, o1) = id.multipliedReportingOverflow(by: 64)
            let (s, o2) = m.addingReportingOverflow(UInt64(i))
            if o1 || o2 { return nil }
            id = s
        }
        return String(id)
    }

    /// Headers of instagram.com's own API calls; the cookies (and the CSRF token they hold) only when signed in.
    public static func apiHeaders(shortcode: String, cookies: [String: String]?) -> [String: String] {
        var h = [
            "X-IG-App-ID": appID,
            "X-ASBD-ID": "129477",
            "X-Requested-With": "XMLHttpRequest",
            "Referer": "https://www.instagram.com/p/\(shortcode)/",
            "Origin": "https://www.instagram.com",
            "Accept": "*/*",
        ]
        if let cookies, !cookies.isEmpty {
            h["Cookie"] = cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            if let csrf = cookies["csrftoken"] { h["X-CSRFToken"] = csrf }
        }
        return h
    }

    public static func graphQLBody(shortcode: String) -> Data {
        let variables = #"{"shortcode":"\#(shortcode)","fetch_tagged_user_count":null,"hoisted_comment_id":null,"hoisted_reply_id":null}"#
        var c = URLComponents()
        c.queryItems = [URLQueryItem(name: "variables", value: variables), URLQueryItem(name: "doc_id", value: postDocID)]
        let encoded = (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return Data(encoded.utf8)
    }

    // MARK: Embed

    /// The public embed page: its data (`contextJSON`) when present, else its markup.
    public static func parseEmbed(html: String) -> SavedPost? {
        embed(html: html)?.post
    }

    public static func embed(html: String) -> InstagramEmbed? {
        if let media = contextMedia(html), let parsed = post(fromShortcodeMedia: media) {
            return InstagramEmbed(post: parsed.post, mediaID: JSONPath.string(media, "id"), hiddenVideos: parsed.hidden, source: "data")
        }
        guard let post = fromMarkup(html) else { return nil }
        return InstagramEmbed(post: post, mediaID: nil, hiddenVideos: 0, source: "markup")
    }

    /// `gql_data.shortcode_media` of the first `"contextJSON":"…"` that holds one (a single photo has `null`).
    static func contextMedia(_ html: String) -> [String: Any]? {
        var search = html.startIndex..<html.endIndex
        while let r = html.range(of: #""contextJSON":""#, range: search) {
            search = r.upperBound..<html.endIndex
            // the JSON is a string inside JSON: read to the closing unescaped quote
            var raw = ""
            var escaped = false
            for ch in html[r.upperBound...] {
                if escaped { raw.append("\\"); raw.append(ch); escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" { break }
                raw.append(ch)
            }
            guard let inner = try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: [.fragmentsAllowed]) as? String,
                  let obj = try? JSONSerialization.jsonObject(with: Data(inner.utf8)),
                  let media = JSONPath.value(obj, "gql_data.shortcode_media") as? [String: Any] else { continue }
            return media
        }
        return nil
    }

    /// A `shortcode_media` object (embed data, GraphQL): every photo and video in order; a video without its address
    /// is kept as its still and counted in `hidden`.
    static func post(fromShortcodeMedia media: [String: Any]) -> (post: SavedPost, hidden: Int)? {
        var post = SavedPost(site: "Instagram")
        post.author = JSONPath.string(media, "owner.username").map { "@" + $0 }
        post.caption = JSONPath.string(media, "edge_media_to_caption.edges.0.node.text")
        post.published = JSONPath.double(media, "taken_at_timestamp").map { Date(timeIntervalSince1970: $0) }
        post.thumbnail = (JSONPath.string(media, "display_url") ?? JSONPath.string(media, "thumbnail_src")).flatMap(URL.init(string:))
        let nodes: [[String: Any]]
        if let edges = JSONPath.value(media, "edge_sidecar_to_children.edges") as? [[String: Any]], !edges.isEmpty {
            nodes = edges.compactMap { $0["node"] as? [String: Any] }
        } else {
            nodes = [media]
        }
        var hidden = 0
        for n in nodes {
            let isVideo = (n["is_video"] as? Bool) == true || (n["__typename"] as? String) == "GraphVideo"
            if isVideo, let v = (n["video_url"] as? String).flatMap(URL.init(string:)) {
                post.media.append(SavedPostMedia(kind: .video, url: v))
                continue
            }
            if isVideo { hidden += 1 }
            if let d = bestDisplay(n) { post.media.append(SavedPostMedia(kind: .image, url: d)) }
        }
        if post.media.isEmpty && post.caption == nil && post.author == nil { return nil }
        return (post, hidden)
    }

    /// The largest of `display_resources`, else `display_url`.
    private static func bestDisplay(_ node: [String: Any]) -> URL? {
        if let resources = node["display_resources"] as? [[String: Any]],
           let best = resources.max(by: { (($0["config_width"] as? NSNumber)?.intValue ?? 0) < (($1["config_width"] as? NSNumber)?.intValue ?? 0) }),
           let src = (best["src"] as? String).flatMap(URL.init(string:)),
           (((best["config_width"] as? NSNumber)?.intValue) ?? 0) > 0 {
            return src
        }
        return (node["display_url"] as? String).flatMap(URL.init(string:))
    }

    private static func fromMarkup(_ html: String) -> SavedPost? {
        var image: URL?
        var author: String?
        var caption = ""
        var inCaption = 0
        var inUser = false
        var afterUser = false
        var depth = 0
        for t in HTMLText.tokenize(html) {
            switch t {
            case .open(let name, let a):
                let cls = (a["class"] ?? "")
                if name == "img", image == nil, cls.contains("EmbeddedMediaImage") {
                    image = largest(srcset: a["srcset"]) ?? a["src"].flatMap(cleanAddress)
                }
                if inCaption > 0 && name == "div" && cls.contains("CaptionComments") { inCaption = -1 }
                if name == "div" && cls.split(separator: " ").contains("Caption") && inCaption == 0 { inCaption = 1; depth = 0 }
                if inCaption > 0 && name == "div" { depth += 1 }
                if inCaption > 0 && name == "a" && cls.contains("CaptionUsername") { inUser = true }
                if inCaption > 0 && name == "br" && afterUser { caption += "\n" }
            case .close(let name):
                if inUser && name == "a" { inUser = false; afterUser = true }
                if inCaption > 0 && name == "div" { depth -= 1; if depth <= 0 { inCaption = -1 } }
            case .text(let s):
                if inUser { author = (author ?? "") + s } else if inCaption > 0 && afterUser { caption += s }
            }
        }
        guard let image else { return nil }
        var post = SavedPost(site: "Instagram")
        post.author = author.map { "@" + HTMLText.collapse($0) }
        post.caption = caption.split(separator: "\n").map { HTMLText.collapse(String($0)) }.filter { !$0.isEmpty }
            .joined(separator: "\n").nilIfEmptyString
        post.media = [SavedPostMedia(kind: .image, url: image)]
        post.thumbnail = image
        return post
    }

    /// The widest candidate of a `srcset` ("url 640w, url 1080w").
    static func largest(srcset: String?) -> URL? {
        guard let srcset, !srcset.isEmpty else { return nil }
        var best: (URL, Int)?
        for candidate in srcset.split(separator: ",") {
            let parts = candidate.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            guard let first = parts.first, let url = cleanAddress(String(first)) else { continue }
            let width = parts.dropFirst().first.flatMap { Int($0.dropLast()) } ?? 0
            if best == nil || width > best!.1 { best = (url, width) }
        }
        return best?.0
    }

    // MARK: Signed-in answers

    /// `/api/v1/media/<id>/info/`: `items[0]`, a photo (1), a video (2) or a carousel (8) of both.
    public static func parseInfo(_ data: Data) -> SavedPost? {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let item = JSONPath.value(obj, "items.0") as? [String: Any] else { return nil }
        return post(fromItem: item)
    }

    /// One item of the API's answers (a post, a reel, a story).
    static func post(fromItem item: [String: Any]) -> SavedPost? {
        var post = SavedPost(site: "Instagram")
        post.author = JSONPath.string(item, "user.username").map { "@" + $0 }
        post.caption = JSONPath.string(item, "caption.text")
        post.published = JSONPath.double(item, "taken_at").map { Date(timeIntervalSince1970: $0) }
        let nodes = (item["carousel_media"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 } ?? [item]
        for n in nodes {
            if let video = bestCandidate(n["video_versions"] as? [[String: Any]]) {
                post.media.append(SavedPostMedia(kind: .video, url: video))
            } else if let image = bestCandidate(JSONPath.value(n, "image_versions2.candidates") as? [[String: Any]]) {
                post.media.append(SavedPostMedia(kind: .image, url: image))
            }
        }
        post.thumbnail = bestCandidate(JSONPath.value(item, "image_versions2.candidates") as? [[String: Any]])
            ?? bestCandidate(JSONPath.value(nodes.first, "image_versions2.candidates") as? [[String: Any]])
        return post.media.isEmpty ? nil : post
    }

    private static func bestCandidate(_ list: [[String: Any]]?) -> URL? {
        guard let list, !list.isEmpty else { return nil }
        let best = list.max { a, b in
            let wa = ((a["width"] as? NSNumber)?.intValue ?? 0) * ((a["height"] as? NSNumber)?.intValue ?? 0)
            let wb = ((b["width"] as? NSNumber)?.intValue ?? 0) * ((b["height"] as? NSNumber)?.intValue ?? 0)
            return wa < wb
        }
        return (best?["url"] as? String).flatMap(URL.init(string:))
    }

    /// The post page's GraphQL answer: `data.xdt_shortcode_media` (the embed's shape).
    public static func parseGraphQL(_ data: Data) -> (post: SavedPost, hidden: Int)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let media = (JSONPath.value(obj, "data.xdt_shortcode_media") ?? JSONPath.value(obj, "data.shortcode_media")) as? [String: Any]
        return media.flatMap(post(fromShortcodeMedia:))
    }

    // MARK: The page in a web view

    /// What a rendered post page shows, kept to the post's own media: Instagram's CDN only, no profile pictures
    /// (`t51.2885-19`, `s150x150`), each address once (the query differs between sizes).
    public static func media(fromHarvest h: SavedHarvest) -> [SavedPostMedia] {
        func isCDN(_ url: URL) -> Bool {
            let host = (url.host ?? "").lowercased()
            // static.cdninstagram.com serves the site's own logos and sprites
            return url.scheme?.lowercased() == "https" && !host.hasPrefix("static.")
                && (host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net"))
        }
        func isProfile(_ url: URL) -> Bool {
            let s = url.absoluteString
            return s.contains("t51.2885-19") || s.contains("s150x150") || s.contains("s320x320")
        }
        var seen: Set<String> = []
        var out: [SavedPostMedia] = []
        for item in h.items where isCDN(item.url) && !isProfile(item.url) {
            guard seen.insert(item.url.path).inserted else { continue }
            out.append(SavedPostMedia(kind: item.kind, url: item.url))
        }
        return out
    }
}
