import Foundation
import NowfrogCore

/// A category the PC publishes (`manifest.categories`): Italian text, photo count, cover photo and group.
struct PhotoCategory: Identifiable, Hashable, Sendable {
    var id: String { key }
    let t: String
    let n: Int
    let cover: String?
    let group: String

    /// Lower-cased text: the key of `PhotosModel.members`.
    var key: String { t.lowercased() }
    /// As shown: the published text with its first letter capitalised.
    var title: String { PhotoCategory.display(t) }

    static func display(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }

    /// The groups in the order the Collections page lists them, with their English titles.
    static let groups: [(id: String, title: String)] = [
        ("things", "Things"), ("places", "Scenes"), ("food", "Food"), ("animals", "Animals"), ("nature", "Nature"),
        ("events", "Events"), ("activities", "Activities"), ("colors", "Colors"), ("types", "Types"),
    ]

    static func groupTitle(_ g: String) -> String {
        groups.first { $0.id == g }?.title ?? display(g)
    }
}

/// What the manifest carries beyond `NowfrogCore.PhotoManifest` (added by the indexing branch): per photo `tags`
/// (`[{"t", "s"}]`), `colors`, `flags`; top level `categories`. Every field is optional and decoded leniently, so an
/// older manifest (or a newer shape) simply yields nothing.
struct PhotoManifestExtras: Sendable {
    struct Tag: Sendable, Hashable {
        let t: String
        let s: Double
    }

    var tags: [String: [Tag]] = [:]
    var colors: [String: [String]] = [:]
    var flags: [String: [String]] = [:]
    var categories: [PhotoCategory] = []

    static let empty = PhotoManifestExtras()

    static func decode(_ data: Data) -> PhotoManifestExtras {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .empty }
        var out = PhotoManifestExtras()
        for p in file.photos ?? [] {
            if let t = p.tags, !t.isEmpty { out.tags[p.id] = t.sorted { $0.s > $1.s } }
            if let c = p.colors, !c.isEmpty { out.colors[p.id] = c }
            if let f = p.flags, !f.isEmpty { out.flags[p.id] = f }
        }
        out.categories = (file.categories ?? []).compactMap { c in
            guard let t = c.t, !t.isEmpty else { return nil }
            return PhotoCategory(t: t, n: c.n ?? 0, cover: c.cover, group: c.group ?? "things")
        }
        return out
    }

    // MARK: Lenient shapes

    private struct File: Decodable {
        let photos: [Photo]?
        let categories: [Category]?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            photos = try? c.decodeIfPresent([Photo].self, forKey: .photos)
            categories = try? c.decodeIfPresent([Category].self, forKey: .categories)
        }

        enum CodingKeys: String, CodingKey { case photos, categories }
    }

    private struct Photo: Decodable {
        let id: String
        let tags: [Tag]?
        let colors: [String]?
        let flags: [String]?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            tags = (try? c.decodeIfPresent([LenientTag].self, forKey: .tags))?.compactMap(\.tag)
            colors = (try? c.decodeIfPresent([String].self, forKey: .colors)) ?? nil
            flags = (try? c.decodeIfPresent([String].self, forKey: .flags)) ?? nil
        }

        enum CodingKeys: String, CodingKey { case id, tags, colors, flags }
    }

    /// `{"t": "barca", "s": 0.31}` or a bare `"barca"`.
    private struct LenientTag: Decodable {
        let tag: Tag?

        init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) {
                tag = s.isEmpty ? nil : Tag(t: s, s: 1)
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let t = try? c.decodeIfPresent(String.self, forKey: .t)
            let s = (try? c.decodeIfPresent(Double.self, forKey: .s)) ?? nil
            tag = t.flatMap { $0.isEmpty ? nil : Tag(t: $0, s: s ?? 1) }
        }

        enum CodingKeys: String, CodingKey { case t, s }
    }

    private struct Category: Decodable {
        let t: String?
        let n: Int?
        let cover: String?
        let group: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            t = (try? c.decodeIfPresent(String.self, forKey: .t)) ?? nil
            n = (try? c.decodeIfPresent(Int.self, forKey: .n)) ?? nil
            cover = (try? c.decodeIfPresent(String.self, forKey: .cover)) ?? nil
            group = (try? c.decodeIfPresent(String.self, forKey: .group)) ?? nil
        }

        enum CodingKeys: String, CodingKey { case t, n, cover, group }
    }
}

/// The colour names the PC writes (Italian), as swatches for the colour chips.
enum PhotoColorName {
    static func rgb(_ name: String) -> UInt32? {
        switch name.lowercased() {
        case "rosso", "red": return 0xE5383B
        case "arancione", "orange": return 0xF7882F
        case "giallo", "yellow": return 0xF6CD3B
        case "verde", "green": return 0x3BAA5C
        case "blu", "blue": return 0x2F5FD0
        case "azzurro", "celeste", "light blue": return 0x6EC1F0
        case "turchese", "teal", "turquoise": return 0x2BB3A8
        case "viola", "purple": return 0x8A4FD3
        case "rosa", "pink": return 0xF28DB2
        case "marrone", "brown": return 0x8B5A33
        case "nero", "black": return 0x111111
        case "bianco", "white": return 0xF4F4F4
        case "grigio", "gray", "grey": return 0x9A9A9A
        case "beige": return 0xD9C7A3
        case "oro", "gold": return 0xD4AF37
        case "argento", "silver": return 0xC0C0C8
        default: return nil
        }
    }
}
