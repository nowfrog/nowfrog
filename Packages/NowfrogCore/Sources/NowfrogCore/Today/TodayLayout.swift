import Foundation

/// What Today looked like last time: its cards in order and roughly how tall each was, so the next launch draws the
/// same layout at once (placeholders where the data is still loading) instead of growing card by card. Card ids and
/// heights only, never what a card shows. Kept in Library/Application Support/nowfrog (not Documents: internal state).
public struct TodayLayoutMemory: Equatable, Sendable {
    public private(set) var cards: [TodayCard]
    /// Points, by card id.
    public private(set) var heights: [String: Double]

    public init(cards: [TodayCard] = [], heights: [TodayCard: Double] = [:]) {
        var seen = Set<TodayCard>()
        self.cards = cards.filter { seen.insert($0).inserted }
        self.heights = Dictionary(uniqueKeysWithValues: heights.filter { $0.value > 0 }.map { ($0.key.rawValue, $0.value) })
    }

    public static let fileName = "today-layout"

    public func height(_ card: TodayCard) -> Double? { heights[card.rawValue] }

    /// The cards on screen now, in order.
    public mutating func remember(cards: [TodayCard]) {
        var seen = Set<TodayCard>()
        self.cards = cards.filter { seen.insert($0).inserted }
    }

    /// A card's measured height; true when it changed by a point or more (worth saving).
    @discardableResult
    public mutating func setHeight(_ height: Double, for card: TodayCard) -> Bool {
        guard height.isFinite, height > 0 else { return false }
        if let old = heights[card.rawValue], abs(old - height) < 1 { return false }
        heights[card.rawValue] = height
        return true
    }
}

extension TodayLayoutMemory: Codable {
    private enum CodingKeys: String, CodingKey { case cards, heights }

    /// Tolerant: unknown card ids are dropped, a broken file is an empty memory.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ids = ((try? c.decodeIfPresent([String].self, forKey: .cards)) ?? nil) ?? []
        let raw = ((try? c.decodeIfPresent([String: Double].self, forKey: .heights)) ?? nil) ?? [:]
        var heights: [TodayCard: Double] = [:]
        for (k, v) in raw { if let card = TodayCard(rawValue: k) { heights[card] = v } }
        self.init(cards: ids.compactMap(TodayCard.init(rawValue:)), heights: heights)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cards.map(\.rawValue), forKey: .cards)
        try c.encode(heights, forKey: .heights)
    }
}

/// One place in the Today feed: a card with its content, or the skeleton of a card from last time still loading.
public enum TodaySlot: Equatable, Hashable, Sendable, Identifiable {
    case card(TodayCard)
    case placeholder(TodayCard, height: Double)

    public var card: TodayCard {
        switch self {
        case .card(let c), .placeholder(let c, _): return c
        }
    }

    /// The card's id: a placeholder and the card that replaces it are the same place (the content crossfades in).
    public var id: String { card.rawValue }

    public var isPlaceholder: Bool {
        if case .placeholder = self { return true }
        return false
    }
}

/// How the Today feed is laid out while its data arrives.
public enum TodayLayout {
    /// A remembered card without a remembered height.
    public static let placeholderHeight = 120.0
    /// Nothing new arrived for this long: what is still missing will not come.
    public static let quietSeconds = 1.2
    /// Never wait longer than this for last time's cards.
    public static let longestWait = 4.0
    /// Between two cards appearing together.
    public static let stagger = 0.04

    /// Wrapped leads the feed while it is out (December); the rest keeps the given order.
    public static func feedOrder(_ cards: [TodayCard]) -> [TodayCard] {
        cards.contains(.wrapped) ? [.wrapped] + cards.filter { $0 != .wrapped } : cards
    }

    /// The places to draw. Settled: the cards with something to show. Still loading: those plus last time's cards
    /// that have not arrived yet (never a card switched off), as placeholders of their remembered height, all in the
    /// owner's order.
    public static func slots(visible: [TodayCard], order: [TodayCard], hidden: Set<TodayCard>,
                             memory: TodayLayoutMemory, settled: Bool) -> [TodaySlot] {
        if settled { return feedOrder(visible).map(TodaySlot.card) }
        let shown = Set(visible)
        let waiting = memory.cards.filter { !hidden.contains($0) && !shown.contains($0) }
        let all = shown.union(waiting)
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = all.sorted { (rank[$0] ?? Int.max, $0.rawValue) < (rank[$1] ?? Int.max, $1.rawValue) }
        return feedOrder(sorted).map { card in
            shown.contains(card) ? .card(card) : .placeholder(card, height: memory.height(card) ?? placeholderHeight)
        }
    }

    /// Last time's cards still missing.
    public static func waiting(visible: [TodayCard], hidden: Set<TodayCard>, memory: TodayLayoutMemory) -> Int {
        let shown = Set(visible)
        return memory.cards.filter { !hidden.contains($0) && !shown.contains($0) }.count
    }

    /// The cards that just joined the feed, each with its entrance delay: a cascade `stagger` apart, in feed order.
    public static func entrance(previous: [TodayCard], current: [TodayCard], stagger: Double = stagger) -> [TodayCard: Double] {
        let before = Set(previous)
        let joined = current.filter { !before.contains($0) }
        return Dictionary(uniqueKeysWithValues: joined.enumerated().map { ($1, Double($0) * stagger) })
    }

    /// Loading is over: nothing from last time is missing, nothing new arrived for `quietSeconds`, or `longestWait`
    /// went by.
    public static func isSettled(elapsed: Double, sinceChange: Double, waiting: Int) -> Bool {
        waiting == 0 || sinceChange >= quietSeconds || elapsed >= longestWait
    }
}
