import Foundation

/// A change made on the phone, queued for the FrogShop server (`PendingChange.payload`). Ids below zero are local:
/// things created here that the server has not numbered yet; they are swapped for the server's ids once it answers.
public enum ShopOperation: Codable, Equatable, Sendable {
    /// New item (`POST /api/articolo`); `ref` makes the retry idempotent on an updated server.
    case create(localId: Int, title: String, containerId: Int?, link: String?, localListingId: Int?, ref: String)
    case move(itemId: Int, containerId: Int?)
    case rename(itemId: Int, title: String)
    case setNote(itemId: Int, note: String?)
    /// Mark sold, optionally with the amount received and which listing sold.
    case sold(itemId: Int, amount: Decimal?, listingId: Int?)
    /// Throw away: to the trash without a sale.
    case discard(itemId: Int)
    case restore(itemId: Int)
    /// Delete forever (only from the trash).
    case delete(itemId: Int)
    /// A photo taken here; `file` is in the uploads folder until it is sent.
    case photo(itemId: Int, localPhotoId: Int, file: String)
    /// Change a listing's asking price (server update).
    case price(listingId: Int, price: Decimal?)
    /// Attach a listing link to an existing item (server update).
    case attachLink(itemId: Int, url: String, localListingId: Int, ref: String)

    public var kind: String {
        switch self {
        case .create: return "shop.create"
        case .move: return "shop.move"
        case .rename: return "shop.rename"
        case .setNote: return "shop.note"
        case .sold: return "shop.sold"
        case .discard: return "shop.discard"
        case .restore: return "shop.restore"
        case .delete: return "shop.delete"
        case .photo: return "shop.photo"
        case .price: return "shop.price"
        case .attachLink: return "shop.link"
        }
    }

    /// Every item, listing or photo id the operation mentions.
    var mentionedIds: [Int] {
        switch self {
        case .create(let l, _, let c, _, let ll, _): return [l] + [c, ll].compactMap { $0 }
        case .move(let i, let c): return [i] + [c].compactMap { $0 }
        case .rename(let i, _), .setNote(let i, _), .discard(let i), .restore(let i), .delete(let i): return [i]
        case .sold(let i, _, let l): return [i] + [l].compactMap { $0 }
        case .photo(let i, let p, _): return [i, p]
        case .price(let l, _): return [l]
        case .attachLink(let i, _, let l, _): return [i, l]
        }
    }

    /// The same operation with local ids that the server has numbered replaced by the server's ids.
    public func resolved(_ map: [Int: Int]) -> ShopOperation {
        func r(_ id: Int) -> Int { id < 0 ? (map[id] ?? id) : id }
        func ro(_ id: Int?) -> Int? { id.map(r) }
        switch self {
        case .create(let l, let t, let c, let link, let ll, let ref):
            return .create(localId: l, title: t, containerId: ro(c), link: link, localListingId: ll, ref: ref)
        case .move(let i, let c): return .move(itemId: r(i), containerId: ro(c))
        case .rename(let i, let t): return .rename(itemId: r(i), title: t)
        case .setNote(let i, let n): return .setNote(itemId: r(i), note: n)
        case .sold(let i, let a, let l): return .sold(itemId: r(i), amount: a, listingId: ro(l))
        case .discard(let i): return .discard(itemId: r(i))
        case .restore(let i): return .restore(itemId: r(i))
        case .delete(let i): return .delete(itemId: r(i))
        case .photo(let i, let p, let f): return .photo(itemId: r(i), localPhotoId: p, file: f)
        case .price(let l, let p): return .price(listingId: r(l), price: p)
        case .attachLink(let i, let u, let ll, let ref): return .attachLink(itemId: r(i), url: u, localListingId: ll, ref: ref)
        }
    }

    // MARK: Showing it before the server has it

    /// Applies the change to a snapshot the way the server will, so the screens show it at once (also offline).
    public func apply(to s: inout ShopSnapshot, now: String) {
        switch self {
        case .create(let localId, let title, let containerId, let link, let localListingId, _):
            guard s.items[localId] == nil else { return }
            s.items[localId] = ShopItem(id: localId, title: title, containerId: containerId, state: ShopItemStatus.forSale.rawValue,
                                        createdAt: now, manualState: true, updatedAt: now)
            if let link, let lid = localListingId, let parsed = try? ShopLinkParser.parse(link) {
                Self.addListing(&s, id: lid, parsed: parsed, title: title, itemId: localId, now: now)
            }
        case .move(let id, let containerId):
            s.items[id]?.containerId = containerId
            s.items[id]?.updatedAt = now
        case .rename(let id, let title):
            s.items[id]?.title = title
            s.items[id]?.updatedAt = now
        case .setNote(let id, let note):
            s.items[id]?.note = note
            s.items[id]?.updatedAt = now
        case .sold(let id, let amount, let listingId):
            guard var item = s.items[id], !item.isSold else { return }
            if !item.isTrashed { item.previousState = item.state }
            item.state = ShopItemStatus.sold.rawValue
            item.manualState = true
            item.trashedAt = now
            item.updatedAt = now
            if let amount {
                let own = s.links.filter { $0.itemId == id }.map(\.listingId).sorted()
                let chosen = listingId ?? (own.count == 1 ? own[0] : nil)
                if let chosen, own.contains(chosen) {
                    s.listings[chosen]?.finalPrice = amount
                    s.listings[chosen]?.updatedAt = now
                } else if own.isEmpty {
                    item.finalPrice = amount
                }
            }
            s.items[id] = item
        case .discard(let id):
            guard var item = s.items[id], !item.isTrashed else { return }
            item.previousState = item.state
            item.state = ShopItemStatus.notListed.rawValue
            item.manualState = true
            item.trashedAt = now
            item.updatedAt = now
            s.items[id] = item
        case .restore(let id):
            guard var item = s.items[id] else { return }
            item.state = item.previousState ?? ShopItemStatus.forSale.rawValue
            item.previousState = nil
            item.trashedAt = nil
            item.updatedAt = now
            s.items[id] = item
        case .delete(let id):
            s.deleteItem(id, now: now)
        case .photo(let id, let photoId, let file):
            guard s.items[id] != nil, s.photos[photoId] == nil else { return }
            let next = (s.photos.values.filter { $0.itemId == id }.compactMap(\.order).max() ?? -1) + 1
            s.photos[photoId] = ShopPhoto(id: photoId, itemId: id, order: next, updatedAt: now, localFile: file)
        case .price(let id, let price):
            s.listings[id]?.price = price
            s.listings[id]?.updatedAt = now
        case .attachLink(let id, let url, let localListingId, _):
            guard let item = s.items[id], let parsed = try? ShopLinkParser.parse(url) else { return }
            Self.addListing(&s, id: localListingId, parsed: parsed, title: item.title, itemId: id, now: now)
        }
    }

    static func addListing(_ s: inout ShopSnapshot, id: Int, parsed: ShopLinkParser.Parsed, title: String, itemId: Int,
                           now: String) {
        s.listings[id] = ShopListing(id: id, platform: parsed.platform, externalId: parsed.externalId, url: parsed.url,
                                     title: title, currency: "EUR", state: "attivo", origin: "manuale", seenAt: now,
                                     updatedAt: now)
        s.upsertLink(ShopLink(itemId: itemId, listingId: id, updatedAt: now))
    }
}
