import Foundation

/// A change made in the Movies section. It is applied to the local catalog at once (offline too), queued, and
/// sent to the NowMovies bridge (`admin/api.php`) by `MoviesAdapter`.
public enum MoviesChange: Equatable, Sendable {
    public struct Add: Codable, Equatable, Sendable {
        public var list: String
        /// The TMDB snapshot shown until the server answers with its own copy.
        public var movie: Movie
        /// A rating to set; nil keeps the film's rating (this list, then any other list).
        public var rating: String?
        /// The day it went into the list; nil keeps the existing date.
        public var addedDate: String?

        public init(list: String, movie: Movie, rating: String?, addedDate: String?) {
            self.list = list
            self.movie = movie
            self.rating = rating
            self.addedDate = addedDate
        }
    }

    public struct Move: Codable, Equatable, Sendable {
        public var id: Int
        public var from: String
        public var to: String
        public var rating: String?
        public var addedDate: String?

        public init(id: Int, from: String, to: String, rating: String?, addedDate: String?) {
            self.id = id
            self.from = from
            self.to = to
            self.rating = rating
            self.addedDate = addedDate
        }
    }

    case add(Add)
    /// "Watched it": into another list and out of this one, in one step on the server (bug 2).
    case move(Move)
    case remove(list: String, id: Int)
    case removeEverywhere(id: Int, deleteScreenshots: Bool)
    /// nil clears the rating. Applies to every list holding the film.
    case setRating(id: Int, rating: String?)
    case setAddedDate(list: String, id: Int, date: String?)
    /// Files waiting in the uploads folder (see `MoviesStore.uploadsDirectory`).
    case uploadScreenshots(id: Int, files: [String])
    case deleteScreenshot(id: Int, path: String)
    case createList(MovieList)
    /// nil leaves a field as it is; an empty name clears it.
    case updateList(slug: String, name: String?, color: String?, description: String?)
    case deleteList(slug: String)
    case reorderLists([String])
    /// Fetch the films' TMDB data again (keeps rating, dates, screenshots).
    case refresh(ids: [Int])

    public var kind: String {
        switch self {
        case .add: return "movies.add"
        case .move: return "movies.move"
        case .remove: return "movies.remove"
        case .removeEverywhere: return "movies.removeEverywhere"
        case .setRating: return "movies.setRating"
        case .setAddedDate: return "movies.setAddedDate"
        case .uploadScreenshots: return "movies.uploadScreenshots"
        case .deleteScreenshot: return "movies.deleteScreenshot"
        case .createList: return "movies.createList"
        case .updateList: return "movies.updateList"
        case .deleteList: return "movies.deleteList"
        case .reorderLists: return "movies.reorderLists"
        case .refresh: return "movies.refresh"
        }
    }

    /// The film the change is about, if any.
    public var movieId: Int? {
        switch self {
        case .add(let a): return a.movie.id
        case .move(let m): return m.id
        case .remove(_, let id), .removeEverywhere(let id, _), .setRating(let id, _), .setAddedDate(_, let id, _),
             .uploadScreenshots(let id, _), .deleteScreenshot(let id, _):
            return id
        case .createList, .updateList, .deleteList, .reorderLists, .refresh: return nil
        }
    }

    // MARK: Queue payloads

    private struct Fields: Codable {
        var list: String?
        var id: Int?
        var ids: [Int]?
        var rating: String?
        var date: String?
        var flag: Bool?
        var files: [String]?
        var path: String?
        var slug: String?
        var name: String?
        var color: String?
        var description: String?
        var slugs: [String]?
        var add: Add?
        var move: Move?
        var newList: MovieList?
    }

    public func pendingChange(createdAt: Date) throws -> PendingChange {
        var f = Fields()
        switch self {
        case .add(let a): f.add = a
        case .move(let m): f.move = m
        case .remove(let list, let id): f.list = list; f.id = id
        case .removeEverywhere(let id, let flag): f.id = id; f.flag = flag
        case .setRating(let id, let rating): f.id = id; f.rating = rating
        case .setAddedDate(let list, let id, let date): f.list = list; f.id = id; f.date = date
        case .uploadScreenshots(let id, let files): f.id = id; f.files = files
        case .deleteScreenshot(let id, let path): f.id = id; f.path = path
        case .createList(let l): f.newList = l
        case .updateList(let slug, let name, let color, let description):
            f.slug = slug; f.name = name; f.color = color; f.description = description
        case .deleteList(let slug): f.slug = slug
        case .reorderLists(let slugs): f.slugs = slugs
        case .refresh(let ids): f.ids = ids
        }
        let data = try JSONFileStore.makeEncoder().encode(f)
        return PendingChange(service: .nowmovies, kind: kind, payload: data, createdAt: createdAt)
    }

