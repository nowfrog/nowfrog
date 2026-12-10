import Foundation

extension ActivityKind {
    /// An item sold (value: the amount received, when known).
    public static let sold = ActivityKind(rawValue: "sold")
    /// An item thrown away (to the trash without a sale).
    public static let discarded = ActivityKind(rawValue: "discarded")
    /// A listing's asking price changed (value: the new price).
    public static let priceChanged = ActivityKind(rawValue: "priceChanged")
}

/// The Shop's activity log (`Documents/Shop/activity.jsonl`), derived from what the server says rather than from
/// taps, so it also records what happened on the PC or the web page, with the server's own times:
/// - created: every item with a creation date (the first download backfills the whole history),
/// - sold / discarded: an item entering the trash, at `cestinato_il`,
/// - priceChanged: a listing whose asking price differs from the previous copy.
/// Event ids are derived from what happened, so the same fact is never logged twice.
/// Items the PC's importers wrote in bulk (hundreds a minute, see `ActivityCounting`) are marked `.import`: their
/// `creato_il` is the import's time, not a day the user created them.
public enum ShopActivity {
    public static func events(old: ShopSnapshot?, new: ShopSnapshot) -> [ActivityEvent] {
        var out: [ActivityEvent] = []
        for item in new.items.values.sorted(by: { $0.id < $1.id }) where item.id > 0 && !item.isMerged {
            if let created = item.createdAt, let at = ShopDate.parse(created) {
                out.append(event("created:\(item.id)", .created, item: item, at: at, value: nil))
            }
            if let trashed = item.trashedAt, let at = ShopDate.parse(trashed) {
                if item.status == .sold {
                    out.append(event("sold:\(item.id):\(trashed)", .sold, item: item, at: at,
                                     value: saleAmount(item, in: new)))
                } else {
                    out.append(event("discarded:\(item.id):\(trashed)", .discarded, item: item, at: at, value: nil))
                }
            }
        }
        if let old {
            for listing in new.listings.values.sorted(by: { $0.id < $1.id }) where listing.id > 0 {
                guard let before = old.listings[listing.id], before.price != listing.price, let price = listing.price else { continue }
                let at = ShopDate.parse(listing.updatedAt) ?? Date()
                let title = listing.title ?? new.links.first { $0.listingId == listing.id }
                    .flatMap { new.items[$0.itemId]?.title } ?? "Listing \(listing.id)"
                let key = "price:\(listing.id):\(listing.updatedAt ?? ""):\(price)"
                out.append(ActivityEvent(id: eventId(key), section: .shop, kind: .priceChanged,
                                         itemId: "listing:\(listing.id)", title: title, at: at, value: price))
            }
        }
        return ActivityCounting.markingBursts(out)
    }

    /// What an item was sold for: its own amount (no listing), else the first linked listing's final price.
    public static func saleAmount(_ item: ShopItem, in s: ShopSnapshot) -> Decimal? {
        if let own = item.finalPrice { return own }
        let ids = s.links.filter { $0.itemId == item.id }.map(\.listingId).sorted()
        return ids.lazy.compactMap { s.listings[$0]?.finalPrice }.first
    }

    static func event(_ key: String, _ kind: ActivityKind, item: ShopItem, at: Date, value: Decimal?) -> ActivityEvent {
        ActivityEvent(id: eventId(key), section: .shop, kind: kind, itemId: String(item.id), title: item.title, at: at,
                      value: value)
    }

    /// A stable UUID for a fact ("sold:42:2026-10-01T…"), from its SHA-256.
    public static func eventId(_ key: String) -> UUID {
        var b = Array(SHA256.digest(Data("nowfrog.shop.\(key)".utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // version 5 style
        b[8] = (b[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
