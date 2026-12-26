import Foundation

/// Everything known about the FrogShop inventory at one moment: the server's rows (or, with pending changes applied,
/// what the phone shows). Server-truth copies are saved in the MirrorStore.
public struct ShopSnapshot: Equatable, Sendable {
    public var containers: [Int: ShopContainer]
    public var items: [Int: ShopItem]
    public var listings: [Int: ShopListing]
    public var links: Set<ShopLink>
    public var photos: [Int: ShopPhoto]
    public var room: ShopRoomSize
    /// True when the copy holds every row (from `/api/specchio`); false when pieced together from the old routes.
    public var complete: Bool
    /// The server time of the last mirror answer, used as the next `da`.
    public var cursor: String?

    public init(containers: [ShopContainer] = [], items: [ShopItem] = [], listings: [ShopListing] = [],
                links: [ShopLink] = [], photos: [ShopPhoto] = [], room: ShopRoomSize = .standard,
                complete: Bool = false, cursor: String? = nil) {
        self.containers = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.listings = Dictionary(listings.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.links = Self.uniqueLinks(links)
        self.photos = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.room = room
        self.complete = complete
        self.cursor = cursor
    }

    public static let empty = ShopSnapshot()

    public var isEmpty: Bool { containers.isEmpty && items.isEmpty }

    /// One link per (item, listing): the timestamp is not part of the identity.
    static func uniqueLinks(_ links: [ShopLink]) -> Set<ShopLink> {
        var seen: [String: ShopLink] = [:]
        for l in links { seen[l.key] = l }
        return Set(seen.values)
    }

    mutating func upsertLink(_ link: ShopLink) {
        links = links.filter { $0.key != link.key }
        links.insert(link)
    }

    mutating func removeLink(key: String) {
        links = links.filter { $0.key != key }
    }

    /// Removes an item and what only it owned, following the server's `elimina`: its photos and links go; each listing
    /// no other item shares is kept as sold when the item was sold, otherwise removed with its photos.
    mutating func deleteItem(_ id: Int, now: String) {
        guard let item = items[id] else { return }
        let wasSold = item.status == .sold
        let own = links.filter { $0.itemId == id }
        items[id] = nil
        for (pid, p) in photos where p.itemId == id { photos[pid] = nil }
        links.subtract(own)
        for link in own {
            if links.contains(where: { $0.listingId == link.listingId }) { continue }
            if wasSold {
                if var l = listings[link.listingId] {
                    l.state = "venduto"
                    l.soldAt = l.soldAt ?? now
                    l.updatedAt = now
                    listings[link.listingId] = l
                }
            } else {
                listings[link.listingId] = nil
                for (pid, p) in photos where p.listingId == link.listingId { photos[pid] = nil }
            }
        }
    }
}

/// A snapshot with its lookups built once, for the screens. Cheap to copy.
public struct ShopCatalog: Sendable {
    public let snapshot: ShopSnapshot
    public let listingIdsByItem: [Int: [Int]]
    public let itemIdsByListing: [Int: [Int]]
    public let photoIdsByItem: [Int: [Int]]
    public let photoIdsByListing: [Int: [Int]]
    public let itemIdsByContainer: [Int: [Int]]
    /// Containers in the server's order: by label length, then label ("2" before "10").
    public let containers: [ShopContainer]
    /// Folded item and listing titles per item, for search.
    let searchText: [Int: [String]]

    public init(_ snapshot: ShopSnapshot) {
        self.snapshot = snapshot
        var byItem: [Int: [Int]] = [:]
        var byListing: [Int: [Int]] = [:]
        for l in snapshot.links {
            byItem[l.itemId, default: []].append(l.listingId)
            byListing[l.listingId, default: []].append(l.itemId)
        }
        listingIdsByItem = byItem.mapValues { $0.sorted() }
        itemIdsByListing = byListing.mapValues { $0.sorted() }
        var photosItem: [Int: [Int]] = [:]
        var photosListing: [Int: [Int]] = [:]
        for p in snapshot.photos.values {
            if let i = p.itemId { photosItem[i, default: []].append(p.id) }
            if let l = p.listingId { photosListing[l, default: []].append(p.id) }
        }
        photoIdsByItem = photosItem
        photoIdsByListing = photosListing
        var inContainer: [Int: [Int]] = [:]
        for item in snapshot.items.values where !item.isMerged {
            if let c = item.containerId { inContainer[c, default: []].append(item.id) }
        }
        itemIdsByContainer = inContainer
        containers = snapshot.containers.values.sorted(by: Self.containerOrder)
        var text: [Int: [String]] = [:]
        for item in snapshot.items.values where !item.isMerged {
            text[item.id] = ([item.title] + (byItem[item.id] ?? []).compactMap { snapshot.listings[$0]?.title }).map(ShopText.fold)
        }
        searchText = text
    }

