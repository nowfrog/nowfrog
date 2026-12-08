import Foundation

/// The gallery's chips (web: All / Photos / Videos; Favourites is new).
public enum SmileTypeFilter: String, CaseIterable, Sendable {
    case all, photos, videos, favorites

    public var label: String {
        switch self {
        case .all: return "All"
        case .photos: return "Photos"
        case .videos: return "Videos"
        case .favorites: return "Favourites"
        }
    }
}

/// Tag and model chips: any selected tag, and any selected model, and the type (web: chips combine with AND;
/// an item has one tag, so several tags selected means "one of these").
public struct SmileGalleryFilter: Equatable, Sendable {
    public var type: SmileTypeFilter = .all
    public var tags: Set<String> = []
    public var models: Set<String> = []
    public var search: String = ""

    public init() {}

    public var narrowsByTagOrModel: Bool { !tags.isEmpty || !models.isEmpty }
}

public struct SmileCounts: Equatable, Sendable {
    public var photos: Int
    public var videos: Int
    public var shorts: Int
    public var favorites: Int
    public var untagged: Int
    public var bytes: Int64

    public init(photos: Int, videos: Int, shorts: Int, favorites: Int, untagged: Int, bytes: Int64) {
        self.photos = photos
        self.videos = videos
        self.shorts = shorts
        self.favorites = favorites
        self.untagged = untagged
        self.bytes = bytes
    }
}

public enum SmileQuery {
    /// The web's presets for "AI Model / Origin", after the models already in use.
    public static let modelPresets = ["Stable Diffusion", "Midjourney", "DALL-E", "Flux", "Pony Diffusion", "ComfyUI", "Grok", "Gemini", "Other"]

    static func newestFirst(_ a: SmileMedia, _ b: SmileMedia) -> Bool {
        a.date != b.date ? a.date > b.date : a.name < b.name
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    public static func gallery(_ media: [SmileMedia], favorites: Set<String>, filter: SmileGalleryFilter) -> [SmileMedia] {
        let terms = fold(filter.search).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return media.filter { m in
            guard m.folder == .ai else { return false }
            switch filter.type {
            case .all: break
            case .photos: guard m.kind == .image else { return false }
            case .videos: guard m.kind == .video else { return false }
            case .favorites: guard favorites.contains(m.key) else { return false }
            }
            if !filter.tags.isEmpty { guard let t = m.tag, filter.tags.contains(t) else { return false } }
            if !filter.models.isEmpty { guard let x = m.model, filter.models.contains(x) else { return false } }
            if !terms.isEmpty {
                let hay = fold([m.name, m.tag ?? "", m.model ?? "", m.prompt ?? ""].joined(separator: " "))
                guard terms.allSatisfy({ hay.contains($0) }) else { return false }
            }
            return true
        }.sorted(by: newestFirst)
    }

    /// AI items never tagged (the web's "N items to tag" banner).
    public static func untagged(_ media: [SmileMedia]) -> [SmileMedia] {
        media.filter { $0.folder == .ai && !$0.categorized }.sorted(by: newestFirst)
    }

    static func vocabulary(_ values: [String?]) -> [String] {
        Array(Set(values.compactMap { $0 }.filter { !$0.isEmpty }))
            .sorted { $0.lowercased() != $1.lowercased() ? $0.lowercased() < $1.lowercased() : $0 < $1 }
    }

    public static func tags(_ media: [SmileMedia]) -> [String] { vocabulary(media.filter { $0.folder == .ai }.map(\.tag)) }
    public static func models(_ media: [SmileMedia]) -> [String] { vocabulary(media.filter { $0.folder == .ai }.map(\.model)) }

    /// Models in use, then the presets not used yet.
    public static func modelChoices(_ media: [SmileMedia]) -> [String] {
        let used = models(media)
        let lower = Set(used.map { $0.lowercased() })
        return used + modelPresets.filter { !lower.contains($0.lowercased()) }
    }

    public static func shorts(_ media: [SmileMedia]) -> [SmileMedia] {
        media.filter { $0.folder == .tiky }.sorted(by: newestFirst)
    }

    /// The feed's order: just-uploaded Shorts first (web), the rest shuffled on every open.
    public static func shortsOrder<G: RandomNumberGenerator>(_ shorts: [SmileMedia], first: [String], using rng: inout G) -> [SmileMedia] {
        let firstSet = Set(first)
        let lead = first.compactMap { k in shorts.first { $0.key == k } }
        var rest = shorts.filter { !firstSet.contains($0.key) }.sorted(by: newestFirst)
        rest.shuffle(using: &rng)
        return lead + rest
    }

    public static func counts(_ media: [SmileMedia], favorites: Set<String>) -> SmileCounts {
        var c = SmileCounts(photos: 0, videos: 0, shorts: 0, favorites: 0, untagged: 0, bytes: 0)
        for m in media {
            if m.folder == .tiky { c.shorts += 1 } else if m.isVideo { c.videos += 1 } else { c.photos += 1 }
            if m.folder == .ai && !m.categorized { c.untagged += 1 }
            if favorites.contains(m.key) { c.favorites += 1 }
            c.bytes += m.size
        }
        return c
    }
}