    public init(_ change: PendingChange) throws {
        let f = try JSONFileStore.makeDecoder().decode(Fields.self, from: change.payload)
        func need<T>(_ v: T?) throws -> T {
            guard let v else { throw APIError.decoding("missing field in \(change.kind)") }
            return v
        }
        switch change.kind {
        case "movies.add": self = .add(try need(f.add))
        case "movies.move": self = .move(try need(f.move))
        case "movies.remove": self = .remove(list: try need(f.list), id: try need(f.id))
        case "movies.removeEverywhere": self = .removeEverywhere(id: try need(f.id), deleteScreenshots: f.flag ?? false)
        case "movies.setRating": self = .setRating(id: try need(f.id), rating: f.rating)
        case "movies.setAddedDate": self = .setAddedDate(list: try need(f.list), id: try need(f.id), date: f.date)
        case "movies.uploadScreenshots": self = .uploadScreenshots(id: try need(f.id), files: f.files ?? [])
        case "movies.deleteScreenshot": self = .deleteScreenshot(id: try need(f.id), path: try need(f.path))
        case "movies.createList": self = .createList(try need(f.newList))
        case "movies.updateList":
            self = .updateList(slug: try need(f.slug), name: f.name, color: f.color, description: f.description)
        case "movies.deleteList": self = .deleteList(slug: try need(f.slug))
        case "movies.reorderLists": self = .reorderLists(f.slugs ?? [])
        case "movies.refresh": self = .refresh(ids: f.ids ?? [])
        default: throw APIError.decoding("unknown change \(change.kind)")
        }
    }
}

extension MovieCatalog {
    /// Applies a change the way the server will (`admin/api.php`), so the screens show it before it is sent.
    public mutating func apply(_ change: MoviesChange) {
        switch change {
        case .add(let a): applyAdd(a)
        case .move(let m):
            guard let source = movie(m.id, in: m.from) ?? record(m.id) else { return }
            if movie(m.id, in: m.from) == nil && movie(m.id, in: m.to) == nil { return }
            applyAdd(.init(list: m.to, movie: source, rating: m.rating, addedDate: m.addedDate))
            if m.from != m.to { movies[m.from]?.removeAll { $0.id == m.id } }
        case .remove(let list, let id):
            movies[list]?.removeAll { $0.id == id }
        case .removeEverywhere(let id, _):
            for key in movies.keys { movies[key]?.removeAll { $0.id == id } }
        case .setRating(let id, let rating):
            let value = MovieRating.normalized(rating)
            updateEverywhere(id) { $0.rating = value }
        case .setAddedDate(let list, let id, let date):
            guard let i = movies[list]?.firstIndex(where: { $0.id == id }) else { return }
            movies[list]?[i].addedDate = date
        case .uploadScreenshots:
            break // shown from the uploads folder until the server answers
        case .deleteScreenshot(let id, let path):
            updateEverywhere(id) { $0.screenshots.removeAll { $0 == path } }
        case .createList(let l):
            guard list(l.slug) == nil else { return }
            lists.append(l)
            movies[l.slug] = movies[l.slug] ?? []
        case .updateList(let slug, let name, let color, let description):
            guard let i = lists.firstIndex(where: { $0.slug == slug }) else { return }
            if let name { lists[i].name = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name }
            if let color { lists[i].color = color }
            if let description { lists[i].description = description }
        case .deleteList(let slug):
            guard let l = list(slug), l.canDelete else { return }
            lists.removeAll { $0.slug == slug }
            movies[slug] = nil
        case .reorderLists(let slugs):
            var ordered: [MovieList] = []
            for s in slugs { if let l = list(s), !ordered.contains(l) { ordered.append(l) } }
            ordered += lists.filter { !ordered.contains($0) }
            lists = ordered
        case .refresh:
            break
        }
    }

    private mutating func updateEverywhere(_ id: Int, _ body: (inout Movie) -> Void) {
        for key in movies.keys {
            guard let i = movies[key]?.firstIndex(where: { $0.id == id }) else { continue }
            body(&movies[key]![i])
        }
    }

    private mutating func applyAdd(_ a: MoviesChange.Add) {
        let id = a.movie.id
        let existing = movie(id, in: a.list)
        let rating: String?
        if let given = a.rating, let n = MovieRating.normalized(given) {
            rating = n
        } else {
            rating = existing?.rating ?? self.rating(for: id) ?? a.movie.rating
        }
        var shots = screenshots(for: id)
        for s in a.movie.screenshots where !shots.contains(s) { shots.append(s) }
        let date = a.addedDate ?? existing?.addedDate
        let record = a.movie.withListFields(rating: rating, addedDate: date, screenshots: shots)
        if list(a.list) == nil { lists.append(MovieList(slug: a.list)) }
        var items = movies[a.list] ?? []
        if let i = items.firstIndex(where: { $0.id == id }) { items[i] = record } else { items.append(record) }
        movies[a.list] = items
        // The server copies the rating to every other list holding the film.
        if a.rating != nil, let rating {
            updateEverywhere(id) { $0.rating = rating }
        }
    }
}
