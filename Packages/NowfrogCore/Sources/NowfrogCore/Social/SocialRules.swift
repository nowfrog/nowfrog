import Foundation

/// What each network accepts (B-20: the web app used 2200 characters for every network and checked nothing).
public struct SocialServiceRules: Equatable, Sendable {
    public let service: String
    public let displayName: String
    public let maxText: Int
    public let maxMedia: Int
    /// A post without media is refused.
    public let mediaRequired: Bool
    /// Only video (YouTube).
    public let videoOnly: Bool
    /// Settings the compose screen shows for this network.
    public let supportsFirstComment: Bool
    public let supportsPostType: Bool
    public let supportsTitle: Bool
    public let supportsLink: Bool
    public let symbol: String

    public static func `for`(_ service: String) -> SocialServiceRules {
        switch service {
        case "tiktok":
            return .init(service: service, displayName: "TikTok", maxText: 2200, maxMedia: 35, mediaRequired: true, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: true, supportsLink: false, symbol: "music.note")
        case "instagram":
            return .init(service: service, displayName: "Instagram", maxText: 2200, maxMedia: 10, mediaRequired: true, videoOnly: false,
                         supportsFirstComment: true, supportsPostType: true, supportsTitle: false, supportsLink: false, symbol: "camera")
        case "linkedin":
            return .init(service: service, displayName: "LinkedIn", maxText: 3000, maxMedia: 9, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: true, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "briefcase")
        case "facebook":
            return .init(service: service, displayName: "Facebook", maxText: 63_206, maxMedia: 10, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: true, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "person.2")
        case "twitter":
            return .init(service: service, displayName: "X", maxText: 280, maxMedia: 4, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "bubble.left")
        case "threads":
            return .init(service: service, displayName: "Threads", maxText: 500, maxMedia: 10, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "at")
        case "bluesky":
            return .init(service: service, displayName: "Bluesky", maxText: 300, maxMedia: 4, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "cloud")
        case "mastodon":
            return .init(service: service, displayName: "Mastodon", maxText: 500, maxMedia: 4, mediaRequired: false, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: false, supportsLink: false, symbol: "bubble.left.and.bubble.right")
        case "pinterest":
            return .init(service: service, displayName: "Pinterest", maxText: 500, maxMedia: 1, mediaRequired: true, videoOnly: false,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: true, supportsLink: true, symbol: "pin")
        case "youtube":
            return .init(service: service, displayName: "YouTube", maxText: 5000, maxMedia: 1, mediaRequired: true, videoOnly: true,
                         supportsFirstComment: false, supportsPostType: false, supportsTitle: true, supportsLink: false, symbol: "play.rectangle")
        default:
            return .init(service: service, displayName: service.isEmpty ? "Channel" : service.capitalized, maxText: 2200, maxMedia: 10,
                         mediaRequired: false, videoOnly: false, supportsFirstComment: false, supportsPostType: false, supportsTitle: false,
                         supportsLink: false, symbol: "megaphone")
        }
    }
}

/// Instagram's post types (Buffer's PostType values).
public enum InstagramPostType: String, CaseIterable, Sendable {
    case post, story, reel

    public var label: String {
        switch self {
        case .post: return "Feed Post"
        case .story: return "Story"
        case .reel: return "Reel"
        }
    }
}

public struct SocialIssue: Equatable, Sendable {
    public enum Severity: Sendable { case blocking, warning }
    public let severity: Severity
    public let message: String

    public init(_ severity: Severity, _ message: String) {
        self.severity = severity
        self.message = message
    }
}

