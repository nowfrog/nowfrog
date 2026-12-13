import Foundation

/// The photos an open viewer pages through, by id, and the one on screen.
///
/// The viewer used to keep positions in the library's photo array. That array is rebuilt when a manifest is applied
/// (after a delete or an edit, a new manifest, Claude's changes), and every position after a removed photo then names
/// the photo after it. Ids survive any rebuild: the positions are looked up again (`resolved(in:)`).
public struct PhotoViewerList: Equatable, Sendable {
    public private(set) var ids: [String]
    public private(set) var current: Int

    public init(ids: [String], current: Int) {
        self.ids = ids
        self.current = ids.isEmpty ? 0 : min(max(current, 0), ids.count - 1)
    }

    /// From positions in a photo array (`id(i)` is the id of the photo at position i).
    public init(indices: [Int], current: Int, id: (Int) -> String) {
        self.init(ids: indices.map(id), current: current)
    }

    public var currentID: String? { ids.indices.contains(current) ? ids[current] : nil }

    /// Without `gone`, as Photos does after a delete: the photo on screen stays when it is kept; when it went, the
    /// first photo after it that is kept takes its place (the one before it when none is left after it). Nil when
    /// nothing is left.
    public func removing(_ gone: Set<String>) -> PhotoViewerList? {
        guard !gone.isEmpty, ids.contains(where: gone.contains) else { return ids.isEmpty ? nil : self }
        let kept = ids.filter { !gone.contains($0) }
        guard !kept.isEmpty else { return nil }
        // The survivors before the current photo: its own new position when it is kept, else the position of the
        // first survivor after it.
        let before = ids.prefix(current).filter { !gone.contains($0) }.count
        return PhotoViewerList(ids: kept, current: min(before, kept.count - 1))
    }

    /// The list against a (re)built library, `byID` giving each listed photo's position: the photos no longer listed
    /// leave it (as by `removing`), and `indices[i]` is the position of `list.ids[i]`.
    public func resolved(in byID: [String: Int]) -> (list: PhotoViewerList, indices: [Int]) {
        let missing = Set(ids.filter { byID[$0] == nil })
        let list = removing(missing) ?? PhotoViewerList(ids: [], current: 0)
        return (list, list.ids.map { byID[$0] ?? 0 })
    }
}
