import Foundation

// Instagram stories and highlights. Instagram shows them only to signed-in people, and a story disappears after 24 hours:
// - `/stories/<user>/<media id>/`: that one story, from `/api/v1/media/<media id>/info/`.
// - `/stories/<user>/`: everything the user has up now, from `/api/v1/feed/reels_media/?reel_ids=<user id>`.
// - `/stories/highlights/<id>/` and `/s/<base64 of "highlight:<id>">?story_media_id=<media>_<user>`: a highlight, the same
//   feed with `reel_ids=highlight:<id>`.

/// What a story link points to.
public struct InstagramStory: Equatable, Sendable {
    public var user: String?
    /// The one story the link is about; nil = all of them.
    public var mediaID: String?
    public var highlight: String?

    public init(user: String? = nil, mediaID: String? = nil, highlight: String? = nil) {
        self.user = user
        self.mediaID = mediaID
        self.highlight = highlight
    }

    public init?(_ link: URL) {
        let host = (link.host ?? "").lowercased()
        guard host == "instagram.com" || host.hasSuffix(".instagram.com") || host == "instagr.am" else { return nil }
        let parts = link.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems
        let asked = query?.first { $0.name == "story_media_id" }?.value.flatMap(Self.number)
        switch parts[0] {
        case "stories" where parts[1] == "highlights":
            guard parts.count >= 3, let id = Self.number(parts[2]) else { return nil }
            self.init(mediaID: asked, highlight: id)
        case "stories":
            guard parts[1].range(of: #"^[A-Za-z0-9._]{1,30}$"#, options: .regularExpression) != nil else { return nil }
            self.init(user: parts[1], mediaID: parts.count >= 3 ? Self.number(parts[2]) : asked)
        case "s":
            var code = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while code.count % 4 != 0 { code += "=" }
            guard let data = Data(base64Encoded: code), let text = String(data: data, encoding: .utf8),
                  text.hasPrefix("highlight:"), let id = Self.number(String(text.dropFirst(10))) else { return nil }
            self.init(mediaID: asked, highlight: id)
        default:
            return nil
        }
    }

    /// The digits of an id; a media id may carry its owner's after `_`.
    private static func number(_ s: String) -> String? {
        let digits = s.prefix { $0 != "_" }
        guard (1...25).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(digits)
    }

    public static func userURL(_ name: String) -> URL {
        var c = URLComponents(string: "https://www.instagram.com/api/v1/users/web_profile_info/")!
        c.queryItems = [URLQueryItem(name: "username", value: name)]
        return c.url!
    }

    public static func feedURL(reel: String) -> URL {
        var c = URLComponents(string: "https://www.instagram.com/api/v1/feed/reels_media/")!
        c.queryItems = [URLQueryItem(name: "reel_ids", value: reel)]
        return c.url!
    }

    public static func parseUserID(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data)).flatMap { JSONPath.string($0, "data.user.id") }
    }

    /// The feed's stories in order as one post (only `mediaID` when given); nil when there is none.
    public static func parseFeed(_ data: Data, mediaID: String?) -> SavedPost? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let reels = (obj["reels_media"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
            ?? (obj["reels"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
        guard let reel = reels.first else { return nil }
        var items = reel["items"] as? [[String: Any]] ?? []
        if let mediaID {
            items = items.filter { i in
                [JSONPath.string(i, "pk"), JSONPath.string(i, "id")].contains { $0.flatMap(number) == mediaID }
            }
        }
        let posts = items.compactMap(InstagramPost.post(fromItem:))
        guard var post = posts.first else { return nil }
        post.media = posts.flatMap(\.media)
        post.author = JSONPath.string(reel, "user.username").map { "@" + $0 } ?? post.author
        post.title = JSONPath.string(reel, "title")
        return post
    }
}
