import Foundation

/// One photo or video of a post.
public struct SavedPostMedia: Equatable, Sendable {
    public enum Kind: String, Sendable { case image, video }
    public var kind: Kind
    public var url: URL
    /// A separate sound track to mux in (Reddit videos), tried in order.
    public var audioCandidates: [URL]
    /// Headers the CDN wants (TikTok checks the Referer).
    public var headers: [String: String]

    public init(kind: Kind, url: URL, audioCandidates: [URL] = [], headers: [String: String] = [:]) {
        self.kind = kind
        self.url = url
        self.audioCandidates = audioCandidates
        self.headers = headers
    }
}

/// A public post as nowfrog keeps it: who, what they wrote, when, and its media.
public struct SavedPost: Equatable, Sendable {
    public var site: String
    /// Reddit posts have a title; the others are named after their author and caption.
    public var title: String?
    public var author: String?
    public var caption: String?
    public var published: Date?
    public var media: [SavedPostMedia]
    /// A preview image (kept even when the media cannot be downloaded).
    public var thumbnail: URL?

    public init(site: String, title: String? = nil, author: String? = nil, caption: String? = nil, published: Date? = nil,
                media: [SavedPostMedia] = [], thumbnail: URL? = nil) {
        self.site = site
        self.title = title
        self.author = author
        self.caption = caption
        self.published = published
        self.media = media
        self.thumbnail = thumbnail
    }

    /// The list title: Reddit's own, else "author: first line of the caption".
    public var displayTitle: String? {
        if let title, !title.isEmpty { return title }
        let line = caption?.split(separator: "\n").first.map { String($0.prefix(90)) }
        switch (author, line) {
        case let (a?, l?): return "\(a): \(l)"
        case let (a?, nil): return a
        case let (nil, l?): return l
        default: return nil
        }
    }

    /// What every page shares: og:video / og:image, og:description, the author named in the title or description.
    public static func fromOpenGraph(_ tags: MetaTags, site: String, base: URL) -> SavedPost {
        var post = SavedPost(site: site)
        var description = PageMetadata.clean(tags.first(of: ["og:description", "twitter:description", "description"]))
        // Instagram: `12 likes, 1 comments - user on December 1, 2025: "caption".`
        if let d = description,
           let m = d.range(of: #"^.*? - ([A-Za-z0-9._]+) on [^:]+: [“"](.*)[”"]\.?\s*$"#, options: .regularExpression) {
            let whole = String(d[m])
            if let userRange = whole.range(of: #" - ([A-Za-z0-9._]+) on "#, options: .regularExpression) {
                let user = whole[userRange].dropFirst(3).dropLast(4)
                post.author = "@" + user
            }
            if let q = whole.range(of: #": [“"]"#, options: .regularExpression) {
                var caption = String(whole[q.upperBound...]).trimmingCharacters(in: .whitespaces)
                if caption.hasSuffix(".") { caption.removeLast() }
                if caption.hasSuffix("\"") || caption.hasSuffix("”") { caption.removeLast() }
                description = caption
            }
        }
        post.caption = description
        if post.author == nil, let author = tags.first(of: ["author", "twitter:creator"]) { post.author = author }
        if let v = tags.first(of: ["og:video:secure_url", "og:video:url", "og:video", "twitter:player:stream"]),
           let url = HTMLText.resolve(v, base: base) {
            post.media.append(SavedPostMedia(kind: .video, url: url))
        }
        post.thumbnail = tags.first(of: ["og:image:secure_url", "og:image", "twitter:image"]).flatMap { HTMLText.resolve($0, base: base) }
        return post
    }

