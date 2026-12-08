import Foundation

/// Folding server answers into the saved copy. Pure functions, so every rule is tested on its own.
public enum ShopMirrorMerge {
    /// How far back the next `da` reaches: a write stamped just before our request may commit just after it.
    public static let overlap: TimeInterval = 120

    /// The `da` to send: the last server time minus the overlap.
    public static func since(_ cursor: String?) -> String? {
        guard let cursor, let date = ShopDate.parse(cursor) else { return nil }
        return ShopDate.string(date.addingTimeInterval(-overlap))
    }

    /// `/api/specchio`: a complete answer replaces everything; otherwise rows are upserted and tombstones remove
    /// rows that are not newer than the deletion.
    public static func apply(_ answer: FrogShopAPI.MirrorResponse, to base: ShopSnapshot) -> ShopSnapshot {
        let rows = answer.righe
        if answer.completo || !base.complete {
            return ShopSnapshot(containers: rows.recipiente, items: rows.oggetto, listings: rows.annuncio,
                                links: rows.oggetto_annuncio, photos: rows.foto, room: base.room, complete: true,
                                cursor: answer.adesso)
        }
        var s = base
        for c in rows.recipiente { s.containers[c.id] = c }
        for i in rows.oggetto { s.items[i.id] = i }
        for l in rows.annuncio { s.listings[l.id] = l }
        for l in rows.oggetto_annuncio { s.upsertLink(l) }
        for p in rows.foto { s.photos[p.id] = p }
        for t in answer.cancellazioni {
            func older(_ updated: String?) -> Bool { (updated ?? "") <= t.cancellato_il }
            switch t.tabella {
            case "recipiente":
                if let id = Int(t.riga_id), older(s.containers[id]?.updatedAt) { s.containers[id] = nil }
            case "oggetto":
                if let id = Int(t.riga_id), older(s.items[id]?.updatedAt) { s.items[id] = nil }
            case "annuncio":
                if let id = Int(t.riga_id), older(s.listings[id]?.updatedAt) { s.listings[id] = nil }
            case "foto":
                if let id = Int(t.riga_id), older(s.photos[id]?.updatedAt) { s.photos[id] = nil }
            case "oggetto_annuncio":
                if let link = s.links.first(where: { $0.key == t.riga_id }), older(link.updatedAt) { s.removeLink(key: t.riga_id) }
            default:
                continue
            }
        }
        s.cursor = answer.adesso
        s.complete = true
        return s
    }

    /// `GET /api/oggetto/:id`: the item, its listings (fields the answer lacks are kept) and links, and its photos.
    public static func apply(_ detail: FrogShopAPI.ItemDetail, to base: ShopSnapshot) -> ShopSnapshot {
        var s = base
        var item = detail.oggetto
        if let old = s.items[item.id] {
            // Columns an older server doesn't send.
            if item.finalPrice == nil { item.finalPrice = old.finalPrice }
            if item.previousState == nil { item.previousState = old.previousState }
        }
        s.items[item.id] = item
        let listingIds = Set(detail.annunci.map(\.id))
        for var l in detail.annunci {
            if let old = s.listings[l.id] {
                l.externalId = l.externalId ?? old.externalId
                l.title = l.title ?? old.title
                l.finalPrice = l.finalPrice ?? old.finalPrice
                l.origin = l.origin ?? old.origin
                l.seenAt = l.seenAt ?? old.seenAt
                l.soldAt = l.soldAt ?? old.soldAt
                l.goneAt = l.goneAt ?? old.goneAt
                l.updatedAt = l.updatedAt ?? old.updatedAt
            }
            s.listings[l.id] = l
            if !s.links.contains(where: { $0.itemId == item.id && $0.listingId == l.id }) {
                s.upsertLink(ShopLink(itemId: item.id, listingId: l.id, updatedAt: item.updatedAt))
            }
        }
        for link in s.links where link.itemId == item.id && !listingIds.contains(link.listingId) {
            s.removeLink(key: link.key)
        }
        for (index, p) in detail.foto.enumerated() where s.photos[p.id] == nil {
            s.photos[p.id] = ShopPhoto(id: p.id, itemId: item.id, order: index)
        }
        return s
    }

    /// The old routes only (server not updated): containers with positions, every container's items and the trash,
    /// laid over the previous copy so details fetched earlier (listings, prices, dates) are kept. Items no list
    /// reaches (no container, not in the trash) stay as they were.
    public static func legacy(room: FrogShopAPI.RoomResponse, containers: [Int: [FrogShopAPI.ListRow]],
                              trash: [FrogShopAPI.ListRow], base: ShopSnapshot) -> ShopSnapshot {
        var s = base
        s.containers = Dictionary(room.recipienti.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        s.room = room.misure
        s.complete = false
        s.cursor = nil
        let byNumber = Dictionary(room.recipienti.map { ($0.number, $0.id) }, uniquingKeysWith: { a, _ in a })
        func absorb(_ row: FrogShopAPI.ListRow, container: Int?) {
            var item = s.items[row.id] ?? ShopItem(id: row.id, title: row.titolo)
            item.title = row.titolo
            item.state = row.stato
            item.trashedAt = row.cestinato_il
            item.containerId = container
            s.items[row.id] = item
            if let photo = row.foto_id, s.photos[photo] == nil {
                s.photos[photo] = ShopPhoto(id: photo, itemId: row.id, order: 0)
            }
        }
        for (containerId, rows) in containers {
            for row in rows { absorb(row, container: containerId) }
        }
        for row in trash {
            let container = row.recipiente_numero.flatMap { byNumber[$0] }
            absorb(row, container: container)
        }
        return s
    }
}