    public static let empty = ShopCatalog(.empty)

    static func containerOrder(_ a: ShopContainer, _ b: ShopContainer) -> Bool {
        if a.number.count != b.number.count { return a.number.count < b.number.count }
        if a.number != b.number { return a.number < b.number }
        return a.id < b.id
    }

    // MARK: Lookups

    public func item(_ id: Int) -> ShopItem? { snapshot.items[id] }
    public func container(_ id: Int?) -> ShopContainer? { id.flatMap { snapshot.containers[$0] } }
    public func listing(_ id: Int) -> ShopListing? { snapshot.listings[id] }

    public func listings(of itemId: Int) -> [ShopListing] {
        (listingIdsByItem[itemId] ?? []).compactMap { snapshot.listings[$0] }
    }

    /// Items sharing a listing (a lot listed once).
    public func items(sharing listingId: Int) -> [ShopItem] {
        (itemIdsByListing[listingId] ?? []).compactMap { snapshot.items[$0] }
    }

    // MARK: Names

    /// Every name an item goes by: its own title first, then the titles of its listings that say something else
    /// (an eBay title is rarely the name typed in FrogShop). Blank and repeated names (case and spacing ignored)
    /// are left out; an item without a title of its own still shows its listings' names.
    public func names(of itemId: Int) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        let own = item(itemId)?.title
        for raw in [own] + listings(of: itemId).sorted(by: { $0.id < $1.id }).map(\.title) {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let key = name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if seen.insert(key).inserted { names.append(name) }
        }
        return names
    }

    /// The name to show for an item: its title, or its first listing's when the title is blank.
    public func displayName(of itemId: Int) -> String { names(of: itemId).first ?? "Untitled item" }

    // MARK: Listing state

    /// What a listing is really doing, given its items. FrogShop's "Mark sold" puts the item in the trash and leaves
    /// its listing `attivo`, so that Restore can undo the sale; the server writes `venduto` on the listing only at
    /// Delete Forever (`dati.ts` `segnaVenduto` / `elimina`, `cestino.py`). Read raw, a sold item's listing looked
    /// active everywhere. Here a listing whose items are all in the trash, at least one of them sold, reads as sold
    /// (what Delete Forever will write); a lot that still holds a live item stays open.
    public func state(of listing: ShopListing) -> String {
        guard listing.isOpen else { return listing.state }
        let owners = items(sharing: listing.id).filter { !$0.isMerged }
        guard !owners.isEmpty, owners.allSatisfy(\.isTrashed), owners.contains(where: \.isSold) else { return listing.state }
        return "venduto"
    }

    public func stateLabel(of listing: ShopListing) -> String { ShopListing.label(state(of: listing)) }

    /// Still selling: open by its state and holding at least one item that is not in the trash (a listing whose
    /// items were all thrown away is no stock either). A listing linked to no item keeps its own state.
    public func isOpen(_ listing: ShopListing) -> Bool {
        guard ShopListing.isOpen(state(of: listing)) else { return false }
        let owners = items(sharing: listing.id).filter { !$0.isMerged }
        return owners.isEmpty || owners.contains { !$0.isTrashed }
    }

    /// The item's own photos plus its listings' photos, by display order (no cap: the old page showed 12).
    public func photos(of itemId: Int) -> [ShopPhoto] {
        var ids = Set(photoIdsByItem[itemId] ?? [])
        for l in listingIdsByItem[itemId] ?? [] { ids.formUnion(photoIdsByListing[l] ?? []) }
        return ids.compactMap { snapshot.photos[$0] }.sorted(by: Self.photoOrder)
    }

    static func photoOrder(_ a: ShopPhoto, _ b: ShopPhoto) -> Bool {
        let oa = a.order ?? Int.max, ob = b.order ?? Int.max
        if oa != ob { return oa < ob }
        // Photos not uploaded yet (negative ids) go last, in the order they were taken.
        if (a.id < 0) != (b.id < 0) { return a.id > 0 }
        return a.id < 0 ? a.id > b.id : a.id < b.id
    }