    public static func parseYouTubeOEmbed(_ data: Data) -> SavedPost? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let title = o["title"] as? String else { return nil }
        return SavedPost(site: "YouTube", title: title, author: o["author_name"] as? String,
                          thumbnail: (o["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }
}

// MARK: Helpers

enum JSONPath {
    static func value(_ obj: Any?, _ path: String) -> Any? {
        var cur = obj
        for key in path.split(separator: ".") {
            if let i = Int(key), let arr = cur as? [Any] {
                cur = i < arr.count ? arr[i] : nil
            } else {
                cur = (cur as? [String: Any])?[String(key)]
            }
        }
        return cur
    }

    static func string(_ obj: Any?, _ path: String) -> String? {
        let v = value(obj, path)
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func double(_ obj: Any?, _ path: String) -> Double? {
        let v = value(obj, path)
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
}

/// Undoes HTML-attribute escaping in addresses that came through JSON (`&amp;` in Reddit's preview links).
func cleanAddress(_ s: String) -> URL? {
    URL(string: s.replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines))
}

// MARK: Reddit

public enum RedditPost {
    /// The post's JSON (`<permalink>.json`); nil for `/s/` share links, which only the page resolves.
    public static func jsonURL(_ url: URL) -> URL? {
        let host = (url.host ?? "").lowercased()
        var parts = url.path.split(separator: "/").map(String.init)
        if host == "redd.it", let id = parts.first {
            return URL(string: "https://www.reddit.com/comments/\(id).json?raw_json=1")
        }
        guard parts.contains("comments") else { return nil }
        if parts.last?.hasSuffix(".json") == true { parts[parts.count - 1].removeLast(5) }
        return URL(string: "https://www.reddit.com/" + parts.joined(separator: "/") + ".json?raw_json=1")
    }

    public static func parse(_ data: Data) -> SavedPost? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let listing = (obj as? [Any])?.first ?? obj
        guard let post = JSONPath.value(listing, "data.children.0.data") as? [String: Any] else { return nil }
        var out = SavedPost(site: "Reddit")
        out.title = JSONPath.string(post, "title")
        let author = JSONPath.string(post, "author").map { "u/" + $0 }
        let sub = JSONPath.string(post, "subreddit_name_prefixed")
        out.author = [author, sub].compactMap { $0 }.joined(separator: " · ").nilIfEmptyString
        out.caption = JSONPath.string(post, "selftext")
        out.published = JSONPath.double(post, "created_utc").map { Date(timeIntervalSince1970: $0) }
        out.thumbnail = JSONPath.string(post, "preview.images.0.source.url").flatMap(cleanAddress)
        out.media = media(post)
        if out.media.isEmpty, let parent = JSONPath.value(post, "crosspost_parent_list.0") as? [String: Any] {
            out.media = media(parent)
            if out.thumbnail == nil { out.thumbnail = JSONPath.string(parent, "preview.images.0.source.url").flatMap(cleanAddress) }
        }
        return out
    }

    private static func media(_ post: [String: Any]) -> [SavedPostMedia] {
        for key in ["secure_media.reddit_video", "media.reddit_video", "preview.reddit_video_preview"] {
            if let video = JSONPath.value(post, key) as? [String: Any], let raw = video["fallback_url"] as? String,
               var c = URLComponents(string: raw.replacingOccurrences(of: "&amp;", with: "&")) {
                c.query = nil
                guard let url = c.url else { continue }
                let hasAudio = (video["has_audio"] as? Bool) ?? true
                let folder = url.deletingLastPathComponent()
                let audio = hasAudio && key != "preview.reddit_video_preview"
                    ? ["DASH_AUDIO_128.mp4", "DASH_AUDIO_64.mp4", "DASH_audio.mp4"].map { folder.appendingPathComponent($0) } : []
                return [SavedPostMedia(kind: .video, url: url, audioCandidates: audio)]
            }
        }
        if (post["is_gallery"] as? Bool) == true, let items = JSONPath.value(post, "gallery_data.items") as? [[String: Any]],
           let meta = post["media_metadata"] as? [String: Any] {
            var out: [SavedPostMedia] = []
            for item in items {
                guard let id = item["media_id"] as? String, let m = meta[id] as? [String: Any] else { continue }
                if let mp4 = JSONPath.string(m, "s.mp4"), let url = cleanAddress(mp4) {
                    out.append(SavedPostMedia(kind: .video, url: url))
                } else if let u = JSONPath.string(m, "s.u").flatMap(cleanAddress) {
                    out.append(SavedPostMedia(kind: .image, url: original(u)))
                } else if let g = JSONPath.string(m, "s.gif").flatMap(cleanAddress) {
                    out.append(SavedPostMedia(kind: .image, url: g))
                }
            }
            return out
        }
        if let raw = (post["url_overridden_by_dest"] as? String) ?? (post["url"] as? String), let url = cleanAddress(raw) {
            let host = url.host?.lowercased() ?? ""
            let ext = url.pathExtension.lowercased()
            if host == "i.redd.it" || host == "i.imgur.com" || ["jpg", "jpeg", "png", "webp", "gif"].contains(ext) {
                return [SavedPostMedia(kind: .image, url: url)]
            }
            if ext == "mp4" { return [SavedPostMedia(kind: .video, url: url)] }
        }
        return []
    }

    /// `preview.redd.it/<name>?width=…` → `i.redd.it/<name>`, the original upload.
    private static func original(_ url: URL) -> URL {
        guard url.host == "preview.redd.it" else { return url }
        return URL(string: "https://i.redd.it/" + url.lastPathComponent) ?? url
    }
}

// MARK: X

public enum XPost {
    /// The public embed data (the endpoint behind embedded posts on web pages).
    public static func syndicationURL(id: String) -> URL {
        URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(id)&lang=en&token=\(token(for: id))")!
    }

    public static func oembedURL(_ url: URL) -> URL {
        var c = URLComponents(string: "https://publish.twitter.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "omit_script", value: "1")]
        return c.url!
    }

    /// `((id / 1e15) * π).toString(36)` without zeros and the point, as the embed computes it.
    public static func token(for id: String) -> String {
        let value = ((Double(id) ?? 0) / 1e15) * Double.pi
        return radixString(value, radix: 36).filter { $0 != "0" && $0 != "." }
    }

    /// JavaScript's Number.prototype.toString(radix) for a positive double (V8's DoubleToRadixCString).
    static func radixString(_ input: Double, radix: Int) -> String {
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        var integer = input.rounded(.down)
        var fraction = input - integer
        var delta = max(0.5 * (input.nextUp - input), Double.leastNonzeroMagnitude)
        var fractionDigits: [Character] = []
        if fraction >= delta {
            repeat {
                fraction *= Double(radix)
                delta *= Double(radix)
                let digit = Int(fraction)
                fractionDigits.append(chars[digit])
                fraction -= Double(digit)
                if fraction > 0.5 || (fraction == 0.5 && (digit & 1) == 1) {
                    if fraction + delta > 1 {
                        // round up, carrying into earlier digits
                        while true {
                            guard let last = fractionDigits.popLast() else { integer += 1; break }
                            let d = chars.firstIndex(of: last)!
                            if d + 1 < radix {
                                fractionDigits.append(chars[d + 1])
                                break
                            }
                        }
                        break
                    }
                }
            } while fraction >= delta
        }
        var intDigits: [Character] = []
        repeat {
            let remainder = integer.truncatingRemainder(dividingBy: Double(radix))
            intDigits.append(chars[Int(remainder)])
            integer = (integer - remainder) / Double(radix)
        } while integer > 0
        var s = String(intDigits.reversed())
        if !fractionDigits.isEmpty { s += "." + String(fractionDigits) }
        return s
    }

    public static func parse(_ data: Data) -> SavedPost? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["user"] != nil else { return nil }
        var post = SavedPost(site: "X")
        let name = JSONPath.string(o, "user.name"), handle = JSONPath.string(o, "user.screen_name")
        switch (name, handle) {
        case let (n?, h?): post.author = "\(n) (@\(h))"
        case let (n?, nil): post.author = n
        case let (nil, h?): post.author = "@" + h
        default: break
        }
        let text = JSONPath.string(o, "note_tweet.note_tweet_results.result.text") ?? JSONPath.string(o, "text") ?? ""
        post.caption = HTMLText.decodeEntities(stripMediaLinks(text)).nilIfEmptyString
        post.published = JSONPath.string(o, "created_at").flatMap(SavedDates.parse)
        for m in (o["mediaDetails"] as? [[String: Any]]) ?? [] {
            let type = m["type"] as? String
            if type == "photo", let raw = m["media_url_https"] as? String, let url = URL(string: raw + "?name=orig") {
                post.media.append(SavedPostMedia(kind: .image, url: url))
                if post.thumbnail == nil { post.thumbnail = URL(string: raw) }
            } else if type == "video" || type == "animated_gif" {
                let variants = (JSONPath.value(m, "video_info.variants") as? [[String: Any]]) ?? []
                let best = variants.filter { ($0["content_type"] as? String) == "video/mp4" }
                    .max { ((($0["bitrate"] as? NSNumber)?.intValue) ?? 0) < ((($1["bitrate"] as? NSNumber)?.intValue) ?? 0) }
                if let raw = best?["url"] as? String, let url = URL(string: raw) { post.media.append(SavedPostMedia(kind: .video, url: url)) }
                if post.thumbnail == nil { post.thumbnail = (m["media_url_https"] as? String).flatMap(URL.init(string:)) }
            }
        }
        return post
    }

    /// The oEmbed answer: author and text only.
    public static func parseOEmbed(_ data: Data) -> SavedPost? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let html = o["html"] as? String else { return nil }
        var text = ""
        if let start = html.range(of: "<p"), let open = html[start.upperBound...].firstIndex(of: ">"),
           let end = html.range(of: "</p>", range: open..<html.endIndex) {
            text = String(html[html.index(after: open)..<end.lowerBound])
        }
        text = text.replacingOccurrences(of: #"<a [^>]*>pic\.twitter\.com/[^<]*</a>"#, with: "", options: .regularExpression)
        text = HTMLText.collapse(HTMLText.plainText(text.replacingOccurrences(of: "<br>", with: "\n")))
        return SavedPost(site: "X", author: o["author_name"] as? String, caption: text.nilIfEmptyString)
    }

    /// The t.co links X appends for attached media.
    private static func stripMediaLinks(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let r = t.range(of: #"\s*https://t\.co/\w+$"#, options: .regularExpression) {
            t.removeSubrange(r)
        }
        return t
    }
}

// MARK: TikTok

public enum TikTokPost {
    public static func oembedURL(_ url: URL) -> URL {
        var c = URLComponents(string: "https://www.tiktok.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return c.url!
    }

    private static let referer = ["Referer": "https://www.tiktok.com/"]

    /// The post data in the page (`__UNIVERSAL_DATA_FOR_REHYDRATION__`, or the older `SIGI_STATE`).
    public static func parse(html: String) -> SavedPost? {
        var item: [String: Any]?
        if let json = scriptJSON(html, id: "__UNIVERSAL_DATA_FOR_REHYDRATION__") {
            item = JSONPath.value(json, "__DEFAULT_SCOPE__.webapp.video-detail.itemInfo.itemStruct") as? [String: Any]
            if item == nil, let scope = (json as? [String: Any])?["__DEFAULT_SCOPE__"] as? [String: Any],
               let detail = scope["webapp.video-detail"] {
                item = JSONPath.value(detail, "itemInfo.itemStruct") as? [String: Any]
            }
        }
        if item == nil, let json = scriptJSON(html, id: "SIGI_STATE"), let module = (json as? [String: Any])?["ItemModule"] as? [String: Any] {
            item = module.values.first as? [String: Any]
        }
        guard let item else { return nil }
        var post = SavedPost(site: "TikTok")
        let nick = JSONPath.string(item, "author.nickname"), handle = JSONPath.string(item, "author.uniqueId") ?? (item["author"] as? String)
        post.author = author(nick, handle)
        post.caption = JSONPath.string(item, "desc")
        post.published = JSONPath.double(item, "createTime").map { Date(timeIntervalSince1970: $0) }
        post.thumbnail = (JSONPath.string(item, "video.cover") ?? JSONPath.string(item, "video.originCover")).flatMap(URL.init(string:))
        if let images = JSONPath.value(item, "imagePost.images") as? [[String: Any]], !images.isEmpty {
            for image in images {
                if let raw = JSONPath.string(image, "imageURL.urlList.0"), let url = URL(string: raw) {
                    post.media.append(SavedPostMedia(kind: .image, url: url, headers: referer))
                }
            }
            if post.thumbnail == nil { post.thumbnail = post.media.first?.url }
        } else if let raw = JSONPath.string(item, "video.playAddr") ?? JSONPath.string(item, "video.downloadAddr")
                    ?? JSONPath.string(item, "video.bitrateInfo.0.PlayAddr.UrlList.0"), let url = URL(string: raw) {
            post.media.append(SavedPostMedia(kind: .video, url: url, headers: referer))
        }
        return post
    }

    public static func parseOEmbed(_ data: Data) -> SavedPost? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["title"] != nil || o["author_name"] != nil else { return nil }
        return SavedPost(site: "TikTok", author: author(o["author_name"] as? String, o["author_unique_id"] as? String),
                          caption: (o["title"] as? String)?.nilIfEmptyString,
                          thumbnail: (o["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }

    static func author(_ name: String?, _ handle: String?) -> String? {
        switch (name?.nilIfEmptyString, handle?.nilIfEmptyString) {
        case let (n?, h?): return n == h ? "@" + h : "\(n) (@\(h))"
        case let (n?, nil): return n
        case let (nil, h?): return "@" + h
        default: return nil
        }
    }

    static func scriptJSON(_ html: String, id: String) -> Any? {
        let pattern = #"<script[^>]*id=["']"# + NSRegularExpression.escapedPattern(for: id) + #"["'][^>]*>([\s\S]*?)</script>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(ns.substring(with: m.range(at: 1)).utf8))
    }
}

// MARK: Instagram

public enum InstagramPost {
    public static func embedURL(shortcode: String) -> URL {
        URL(string: "https://www.instagram.com/p/\(shortcode)/embed/captioned/")!
    }

    /// The public embed page: its data (`contextJSON`) when present, else its markup.
    public static func parseEmbed(html: String) -> SavedPost? {
        if let post = fromContext(html) { return post }
        return fromMarkup(html)
    }

    private static func fromContext(_ html: String) -> SavedPost? {
        guard let r = html.range(of: #""contextJSON":""#) else { return nil }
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
              let media = JSONPath.value(obj, "gql_data.shortcode_media") as? [String: Any] else { return nil }
        var post = SavedPost(site: "Instagram")
        post.author = JSONPath.string(media, "owner.username").map { "@" + $0 }
        post.caption = JSONPath.string(media, "edge_media_to_caption.edges.0.node.text")
        post.published = JSONPath.double(media, "taken_at_timestamp").map { Date(timeIntervalSince1970: $0) }
        post.thumbnail = JSONPath.string(media, "display_url").flatMap(URL.init(string:))
        let nodes: [[String: Any]]
        if let edges = JSONPath.value(media, "edge_sidecar_to_children.edges") as? [[String: Any]] {
            nodes = edges.compactMap { $0["node"] as? [String: Any] }
        } else {
            nodes = [media]
        }
        for n in nodes {
            if (n["is_video"] as? Bool) == true, let v = (n["video_url"] as? String).flatMap(URL.init(string:)) {
                post.media.append(SavedPostMedia(kind: .video, url: v))
            } else if let d = (n["display_url"] as? String).flatMap(URL.init(string:)) {
                post.media.append(SavedPostMedia(kind: .image, url: d))
            }
        }
        return post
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
                if name == "img", image == nil, cls.contains("EmbeddedMediaImage"), let src = a["src"] { image = cleanAddress(src) }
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
}

// MARK: YouTube

/// The Music YouTube engine's answer for a video (`yt.call("getVideo")`): details, captions and the streams picked
/// (best H.264 ≤ 1080p plus AAC audio, or one muxed stream).
public struct SavedYouTubeVideo: Codable, Equatable, Sendable {
    public struct Stream: Codable, Equatable, Sendable {
        public var url: URL
        public var mimeType: String
        public var itag: Int
        public var height: Int?
        public var contentLength: Int?

        public init(url: URL, mimeType: String, itag: Int, height: Int?, contentLength: Int?) {
            self.url = url
            self.mimeType = mimeType
            self.itag = itag
            self.height = height
            self.contentLength = contentLength
        }
    }

    public struct Caption: Codable, Equatable, Sendable {
        public var lang: String
        public var name: String
        public var url: URL
        public var auto: Bool

        public init(lang: String, name: String, url: URL, auto: Bool) {
            self.lang = lang
            self.name = name
            self.url = url
            self.auto = auto
        }
    }

    public var id: String
    public var title: String
    public var author: String?
    public var channelId: String?
    public var durationSec: Double?
    public var description: String?
    public var publishDate: String?
    public var thumbnail: URL?
    public var captions: [Caption]
    public var video: Stream?
    public var audio: Stream?
    public var muxed: Stream?
    public var client: String?

    public init(id: String, title: String, author: String?, channelId: String?, durationSec: Double?, description: String?,
                publishDate: String?, thumbnail: URL?, captions: [Caption], video: Stream?, audio: Stream?, muxed: Stream?, client: String?) {
        self.id = id
        self.title = title
        self.author = author
        self.channelId = channelId
        self.durationSec = durationSec
        self.description = description
        self.publishDate = publishDate
        self.thumbnail = thumbnail
        self.captions = captions
        self.video = video
        self.audio = audio
        self.muxed = muxed
        self.client = client
    }

    public static func oembedURL(_ url: URL) -> URL {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "format", value: "json")]
        return c.url!
    }
}

public enum SavedCaptions {
    /// The spoken text of a WebVTT file, for search: cues' text, tags removed, repeated lines once.
    public static func text(fromVTT vtt: String) -> String {
        var lines: [String] = []
        for raw in vtt.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("WEBVTT") || line.contains("-->") || line.hasPrefix("Kind:") || line.hasPrefix("Language:")
                || line.hasPrefix("NOTE") || line.allSatisfy({ $0.isNumber }) { continue }
            let clean = HTMLText.collapse(HTMLText.decodeEntities(line.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)))
            if clean.isEmpty || lines.last == clean { continue }
            lines.append(clean)
        }
        return lines.joined(separator: "\n")
    }
}

extension String {
    var nilIfEmptyString: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
