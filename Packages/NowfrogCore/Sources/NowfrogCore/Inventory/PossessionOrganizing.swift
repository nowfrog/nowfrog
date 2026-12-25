import Foundation

public enum PossessionError: Error, Equatable, LocalizedError {
    case unavailable
    case notFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "The Inventory can't be read right now. Unlock the phone and try again."
        case .notFound: return "That item, place or category no longer exists."
        case .invalid(let why): return why
        }
    }
}

// MARK: Places

extension PossessionFile {
    /// "Home › Bedroom › Wardrobe" (a loop or a missing parent just stops the path).
    public func path(of id: UUID?, separator: String = " › ") -> String {
        chain(of: id).map(\.name).joined(separator: separator)
    }

    /// The place and its parents, outermost first.
    public func chain(of id: UUID?) -> [PossessionPlace] {
        var out: [PossessionPlace] = []
        var seen = Set<UUID>()
        var current = place(id)
        while let p = current, seen.insert(p.id).inserted {
            out.insert(p, at: 0)
            current = place(p.parentId)
        }
        return out
    }

    /// The place and every place inside it (for filtering: a place includes what sits in its sub-places).
    public func subtree(of id: UUID) -> Set<UUID> {
        var out: Set<UUID> = [id]
        var frontier = [id]
        while let next = frontier.popLast() {
            for p in places where p.parentId == next && out.insert(p.id).inserted { frontier.append(p.id) }
        }
        return out
    }

    public func children(of parent: UUID?) -> [PossessionPlace] {
        places.filter { $0.parentId == parent }
    }

    /// Every place depth-first in Andrea's order, with its depth (for pickers and the places list).
    public func placeTree() -> [(place: PossessionPlace, depth: Int)] {
        var out: [(PossessionPlace, Int)] = []
        var seen = Set<UUID>()
        func walk(_ parent: UUID?, _ depth: Int) {
            for p in children(of: parent) where seen.insert(p.id).inserted {
                out.append((p, depth))
                walk(p.id, depth + 1)
            }
        }
        walk(nil, 0)
        // Places whose parent is gone (or in a loop) still show, at the top level.
        for p in places where !seen.contains(p.id) {
            seen.insert(p.id)
            out.append((p, 0))
            walk(p.id, 1)
        }
        return out
    }

    @discardableResult
    public mutating func addPlace(_ name: String, parent: UUID? = nil, id: UUID = UUID()) throws -> PossessionPlace {
        let n = try Self.cleanName(name)
        if let parent, place(parent) == nil { throw PossessionError.notFound }
        let p = PossessionPlace(id: id, name: n, parentId: parent)
        places.append(p)
        return p
    }

    public mutating func renamePlace(_ id: UUID, to name: String) throws {
        let n = try Self.cleanName(name)
        guard let i = places.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
        places[i].name = n
    }

    /// Moves a place inside another (nil: the top level); refused inside itself or one of its own sub-places.
    public mutating func movePlace(_ id: UUID, under parent: UUID?) throws {
        guard let i = places.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
        if let parent {
            guard place(parent) != nil else { throw PossessionError.notFound }
            if subtree(of: id).contains(parent) { throw PossessionError.invalid("A place can't go inside itself.") }
        }
        places[i].parentId = parent
    }

    /// Deletes a place: the places inside it move up to its parent; its items and books are left with no place.
    public mutating func deletePlace(_ id: UUID) throws {
        guard let i = places.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
        let parent = places[i].parentId
        places.remove(at: i)
        for j in places.indices where places[j].parentId == id { places[j].parentId = parent }
        for j in items.indices where items[j].placeId == id { items[j].placeId = nil }
        bookPlaces = bookPlaces.filter { $0.value != id }
    }

    /// Reorders the places sharing `parent` (offsets as in SwiftUI's `onMove`, among those siblings only).
    public mutating func movePlaces(under parent: UUID?, from source: IndexSet, to destination: Int) {
        let siblings = children(of: parent)
        var reordered = siblings
        reordered.possessionMove(fromOffsets: source, toOffset: destination)
        var slots = places.indices.filter { places[$0].parentId == parent }.makeIterator()
        for p in reordered {
            if let slot = slots.next() { places[slot] = p }
        }
    }

    // MARK: Categories

    @discardableResult
    public mutating func addCategory(_ name: String, symbol: String? = nil,
                                     depreciation: PossessionDepreciation = .custom) throws -> PossessionCategory {
        let n = try Self.cleanName(name)
        if categories.contains(where: { $0.name.compare(n, options: [.caseInsensitive]) == .orderedSame }) {
            throw PossessionError.invalid("There is already a category called \(n).")
        }
        let c = PossessionCategory(id: "c-" + UUID().uuidString.lowercased(), name: n, symbol: Self.clean(symbol),
                                   depreciates: false, depreciation: depreciation)
        // New ones go before Other, which stays last unless Andrea moved it.
        if let other = categories.firstIndex(where: \.isOther), other == categories.count - 1 {
            categories.insert(c, at: other)
        } else {
            categories.append(c)
        }
        return c
    }

    /// Name, icon and depreciation of a category.
    public mutating func updateCategory(_ c: PossessionCategory) throws {
        guard let i = categories.firstIndex(where: { $0.id == c.id }) else { throw PossessionError.notFound }
        let n = try Self.cleanName(c.name)
        if categories.contains(where: { $0.id != c.id && $0.name.compare(n, options: [.caseInsensitive]) == .orderedSame }) {
            throw PossessionError.invalid("There is already a category called \(n).")
        }
        var updated = c
        updated.name = n
        updated.symbol = Self.clean(c.symbol)
        categories[i] = updated
    }

    /// Deletes a category: its items move to Other. Other itself can't be deleted.
    public mutating func deleteCategory(_ id: String) throws {
        guard id != PossessionCategory.otherID else { throw PossessionError.invalid("Other can't be deleted.") }
        guard let i = categories.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
        categories.remove(at: i)
        for j in items.indices where items[j].category == id { items[j].category = PossessionCategory.otherID }
    }

    public mutating func moveCategories(from source: IndexSet, to destination: Int) {
        categories.possessionMove(fromOffsets: source, toOffset: destination)
    }

    static func cleanName(_ s: String) throws -> String {
        let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw PossessionError.invalid("Give it a name.") }
        return String(n.prefix(120))
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

extension Array {
    /// SwiftUI's `move(fromOffsets:toOffset:)`, here so Core (Foundation only) has it too.
    mutating func possessionMove(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().filter { indices.contains($0) }.map { self[$0] }
        let before = source.filter { $0 < destination }.count
        for i in source.sorted(by: >) where indices.contains(i) { remove(at: i) }
        insert(contentsOf: moving, at: Swift.max(0, Swift.min(count, destination - before)))
    }
}