    /// The thumbnail of a row: the item's first photo, else its listings' first photo.
    public func cover(of itemId: Int) -> ShopPhoto? {
        let own = (photoIdsByItem[itemId] ?? []).compactMap { snapshot.photos[$0] }.sorted(by: Self.photoOrder)
        if let first = own.first { return first }
        var fromListings: [ShopPhoto] = []
        for l in listingIdsByItem[itemId] ?? [] {
            fromListings += (photoIdsByListing[l] ?? []).compactMap { snapshot.photos[$0] }
        }
        return fromListings.sorted(by: Self.photoOrder).first
    }

    /// Items in a container (trash included: still physically there), by title.
    public func items(in containerId: Int) -> [ShopItem] {
        (itemIdsByContainer[containerId] ?? []).compactMap { snapshot.items[$0] }.sorted(by: Self.titleOrder)
    }

    /// The tile number: items in the box, trash included, merged excluded (same as the server's `quanti`).
    public func count(in containerId: Int) -> Int { itemIdsByContainer[containerId]?.count ?? 0 }

    /// Everything in the trash, newest first.
    public var trash: [ShopItem] {
        snapshot.items.values.filter { $0.isTrashed && !$0.isMerged }.sorted {
            if $0.trashedAt != $1.trashedAt { return ($0.trashedAt ?? "") > ($1.trashedAt ?? "") }
            return $0.id > $1.id
        }
    }

    /// Live items with no container, by title.
    public var uncontained: [ShopItem] {
        snapshot.items.values.filter { $0.containerId == nil && !$0.isMerged && !$0.isTrashed }.sorted(by: Self.titleOrder)
    }

    public struct Summary: Equatable, Sendable {
        /// Live items (not merged, not in the trash).
        public var items: Int
        public var containers: Int
        public var trash: Int
        /// Containers the live items are spread over.
        public var usedContainers: Int
    }

    public var summary: Summary {
        var live = 0, trash = 0
        var used = Set<Int>()
        for item in snapshot.items.values where !item.isMerged {
            if item.isTrashed { trash += 1 } else {
                live += 1
                if let c = item.containerId { used.insert(c) }
            }
        }
        return Summary(items: live, containers: snapshot.containers.count, trash: trash, usedContainers: used.count)
    }

    static func titleOrder(_ a: ShopItem, _ b: ShopItem) -> Bool {
        let c = a.title.localizedCaseInsensitiveCompare(b.title)
        if c != .orderedSame { return c == .orderedAscending }
        return a.id < b.id
    }

    // MARK: Search ("Where is it?")

    /// Matches every word of the query (case- and accent-insensitive) in the item's title or any linked listing's
    /// title. Merged items are left out; trashed ones are kept (still in the box). Uncontained last, then by title.
    public func search(_ query: String, limit: Int? = nil) -> [ShopItem] {
        let terms = ShopText.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        var hits: [ShopItem] = []
        for item in snapshot.items.values where !item.isMerged {
            let hay = searchText[item.id] ?? []
            if terms.allSatisfy({ term in hay.contains { $0.contains(term) } }) { hits.append(item) }
        }
        hits.sort {
            let a = $0.containerId == nil, b = $1.containerId == nil
            if a != b { return !a }
            return Self.titleOrder($0, $1)
        }
        if let limit { return Array(hits.prefix(limit)) }
        return hits
    }

    /// "in 23 · Lego bags" or "No container".
    public func whereLine(_ item: ShopItem) -> String {
        guard let c = container(item.containerId) else { return "No container" }
        return "in \(c.label)"
    }

    // MARK: Global search

    /// One entry per item for the app-wide search: title, where it is, listing titles and note.
    public func searchItems() -> [SearchItem] {
        snapshot.items.values.filter { !$0.isMerged }.map { item in
            var subtitle = whereLine(item)
            if item.isSold { subtitle += " · sold" } else if item.isTrashed { subtitle += " · in the trash" }
            let ls = listings(of: item.id)
            let body = (ls.compactMap(\.title) + ls.map { ShopPlatform(raw: $0.platform).label } + [item.note ?? ""])
                .filter { !$0.isEmpty }.joined(separator: " ")
            return SearchItem(id: "shop:\(item.id)", section: .shop, title: item.title, subtitle: subtitle, body: body,
                              date: ShopDate.parse(item.updatedAt))
        }
    }
}

enum ShopText {
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}
