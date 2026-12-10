import Foundation

/// The Shorts feed's order and the video on screen, by key. Kept in step with the store's list on every change
/// (uploads staged or renamed by the server, deletes, pulls), so every button works on what is there now.
public struct SmileShortsFeed: Equatable, Sendable {
    public private(set) var order: [String] = []
    public var current: String?
    /// Fresh uploads already brought to the front: they are not pinned again by later refreshes or shuffles.
    private var shownFresh: Set<String> = []

    public init() {}

    public var index: Int? { current.flatMap { order.firstIndex(of: $0) } }

    /// On open: this session's uploads first (web), the rest shuffled.
    public mutating func open<G: RandomNumberGenerator>(_ shorts: [SmileMedia], fresh: [String], using rng: inout G) {
        order = SmileQuery.shortsOrder(shorts, first: fresh, using: &rng).map(\.key)
        let present = Set(order)
        shownFresh = Set(fresh.filter { present.contains($0) })
        current = order.first
    }

    /// The Shuffle button: everything in a new random order, and another video on screen when there are two or more.
    public mutating func shuffle<G: RandomNumberGenerator>(_ shorts: [SmileMedia], using rng: inout G) {
        var keys = shorts.map(\.key)
        keys.shuffle(using: &rng)
        if keys.count > 1, let c = current, keys[0] == c {
            keys.swapAt(0, Int.random(in: 1..<keys.count, using: &rng))
        }
        order = keys
        shownFresh.formUnion(keys)
        current = keys.first
    }

    /// The store's list changed. Gone keys leave (a key replaced by a new one, as when the server renames an upload,
    /// keeps its slot); new keys join at the end; uploads of this session not shown yet go first and on screen.
    public mutating func reconcile<G: RandomNumberGenerator>(_ shorts: [SmileMedia], fresh: [String], using rng: inout G) {
        guard !order.isEmpty else {
            open(shorts, fresh: fresh, using: &rng)
            return
        }
        let keys = shorts.map(\.key)
        let present = Set(keys)
        let known = Set(order)
        let jump = fresh.filter { present.contains($0) && !shownFresh.contains($0) }
        let jumpSet = Set(jump)
        var added = keys.filter { !known.contains($0) && !jumpSet.contains($0) }
        var result: [String] = []
        var currentSlot: Int?
        var newCurrent = current
        for k in order where !jumpSet.contains(k) {
            if present.contains(k) {
                result.append(k)
            } else if !added.isEmpty {
                let replacement = added.removeFirst()
                if k == current { newCurrent = replacement }
                result.append(replacement)
            } else if k == current {
                currentSlot = result.count
            }
        }
        result += added
        order = jump + result
        shownFresh.formUnion(jump)
        if let first = jump.first {
            current = first
        } else if let c = newCurrent, order.contains(c) {
            current = c
        } else if order.isEmpty {
            current = nil
        } else {
            current = order[min(jump.count + (currentSlot ?? 0), order.count - 1)]
        }
    }

    /// Deleted here: the next video takes its place (the last one's predecessor at the end).
    public mutating func remove(_ key: String) {
        guard let i = order.firstIndex(of: key) else { return }
        order.remove(at: i)
        if current == key { current = order.isEmpty ? nil : order[min(i, order.count - 1)] }
    }

    /// The video after the current one, wrapping (autoplay next).
    public func next() -> String? {
        guard !order.isEmpty else { return nil }
        return order[((index ?? -1) + 1) % order.count]
    }

    public func previous() -> String? {
        guard !order.isEmpty else { return nil }
        return order[((index ?? 0) - 1 + order.count) % order.count]
    }
}

/// Fill or fit for one video in the feed: portrait videos (on a portrait screen) and videos shaped like the screen
/// fill it, cropping a little; the rest are letterboxed.
public enum SmileVideoFit {
    /// How close (relative) a video's shape must be to the screen's to fill it.
    public static let closeEnough = 0.15

    public static func autoFill(video: (width: Double, height: Double), container: (width: Double, height: Double)) -> Bool {
        guard video.width > 0, video.height > 0, container.width > 0, container.height > 0 else { return false }
        let v = video.width / video.height
        let c = container.width / container.height
        if v < 1 && c < 1 { return true }
        return abs(v - c) / c <= closeEnough
    }

    /// The scale that turns the letterboxed (fit) picture into one covering the container.
    public static func fillScale(video: (width: Double, height: Double), container: (width: Double, height: Double)) -> Double {
        guard video.width > 0, video.height > 0, container.width > 0, container.height > 0 else { return 1 }
        let sx = container.width / video.width
        let sy = container.height / video.height
        return max(sx, sy) / min(sx, sy)
    }
}
