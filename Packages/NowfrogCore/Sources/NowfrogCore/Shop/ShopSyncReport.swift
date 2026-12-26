import Foundation

/// What one download changed that the person cares about: items that became sold (they are now in the Trash, the
/// place FrogShop puts sales) and listings that stopped selling.
public struct ShopPullChanges: Equatable, Sendable {
    /// Items sold on the server since the last copy (by the Surface, its eBay import, the web page or the connector).
    /// Sales made on this phone are already in the copy when it downloads, so they are not counted again.
    public var newlySold: Int
    /// Listings that were selling and no longer are, other than those of the newly sold items.
    public var listingsEnded: Int

    public init(newlySold: Int = 0, listingsEnded: Int = 0) {
        self.newlySold = newlySold
        self.listingsEnded = listingsEnded
    }

    /// Nil for a first download (no copy before: everything would look new).
    public static func between(old: ShopSnapshot?, new: ShopSnapshot) -> ShopPullChanges? {
        guard let old, !old.isEmpty else { return nil }
        var sold = Set<Int>()
        for item in new.items.values where item.isSold && !item.isMerged && !(old.items[item.id]?.isSold ?? false) {
            sold.insert(item.id)
        }
        let before = ShopCatalog(old), after = ShopCatalog(new)
        var ended = 0
        for listing in new.listings.values {
            guard let was = old.listings[listing.id], before.isOpen(was), !after.isOpen(listing) else { continue }
            if after.items(sharing: listing.id).contains(where: { sold.contains($0.id) }) { continue }
            ended += 1
        }
        return ShopPullChanges(newlySold: sold.count, listingsEnded: ended)
    }
}

public enum ShopSyncReport {
    /// The bar's last line: "Synced · 3 sold moved to the Trash · 2 changes sent", or the error. Nil when there is
    /// nothing to say (a sync was already running, or this one was interrupted).
    public static func result(_ outcome: SyncEngine.Outcome, changes: ShopPullChanges?) -> TaskProgress? {
        switch outcome {
        case .skipped, .cancelled:
            return nil
        case .failed(let message):
            return .failed(message)
        case .synced(let sent, let setAside):
            var parts: [String] = []
            if let changes {
                if changes.newlySold > 0 { parts.append("\(changes.newlySold) sold moved to the Trash") }
                if changes.listingsEnded > 0 {
                    parts.append(changes.listingsEnded == 1 ? "1 listing ended" : "\(changes.listingsEnded) listings ended")
                }
            }
            if sent > 0 { parts.append(sent == 1 ? "1 change sent" : "\(sent) changes sent") }
            if setAside > 0 { parts.append("\(setAside) set aside (see Settings › Connections)") }
            return .finished((["Synced"] + (parts.isEmpty ? ["up to date"] : parts)).joined(separator: " · "))
        }
    }
}
