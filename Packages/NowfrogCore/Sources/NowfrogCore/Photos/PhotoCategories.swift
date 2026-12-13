import Foundation

/// The archive's browsable categories (tags, colours, flags the PC gave the photos), grouped for the UI.
///
/// Built from `manifest.json` `categories` (labels carried by at least 2 photos, most photos first); a manifest from
/// before categories gets the same list counted from the photos' own labels. Tapping a category searches its name
/// (`PhotoSearchIndex.search(category.t, …)` finds exactly the photos carrying it first) or lists `photos(in:)`.
public struct PhotoCategories: Sendable, Equatable {
    /// Display order of the groups.
    public static let groupOrder = ["things", "places", "colors", "types", "events", "activities", "food", "animals", "nature"]

    public struct Group: Sendable, Equatable, Identifiable {
        public var id: String
        public var categories: [PhotoCategory]
    }

    /// Every category, most photos first (ties by name).
    public let all: [PhotoCategory]

    public init(categories: [PhotoCategory]) {
        all = categories.sorted { $0.n != $1.n ? $0.n > $1.n : $0.t < $1.t }
    }

    public init(manifest: PhotoManifest, minPhotos: Int = 2) {
        if !manifest.categories.isEmpty {
            self.init(categories: manifest.categories.filter { $0.n >= minPhotos })
        } else {
            self.init(categories: Self.counted(manifest.photos, minPhotos: minPhotos))
        }
    }

    public var isEmpty: Bool { all.isEmpty }

    /// Non-empty groups in `groupOrder` (unknown groups last, by name).
    public var groups: [Group] {
        let by = Dictionary(grouping: all, by: \.group)
        let known = Self.groupOrder.compactMap { g in by[g].map { Group(id: g, categories: $0) } }
        let other = by.keys.filter { !Self.groupOrder.contains($0) }.sorted().map { Group(id: $0, categories: by[$0]!) }
        return known + other
    }

    public func group(_ id: String) -> [PhotoCategory] { all.filter { $0.group == id } }

    /// The category with this name (case and accents ignored).
    public func category(_ name: String) -> PhotoCategory? {
        let want = PhotoText.normalized(name)
        return all.first { PhotoText.normalized($0.t) == want }
    }

    /// Indices of the photos carrying the label: tags by score (best first), then newest first.
    public static func photos(carrying label: String, in photos: [PhotoEntry]) -> [Int] {
        let want = PhotoText.normalized(label)
        guard !want.isEmpty else { return [] }
        var hits: [(Int, Double)] = []
        for (i, p) in photos.enumerated() {
            if let t = p.tags.first(where: { PhotoText.normalized($0.t) == want }) {
                hits.append((i, t.s))
            } else if (p.colors + p.flags).contains(where: { PhotoText.normalized($0) == want }) {
                hits.append((i, 0))
            }
        }
        return hits.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            let ta = photos[a.0].taken ?? "", tb = photos[b.0].taken ?? ""
            if ta != tb { return ta > tb }
            return photos[a.0].id < photos[b.0].id
        }.map(\.0)
    }

    /// Group of a flag in the category browser (the PC's `FLAG_GROUPS`; Italian names of manifests from before the switch too).
    public static func flagGroup(_ flag: String) -> String {
        switch flag {
        case "food", "cibo": return "food"
        case "animal", "animale": return "animals"
        case "landscape", "night", "paesaggio", "notte": return "nature"
        default: return "types"
        }
    }

    /// Categories counted from the photos' labels (manifests without a `categories` list).
    static func counted(_ photos: [PhotoEntry], minPhotos: Int) -> [PhotoCategory] {
        var acc: [String: PhotoCategory] = [:]
        var best: [String: Double] = [:]
        func add(_ t: String, _ group: String, _ id: String, _ strength: Double) {
            if var c = acc[t] {
                c.n += 1
                if strength > best[t, default: 0] { c.cover = id; best[t] = strength }
                acc[t] = c
            } else {
                acc[t] = PhotoCategory(t: t, n: 1, cover: id, group: group)
                best[t] = strength
            }
        }
        for p in photos {
            for t in p.tags { add(t.t, "things", p.id, t.s) }
            for c in p.colors { add(c, "colors", p.id, 0) }
            for f in p.flags { add(f, flagGroup(f), p.id, 0) }
        }
        return acc.values.filter { $0.n >= minPhotos }
    }
}
