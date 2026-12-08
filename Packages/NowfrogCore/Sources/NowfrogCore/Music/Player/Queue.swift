import Foundation

public enum RepeatMode: String, Codable, Sendable { case off, all, one }

public enum ContextType: String, Codable, Sendable, CaseIterable {
    case playlist, album, artist, liked, search, recent, radio, autoplay, mix, ytplaylist, downloads, stats
}

public struct PlayContext: Codable, Equatable, Hashable, Sendable {
    public var type: ContextType
    public var id: String?
    public var title: String
    public init(type: ContextType, id: String? = nil, title: String) { self.type = type; self.id = id; self.title = title }
}

/// Play queue, a 1:1 port of `SF/src/core/player/queue.ts`: plain data, positions are indexes (duplicates and JSON
/// round-trips are safe). `index` stays on the last context track while upNext plays; a finished queue has `current = nil`.
public struct PlayQueue: Codable, Equatable, Sendable {
    public var context: PlayContext?
    public var original: [Track] = []
    public var autoplay: [Bool] = []
    public var order: [Int] = []
    public var index = -1
    public var upNext: [Track] = []
    public var current: Track?
    public var inUpNext = false
    public var shuffle = false
    public var repeatMode: RepeatMode = .off

    enum CodingKeys: String, CodingKey { case context, original, autoplay, order, index, upNext, current, inUpNext, shuffle, repeatMode = "repeat" }

    public init() {}
    public static let empty = PlayQueue()

    public typealias Random = () -> Double

    static func shuffled(_ items: [Int], _ random: Random) -> [Int] {
        var a = items
        var i = a.count - 1
        while i > 0 {
            let j = min(i, Int((random() * Double(i + 1)).rounded(.down)))
            a.swapAt(i, j)
            i -= 1
        }
        return a
    }

    private func trackAt(_ pos: Int) -> Track { original[order[pos]] }

    public static func start(_ tracks: [Track], at startIndex: Int, context: PlayContext, shuffle: Bool = false,
                             random: Random = { Double.random(in: 0..<1) }) -> PlayQueue {
        var q = PlayQueue()
        q.context = context
        if tracks.isEmpty { return q }
        let start = min(max(startIndex, 0), tracks.count - 1)
        if shuffle {
            q.order = [start] + shuffled(Array(tracks.indices).filter { $0 != start }, random)
            q.index = 0
        } else {
            q.order = Array(tracks.indices)
            q.index = start
        }
        q.original = tracks
        q.autoplay = tracks.map { _ in false }
        q.current = tracks[start]
        q.shuffle = shuffle
        return q
    }

    public func advance(_ reason: AdvanceReason) -> PlayQueue {
        if reason == .ended && repeatMode == .one && current != nil { return self }
        var q = self
        if !upNext.isEmpty {
            q.current = q.upNext.removeFirst()
            q.inUpNext = true
            return q
        }
        q.inUpNext = false
        let next = index + 1
        if next < order.count {
            q.index = next; q.current = trackAt(next)
        } else if repeatMode == .all && !order.isEmpty {
            q.index = 0; q.current = trackAt(0)
        } else {
            q.current = nil
        }
        return q
    }

    public func goBack(positionSec: Double) -> (queue: PlayQueue, restart: Bool) {
        var q = self
        guard let cur = current else {
            if !order.isEmpty && index >= 0 { q.current = trackAt(index); q.inUpNext = false }
            return (q, false)
        }
        if positionSec > 3 { return (self, true) }
        if inUpNext {
            if index < 0 { return (self, true) }
            q.upNext = [cur] + upNext; q.current = trackAt(index); q.inUpNext = false
            return (q, false)
        }
        if index > 0 { q.index = index - 1; q.current = trackAt(q.index); return (q, false) }
        return (self, true)
    }

    public var peekNext: Track? { advance(.ended).current }

    public func playNext(_ tracks: [Track]) -> PlayQueue { var q = self; q.upNext = tracks + upNext; return q }
    public func addToQueue(_ tracks: [Track]) -> PlayQueue { var q = self; q.upNext = upNext + tracks; return q }

    public func appendToContext(_ tracks: [Track], autoplay flag: Bool) -> PlayQueue {
        if tracks.isEmpty { return self }
        var q = self
        let base = original.count
        q.original += tracks
        q.autoplay += tracks.map { _ in flag }
        q.order += tracks.indices.map { base + $0 }
        return q
    }

