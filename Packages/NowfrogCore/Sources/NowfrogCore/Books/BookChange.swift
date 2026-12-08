import Foundation

/// One write to BookFrog, queued in the SyncQueue and replayed on the bridge (`backend/bookfrog/bridge.php`).
/// Every operation is small and idempotent, so a replay after a lost answer does no harm; the same `apply` runs
/// on the phone (optimistic) and, in PHP, on the server.
public enum BookChange: Codable, Equatable, Sendable {
    /// Upsert by the phone's id: a replay merges instead of duplicating.
    case createBook(Book)
    /// Only the changed keys; `.null` removes a key. Never replaces the whole object (dossier bug 1).
    case patchBook(id: String, fields: [String: JSONValue])
    /// Also removes the book from every list and its cover file (dossier bug 12).
    case deleteBook(id: String)
    /// The image waits in the pending-covers folder under `file`.
    case uploadCover(bookId: String, file: String)
    case deleteCover(bookId: String)
    case createList(id: String, name: String)
    case renameList(id: String, name: String)
    case deleteList(id: String)
    case reorderLists(ids: [String])
    case addToList(listId: String, bookIds: [String])
    case removeFromList(listId: String, bookIds: [String])
    case reorderList(listId: String, bookIds: [String])
    /// Empties the books and every list's ids (dossier bug 12: lists were left pointing at nothing).
    case clearLibrary
    /// Activity events, stored by the bridge in `data/events.json`.
    case addEvents([ActivityEvent])

    public var kind: String {
        switch self {
        case .createBook: return "book.create"
        case .patchBook: return "book.patch"
        case .deleteBook: return "book.delete"
        case .uploadCover: return "cover.upload"
        case .deleteCover: return "cover.delete"
        case .createList: return "list.create"
        case .renameList: return "list.rename"
        case .deleteList: return "list.delete"
        case .reorderLists: return "lists.reorder"
        case .addToList: return "list.add"
        case .removeFromList: return "list.remove"
        case .reorderList: return "list.reorder"
        case .clearLibrary: return "library.clear"
        case .addEvents: return "events.add"
        }
    }

    public func pendingChange(at date: Date) throws -> PendingChange {
        PendingChange(service: .bookfrog, kind: kind, payload: try JSONFileStore.makeEncoder().encode(self), createdAt: date)
    }

    public init(_ pending: PendingChange) throws {
        self = try JSONFileStore.makeDecoder().decode(BookChange.self, from: pending.payload)
    }

    /// The same effect the server gives the change.
    public func apply(to lib: inout BookLibrary, now: Date) {
        switch self {
        case .createBook(let book):
            if let i = lib.books.firstIndex(where: { $0.id == book.id }) {
                lib.books[i] = lib.books[i].applying(book.raw.filter { $0.key != "id" })
            } else {
                var b = book
                if b.added == nil { b.added = now }
                lib.books.append(b)
            }
        case .patchBook(let id, let fields):
            if let i = lib.books.firstIndex(where: { $0.id == id }) { lib.books[i] = lib.books[i].applying(fields) }
        case .deleteBook(let id):
            lib.books.removeAll { $0.id == id }
            for i in lib.lists.indices { lib.lists[i].bookIds.removeAll { $0 == id } }
        case .uploadCover:
            break
        case .deleteCover(let bookId):
            if let i = lib.books.firstIndex(where: { $0.id == bookId }) { lib.books[i].cover = "" }
        case .createList(let id, let name):
            guard !lib.lists.contains(where: { $0.id == id }) else { return }
            lib.lists.append(BookList(id: id, name: name, bookIds: [], created: (now.timeIntervalSince1970 * 1000).rounded()))
        case .renameList(let id, let name):
            if let i = lib.lists.firstIndex(where: { $0.id == id }) { lib.lists[i].name = name }
        case .deleteList(let id):
            lib.lists.removeAll { $0.id == id }
        case .reorderLists(let ids):
            lib.lists = Self.reordered(lib.lists, by: ids, id: \.id)
        case .addToList(let listId, let bookIds):
            guard let i = lib.lists.firstIndex(where: { $0.id == listId }) else { return }
            for b in bookIds where !lib.lists[i].bookIds.contains(b) { lib.lists[i].bookIds.append(b) }
        case .removeFromList(let listId, let bookIds):
            guard let i = lib.lists.firstIndex(where: { $0.id == listId }) else { return }
            lib.lists[i].bookIds.removeAll { bookIds.contains($0) }
        case .reorderList(let listId, let bookIds):
            guard let i = lib.lists.firstIndex(where: { $0.id == listId }) else { return }
            lib.lists[i].bookIds = Self.reordered(lib.lists[i].bookIds, by: bookIds, id: { $0 })
        case .clearLibrary:
            lib.books = []
            for i in lib.lists.indices { lib.lists[i].bookIds = [] }
        case .addEvents:
            break
        }
    }

    /// The given ids first, in their order; everything else after, in its old order.
    static func reordered<T>(_ items: [T], by ids: [String], id: (T) -> String) -> [T] {
        var rank: [String: Int] = [:]
        for (i, x) in ids.enumerated() where rank[x] == nil { rank[x] = i }
        return items.enumerated().sorted { l, r in
            let a = rank[id(l.element)], b = rank[id(r.element)]
            switch (a, b) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return l.offset < r.offset
            }
        }.map(\.element)
    }
}
