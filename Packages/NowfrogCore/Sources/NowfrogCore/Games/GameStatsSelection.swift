import Foundation

/// The games behind each number of the Stats page. `GameStats.library` counts with the same rules, hidden games
/// left out included, so a list always holds as many games as its number says.
extension GameStats {
    public enum Selection: Hashable, Codable, Sendable {
        case all
        case status(GameStatus)
        case favorites, withSaves
        /// Backlog games with an expected time.
        case backlogHours
        case rated, unrated
        /// Whole stars, 1…10: ratings that round up to it.
        case rating(Int)
        case platform(String), noPlatform
        case genre(String), noGenre
        case completedYear(Int)
        case completedMonth(year: Int, month: Int)
        case completedUndated
    }

    static func ratingBucket(_ g: GameRecord) -> Int? {
        g.rating > 0 ? min(10, max(1, Int(g.rating.rounded(.up)))) : nil
    }

    static func completedYear(_ g: GameRecord) -> Int? { g.status == .completed ? year(g.completedDate) : nil }

    static func completedMonth(_ g: GameRecord) -> (year: Int, month: Int)? {
        guard let y = completedYear(g) else { return nil }
        let parts = g.completedDate.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 2, parts[0] == y, (1...12).contains(parts[1]) else { return nil }
        return (y, parts[1])
    }

    static func backlogHours(_ g: GameRecord) -> Int {
        g.status == .backlog ? max(0, g.playtime?.story ?? 0) : 0
    }

    static func named(_ genres: [String]) -> Set<String> { Set(genres.filter { !$0.isEmpty }) }

    static func matches(_ g: GameRecord, _ s: Selection) -> Bool {
        switch s {
        case .all: return true
        case .status(let status): return g.status == status
        case .favorites: return g.favorite
        case .withSaves: return !g.saveFile.isEmpty
        case .backlogHours: return backlogHours(g) > 0
        case .rated: return ratingBucket(g) != nil
        case .unrated: return ratingBucket(g) == nil
        case .rating(let bucket): return ratingBucket(g) == bucket
        case .platform(let name): return g.platform == name
        case .noPlatform: return g.platform.isEmpty
        case .genre(let name): return g.genres.contains(name)
        case .noGenre: return named(g.genres).isEmpty
        case .completedYear(let y): return completedYear(g) == y
        case .completedMonth(let y, let m): return completedMonth(g).map { $0 == (y, m) } ?? false
        case .completedUndated: return g.status == .completed && completedYear(g) == nil
        }
    }

    /// The games a number counts: ratings highest first, completions latest first, backlog hours longest first, else by title.
    public static func games(_ games: [GameRecord], tags: [GameTag], in selection: Selection) -> [GameRecord] {
        let list = GameQuery.sorted(GameQuery.visible(games, tags: tags).filter { matches($0, selection) }, sort: .title, reverse: false)
        switch selection {
        case .rated, .rating:
            return GameQuery.sorted(list, sort: .rating, reverse: false)
        case .completedYear, .completedMonth:
            return GameQuery.sorted(list, sort: .completed, reverse: false)
        case .backlogHours:
            return list.enumerated().sorted { a, b in
                let (x, y) = (backlogHours(a.element), backlogHours(b.element))
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        default:
            return list
        }
    }
}