public enum SocialValidation {
    /// Problems Buffer would refuse (blocking) or that look wrong (warning), so they are fixed before the fill fails.
    public static func issues(text: String, media: [SocialMediaKind], rules: SocialServiceRules,
                              instagramType: InstagramPostType? = nil, scheduledAt: Date? = nil, now: Date = Date()) -> [SocialIssue] {
        var out: [SocialIssue] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { out.append(.init(.blocking, "Write the post text.")) }
        if text.count > rules.maxText {
            out.append(.init(.blocking, "\(rules.displayName) allows \(rules.maxText) characters; this post has \(text.count)."))
        }
        if rules.mediaRequired && media.isEmpty {
            out.append(.init(.blocking, rules.videoOnly ? "\(rules.displayName) needs a video." : "\(rules.displayName) needs a photo or a video."))
        }
        if rules.videoOnly && media.contains(.image) { out.append(.init(.blocking, "\(rules.displayName) takes video only.")) }
        if media.count > rules.maxMedia {
            out.append(.init(.blocking, "\(rules.displayName) takes at most \(rules.maxMedia) media item\(rules.maxMedia == 1 ? "" : "s")."))
        }
        if media.filter({ $0 == .video }).count > 1 { out.append(.init(.blocking, "A post can have one video.")) }
        if media.contains(.video) && media.contains(.image) {
            out.append(.init(.warning, "Photos and a video together: most networks keep only one kind."))
        }
        if let instagramType {
            switch instagramType {
            case .reel where !media.contains(.video): out.append(.init(.blocking, "A Reel needs a video."))
            case .story where media.count != 1: out.append(.init(.blocking, "A Story takes exactly one photo or video."))
            default: break
            }
        }
        if rules.service == "instagram" {
            let hashtags = text.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("#") }.count
            if hashtags > 30 { out.append(.init(.blocking, "Instagram allows at most 30 hashtags.")) }
        }
        if let scheduledAt, scheduledAt <= now { out.append(.init(.warning, "The date is in the past: the post will join the queue at its next slot.")) }
        return out
    }

    public static func isPostable(_ issues: [SocialIssue]) -> Bool { !issues.contains { $0.severity == .blocking } }
}

/// Hashtags, as the web app handled them, with B-19 fixed: with "first comment" on, they go only into the comment.
public enum SocialCaption {
    /// Chips: '#' stripped, empty and duplicate (case-insensitive) tags dropped, order kept.
    public static func normalizeTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in raw {
            for piece in t.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                let tag = piece.trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces)
                guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
                out.append(tag)
            }
        }
        return out
    }

    public static func hashtagLine(_ tags: [String]) -> String {
        normalizeTags(tags).map { "#\($0)" }.joined(separator: " ")
    }

    /// The caption sent to Buffer and the first comment, if any.
    public static func build(body: String, tags: [String], firstComment: Bool) -> (text: String, firstComment: String?) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = hashtagLine(tags)
        if line.isEmpty { return (text, nil) }
        if firstComment { return (text, line) }
        return (text + "\n\n" + line, nil)
    }

    /// Splits a stored caption back into body and tags when it ends with the tags line the app appended.
    public static func split(text: String, tags: [String]) -> (body: String, tags: [String]) {
        let line = hashtagLine(tags)
        guard !line.isEmpty else { return (text, []) }
        let suffix = "\n\n" + line
        if text.hasSuffix(suffix) { return (String(text.dropLast(suffix.count)), normalizeTags(tags)) }
        return (text, normalizeTags(tags))
    }
}

/// The per-network settings of one post, read from and written to `platform_metadata`.
public struct SocialPostOptions: Equatable, Sendable {
    public var instagramType: InstagramPostType = .post
    public var shareToFeed = true
    public var firstComment = false
    public var title = ""
    public var link = ""

    public init() {}

    public init(metadata: SocialMetadata, service: String) {
        let m = metadata[service] ?? [:]
        if case .string(let t)? = m["type"], let type = InstagramPostType(rawValue: t) { instagramType = type }
        if case .bool(let b)? = m["shouldShareToFeed"] { shareToFeed = b }
        if case .string(let c)? = m["firstComment"], !c.isEmpty { firstComment = true }
        if case .string(let t)? = m["title"] { title = t }
        if case .string(let u)? = m["url"] { link = u }
    }

    /// The metadata for this service only, with the first comment (hashtags) if any.
    public func metadata(service: String, firstCommentText: String?) -> SocialMetadata {
        let rules = SocialServiceRules.for(service)
        var m: [String: JSONValue] = [:]
        if rules.supportsPostType {
            m["type"] = .string(instagramType.rawValue)
            if instagramType == .reel { m["shouldShareToFeed"] = .bool(shareToFeed) }
        }
        if rules.supportsFirstComment, let firstCommentText, !firstCommentText.isEmpty { m["firstComment"] = .string(firstCommentText) }
        let t = title.trimmingCharacters(in: .whitespaces)
        if rules.supportsTitle, !t.isEmpty { m["title"] = .string(t) }
        let l = link.trimmingCharacters(in: .whitespaces)
        if rules.supportsLink, !l.isEmpty { m["url"] = .string(l) }
        return m.isEmpty ? [:] : [service: m]
    }
}