    private func removeOriginals(_ drop: Set<Int>) -> PlayQueue {
        if drop.isEmpty { return self }
        var remap: [Int] = []
        var n = 0
        for i in original.indices { if drop.contains(i) { remap.append(-1) } else { remap.append(n); n += 1 } }
        var q = self
        q.original = original.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        q.autoplay = autoplay.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        q.order = order.filter { !drop.contains($0) }.map { remap[$0] }
        return q
    }

    public func trimGenerated() -> PlayQueue {
        let radio = context?.type == .radio
        var drop = Set<Int>()
        var pos = index + 2
        while pos < order.count { let k = order[pos]; if radio || autoplay[k] { drop.insert(k) }; pos += 1 }
        return removeOriginals(drop)
    }

    public func trimPlayed(keep: Int) -> PlayQueue {
        let excess = index - keep
        if excess <= 0 { return self }
        var q = removeOriginals(Set(order.prefix(excess)))
        q.index = index - excess
        return q
    }

    public func dropAutoplay() -> PlayQueue {
        var drop = Set<Int>()
        var pos = index + 1
        while pos < order.count { let k = order[pos]; if autoplay[k] { drop.insert(k) }; pos += 1 }
        return removeOriginals(drop)
    }

    public var remainingInContext: Int { current == nil ? 0 : max(0, order.count - index - 1) }

    public var playContext: PlayContext? {
        if current != nil && !inUpNext && index >= 0 && autoplay[order[index]] { return PlayContext(type: .autoplay, title: "Autoplay") }
        return context
    }

    public var isGeneratedPlayback: Bool { playContext?.type == .radio || playContext?.type == .autoplay }

    public var upcoming: [Track] { upNext + order.dropFirst(index + 1).map { original[$0] } }

    public func removeUpcoming(_ i: Int) -> PlayQueue {
        let u = upNext.count
        if i < 0 || i >= upcoming.count { return self }
        if i < u { var q = self; q.upNext.remove(at: i); return q }
        return removeOriginals([order[index + 1 + (i - u)]])
    }

    public func moveUpcoming(from: Int, to: Int) -> PlayQueue {
        let list = upcoming
        if from < 0 || from >= list.count || from == to { return self }
        let target = min(max(to, 0), list.count - 1)
        let u = upNext.count
        let t = list[from]
        var orig = original, flags = autoplay
        var head = Array(order.prefix(index + 1))
        var upRest = upNext
        var ctxRest = Array(order.dropFirst(index + 1))
        var k = -1
        if from < u { upRest.remove(at: from) } else { k = ctxRest.remove(at: from - u) }
        func shift(_ a: [Int], _ k: Int) -> [Int] { a.map { $0 > k ? $0 - 1 : $0 } }
        if target < u {
            upRest.insert(t, at: target)
            if k >= 0 {
                orig.remove(at: k); flags.remove(at: k)
                head = shift(head, k); ctxRest = shift(ctxRest, k)
            }
        } else {
            if k < 0 { orig.append(t); flags.append(false); k = orig.count - 1 }
            ctxRest.insert(k, at: target - upRest.count)
        }
        var newOrder = head + ctxRest
        if !shuffle {
            let src = orig, srcFlags = flags
            orig = newOrder.map { src[$0] }; flags = newOrder.map { srcFlags[$0] }
            newOrder = Array(orig.indices)
        }
        var q = self
        q.upNext = upRest; q.order = newOrder; q.original = orig; q.autoplay = flags
        return q
    }

    public func setShuffle(_ on: Bool, random: Random = { Double.random(in: 0..<1) }) -> PlayQueue {
        if on == shuffle { return self }
        var q = self
        if on {
            let head = Array(order.prefix(index + 1))
            let tail = Array(order.dropFirst(index + 1))
            let rest = Self.shuffled(tail.filter { !autoplay[$0] }, random)
            q.order = head + rest + tail.filter { autoplay[$0] }
            q.shuffle = true
        } else {
            q.index = index >= 0 ? order[index] : -1
            q.order = Array(original.indices)
            q.shuffle = false
        }
        return q
    }

    public func cycleRepeat() -> PlayQueue {
        var q = self
        q.repeatMode = [.off: .all, .all: .one, .one: .off][repeatMode]!
        return q
    }
}
