import Foundation

/// Shots of the same scene taken within seconds, as the PC grouped them (`tools/photos/nfphotos/similar.py`): the
/// Duplicates screen offers to keep the best and delete the others.
public struct PhotoSimilarGroup: Sendable, Hashable, Identifiable {
    /// In the manifest's order (the PC's best first), without the photos already deleted.
    public let ids: [String]
    /// The proposed one: a favorite if there is one, else the PC's best.
    public let best: String

    public var id: String { ids.joined(separator: " ") }

    public init(ids: [String], best: String) {
        self.ids = ids
        self.best = best
    }

    /// The groups still to look at: two photos or more left, and not kept whole before. A group that gained a photo
    /// since it was kept comes back.
    public static func groups(_ similar: [[String]], library: PhotoLibraryState, listed: (String) -> Bool) -> [PhotoSimilarGroup] {
        guard !similar.isEmpty else { return [] }
        let deleted = Set(library.deleted), favorites = Set(library.favorites)
        let kept = library.keptSimilar.map(Set.init)
        var keptWith: [String: [Int]] = [:]
        for (i, k) in kept.enumerated() { for id in k { keptWith[id, default: []].append(i) } }
        return similar.compactMap { group in
            var seen = Set<String>()
            let ids = group.filter { listed($0) && !deleted.contains($0) && seen.insert($0).inserted }
            guard ids.count > 1 else { return nil }
            if (keptWith[ids[0]] ?? []).contains(where: { kept[$0].isSuperset(of: seen) }) { return nil }
            return PhotoSimilarGroup(ids: ids, best: ids.first { favorites.contains($0) } ?? ids[0])
        }
    }
}

extension PhotoLibraryState {
    /// Keep All: the group is not offered again. Smaller groups it covers are forgotten.
    public mutating func keepSimilar(_ ids: [String]) {
        let all = Set(ids)
        guard all.count > 1, !keptSimilar.contains(where: { Set($0).isSuperset(of: all) }) else { return }
        keptSimilar.removeAll { all.isSuperset(of: $0) }
        keptSimilar.append(ids)
    }

    /// Keep Best deleted `ids`: their favorite, title, caption and albums pass to `keep`, read from `before` (the state
    /// before the delete, which forgets them). Only `keep` changes, so anything done meanwhile stays.
    public mutating func inherit(_ ids: [String], by keep: String, from before: PhotoLibraryState) {
        var was = before
        was.applyMerged(Dictionary(ids.filter { $0 != keep }.map { ($0, keep) }, uniquingKeysWith: { a, _ in a }))
        if was.isFavorite(keep) { setFavorite([keep], true) }
        if let m = was.meta[keep] {
            var k = meta[keep] ?? PhotoMeta()
            if k.title == nil { k.title = m.title }
            if k.caption == nil { k.caption = m.caption }
            meta[keep] = k
        }
        for a in was.albums where a.photos.contains(keep) {
            guard let i = albums.firstIndex(where: { $0.id == a.id }) else { continue }
            if !albums[i].photos.contains(keep) { albums[i].photos.append(keep) }
            if albums[i].cover == nil, a.cover == keep { albums[i].cover = keep }
        }
    }
}
