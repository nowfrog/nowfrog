/// Playlist editor rows (SwiftUI List onMove / onDelete): `SF/src/core/library/playlistEdit.ts`.
public enum PlaylistEdit {
    /// Applies SwiftUI's move (destination counted before removal) and returns the indices for movePlaylistTrack.
    public static func applyMove<T>(_ rows: [T], sourceIndices: [Int], destination: Int) -> (rows: [T], from: Int, to: Int)? {
        guard let from = sourceIndices.first, from >= 0, from < rows.count, destination >= 0, destination <= rows.count else { return nil }
        let to = PlayerProgress.moveTarget(from: from, destination: destination)
        guard to != from else { return nil }
        var next = rows
        let moved = next.remove(at: from)
        next.insert(moved, at: to)
        return (next, from, to)
    }

    public static func applyRemove<T>(_ rows: [T], indices: [Int]) -> (rows: [T], position: Int)? {
        guard let position = indices.first, position >= 0, position < rows.count else { return nil }
        var next = rows
        next.remove(at: position)
        return (next, position)
    }
}
