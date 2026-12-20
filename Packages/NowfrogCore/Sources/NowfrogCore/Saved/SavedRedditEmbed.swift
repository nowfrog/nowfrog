import Foundation

/// Reddit's public embeds (what web pages show for a Reddit post), used when the post's JSON is refused: the oEmbed
/// answer gives title, author and address, the embed page the text, the photos and the date.
extension RedditPost {
    public struct Embed: Equatable, Sendable {
        /// "text", "image", "gallery", "video", "link", "multi_media"…
        public var type: String?
        public var caption: String?
        public var published: Date?
        public var media: [SavedPostMedia] = []
        public var thumbnail: URL?

        /// The post is made of photos or a video (a text or a link with none is complete as it is).
        public var promisesMedia: Bool { ["image", "gallery", "video", "gif"].contains(type ?? "") }
    }

    public static func oembedURL(_ link: URL) -> URL {
        var c = URLComponents(string: "https://www.reddit.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        return c.url!
    }

    /// The embed page of a post's address; nil when the address is not a post's.
    public static func embedURL(_ permalink: URL) -> URL? {
        guard let json = jsonURL(permalink) else { return nil }
        return URL(string: "https://embed.reddit.com" + json.path.replacingOccurrences(of: ".json", with: "/"))
    }

    /// The post (title, author and subreddit) and its full address.
    public static func parseOEmbed(_ data: Data) -> (post: SavedPost, permalink: URL?)? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = o["title"] as? String, !title.isEmpty else { return nil }
        let html = o["html"] as? String ?? ""
        let sub = groups(#"reddit\.com/r/([A-Za-z0-9_]+)/""#, in: html).last.map { "r/" + $0 }
        let author = (o["author_name"] as? String).flatMap { $0.isEmpty ? nil : "u/" + $0 }
        let permalink = groups(#"href="(https://www\.reddit\.com/[^"]+/comments/[^"]+)""#, in: html).first.flatMap(cleanAddress)
        return (SavedPost(site: "Reddit", title: title,
                          author: [author, sub].compactMap { $0 }.joined(separator: " · ").nilIfEmptyString), permalink)
    }

    public static func parseEmbed(_ page: String) -> Embed {
        var out = Embed()
        if let raw = groups(#"<shreddit-screenview-data[^>]* data="([^"]*)""#, in: page).first,
           let info = try? JSONSerialization.jsonObject(with: Data(HTMLText.decodeEntities(raw).utf8)) {
            out.type = JSONPath.string(info, "post.type")
            out.published = JSONPath.double(info, "post.created_timestamp").map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        let body = page.range(of: "id=\"embed-container\"").map { String(page[$0.lowerBound...]) } ?? page
        if let start = body.range(of: "-post-rtjson-content\""), let open = body[start.upperBound...].firstIndex(of: ">") {
            let rest = body[body.index(after: open)...]
            let text = rest.range(of: "</div>").map { String(rest[..<$0.lowerBound]) } ?? ""
            out.caption = HTMLText.plainText(text).trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmptyString
        }
        let plain = HTMLText.decodeEntities(HTMLText.decodeEntities(page))
        // Videos: whole files (with sound) when the page names them, the sharpest one; else the stream's parts.
        let files = groups(#"(https://packaged-media\.redd\.it/[^"'\s<>\\]+)"#, in: plain)
        func height(_ s: String) -> Int { groups(#"res_(\d+)p"#, in: s).first.flatMap(Int.init) ?? 0 }
        if let best = files.max(by: { height($0) < height($1) }), let url = URL(string: best) {
            out.media = [SavedPostMedia(kind: .video, url: url)]
        } else if let id = groups(#"https://v\.redd\.it/([A-Za-z0-9]+)"#, in: plain).first {
            let folder = URL(string: "https://v.redd.it/\(id)")!
            out.media = [SavedPostMedia(kind: .video, url: folder.appendingPathComponent("DASH_720.mp4"),
                                        audioCandidates: ["DASH_AUDIO_128.mp4", "DASH_AUDIO_64.mp4", "DASH_audio.mp4"].map { folder.appendingPathComponent($0) })]
        }
        // Photos: `i.redd.it/<id>.jpg`, or a preview named after the title (`…-v0-<id>.jpg?width=…`): the same upload.
        var seen: [String] = []
        for name in groups(#"https://(?:i|preview)\.redd\.it/([A-Za-z0-9_-]+\.(?:jpe?g|png|gif|webp))"#, in: plain) {
            let file = name.range(of: "-v0-", options: .backwards).map { String(name[$0.upperBound...]) } ?? name
            if !seen.contains(file) { seen.append(file) }
        }
        let photos = seen.compactMap { URL(string: "https://i.redd.it/" + $0) }
        if out.media.isEmpty { out.media = photos.map { SavedPostMedia(kind: .image, url: $0) } }
        out.thumbnail = photos.first
        return out
    }

    /// The title in the address ("people_who_havent_slept" → "People who havent slept"), for a post Reddit won't show.
    public static func titleFromAddress(_ url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "comments"), parts.count > i + 2 else { return nil }
        let words = parts[i + 2].replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The first capture of every match.
    private static func groups(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range(at: 1), in: s).map { String(s[$0]) }
        }
    }
}
