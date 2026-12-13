import SwiftUI
import NowfrogCore

/// The Wardrobe as the screens see it: a copy of the store's snapshot, refreshed on every change, plus the
/// usage numbers derived from the worn days. Files live in Documents/Wardrobe (Items, Looks, worn.json).
@MainActor @Observable
final class WardrobeModel {
    private(set) var snapshot = WardrobeSnapshot.empty
    private(set) var usage: [UUID: WardrobeUsage] = [:]
    var filter = WardrobeFilter()
    /// Bumped when a photo's file is replaced, so thumbnails load again.
    private(set) var photoVersion = 0
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    var toast: String?
    /// Photos being prepared (background removal) when adding several at once.
    private(set) var importing = 0

    @ObservationIgnored let store: WardrobeStore
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private var started = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    let calendar = Calendar.autoupdatingCurrent

    init(directory: URL, search: SearchIndex) {
        store = WardrobeStore(directory: directory, now: { Date() }, calendar: .autoupdatingCurrent)
        self.search = search
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let search = self.search
        Task { [weak self] in
            for await snap in await store.changes() {
                guard let self else { return }
                self.snapshot = snap
                self.usage = WardrobeStats.usage(snap.wears)
                Task.detached(priority: .utility) {
                    await search.replace(section: .wardrobe, items: WardrobeSearch.items(snap))
                }
            }
        }
    }

    // MARK: Reading

    var today: EventDay { EventDay(Date(), in: calendar) }

    var visibleItems: [WardrobeItem] { WardrobeStats.filter(snapshot.items, filter, usage: usage) }

    var activeItems: [WardrobeItem] { snapshot.items.filter { !$0.archived } }

    func item(_ id: UUID) -> WardrobeItem? { snapshot.item(id) }

    func look(_ id: UUID) -> WardrobeLook? { snapshot.look(id) }

    func photoURL(_ item: WardrobeItem) -> URL? { store.photoURL(item) }

    func wears(of item: WardrobeItem) -> [WardrobeWear] { snapshot.wears.filter { $0.itemIds.contains(item.id) } }

    func looks(with item: WardrobeItem) -> [WardrobeLook] { snapshot.looks.filter { $0.itemIds.contains(item.id) } }

    func wears(of look: WardrobeLook) -> [WardrobeWear] { snapshot.wears.filter { $0.lookId == look.id } }

    /// "Friday" for a look, or the items' names.
    func title(of wear: WardrobeWear) -> String {
        if let id = wear.lookId, let look = look(id) { return lookName(look) }
        let names = wear.itemIds.compactMap { item($0)?.name }
        return names.isEmpty ? "Removed items" : names.joined(separator: ", ")
    }

    func lookName(_ look: WardrobeLook) -> String {
        look.name.isEmpty ? "Look · \(look.pieces.count) items" : look.name
    }

    func summary() -> WardrobeSummary {
        WardrobeStats.summary(items: snapshot.items, wears: snapshot.wears, today: today)
    }

    func costPerWear(_ item: WardrobeItem) -> Decimal? { WardrobeStats.costPerWear(item, usage: usage) }

    // MARK: Items

    /// `usesCutout` false keeps the cut-out file but shows the photo as taken (it can be switched back later).
    func createItem(_ draft: WardrobeItemDraft, photo: WardrobePhoto?, usesCutout: Bool = true) async -> WardrobeItem? {
        do {
            var item = try await store.createItem(draft, photo: photo)
            if !usesCutout, item.cutoutPhoto != nil { item = try await store.setUsesCutout(item.id, false) }
            return item
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func updateItem(_ item: WardrobeItem, _ draft: WardrobeItemDraft, newPhoto: WardrobePhoto?, usesCutout: Bool) async -> Bool {
        do {
            try await store.updateItem(item.id, draft)
            if let newPhoto {
                try await store.setPhoto(item.id, newPhoto)
                if !usesCutout, newPhoto.cutout != nil { try await store.setUsesCutout(item.id, false) }
                WardrobeImageCache.shared.clear()
                photoVersion += 1
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Adds one item per photo: background removed, colours guessed, category left as Other to sort later.
    /// A shared photo as an item's new photo (the share sheet; the editor's "Choose" does the same through `updateItem`).
    func replacePhoto(_ id: UUID, with photo: WardrobePhoto) async throws {
        _ = try await store.setPhoto(id, photo)
        WardrobeImageCache.shared.clear()
        photoVersion += 1
    }

    func addFromPhotos(_ photos: [Data]) {
        guard !photos.isEmpty else { return }
        importing += photos.count
        let store = self.store
        Task { [weak self] in
            var added = 0
            for data in photos {
                if let prepared = await WardrobeImaging.prepare(data) {
                    var draft = WardrobeItemDraft()
                    draft.category = .other
                    draft.name = "New item"
                    draft.colors = prepared.colors
                    if (try? await store.createItem(draft, photo: prepared.photo)) != nil { added += 1 }
                }
                self?.importing -= 1
            }
            self?.show(added == 1 ? "1 item added · set its category" : "\(added) items added · set their categories")
        }
    }

    func setUsesCutout(_ item: WardrobeItem, _ uses: Bool) {
        let id = item.id
        run { _ = try await $0.setUsesCutout(id, uses) }
    }

    func toggleFavorite(_ item: WardrobeItem) {
        let id = item.id, value = !item.favorite
        run { try await $0.setFavorite(id, value) }
    }

    func setArchived(_ item: WardrobeItem, _ archived: Bool) {
        let id = item.id
        run { try await $0.setArchived(id, archived) }
    }

    func delete(_ item: WardrobeItem) {
        let id = item.id
        run { try await $0.deleteItem(id) }
    }

    func setLaundry(_ items: [WardrobeItem], _ state: LaundryState) {
        let ids = items.map(\.id)
        run { try await $0.setLaundry(ids, state) }
    }

    // MARK: Wearing

    func wear(_ items: [WardrobeItem], day: EventDay? = nil, note: String = "") {
        let ids = items.map(\.id), d = day ?? today
        run { _ = try await $0.wear(itemIds: ids, lookId: nil, day: d, note: note) }
        show(d == today ? "Worn today" : "Logged for \(Self.dayText(d, calendar))")
    }

    func wear(_ look: WardrobeLook, day: EventDay? = nil, note: String = "") {
        let id = look.id, d = day ?? today
        run { _ = try await $0.wear(look: id, day: d, note: note) }
        show(d == today ? "Worn today" : "Logged for \(Self.dayText(d, calendar))")
    }

    func removeWear(_ wear: WardrobeWear) {
        let id = wear.id
        run { try await $0.removeWear(id) }
    }

    // MARK: Looks

    @discardableResult
    func saveLook(_ draft: WardrobeLookDraft, editing: WardrobeLook?) async -> WardrobeLook? {
        do {
            let look: WardrobeLook
            if let editing {
                look = try await store.updateLook(editing.id, draft)
            } else {
                look = try await store.createLook(draft)
            }
            renderPreview(look)
            return look
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Writes `Looks/<id>.png` so the look reads in Files too.
    private func renderPreview(_ look: WardrobeLook) {
        var photos: [UUID: URL] = [:]
        for p in look.pieces {
            if let item = item(p.itemId), let url = photoURL(item) { photos[p.itemId] = url }
        }
        let pieces = look.pieces, id = look.id, store = self.store
        Task.detached(priority: .utility) {
            guard let png = await WardrobeImaging.renderLook(pieces, photos: photos) else { return }
            try? await store.setLookPreview(id, png)
        }
    }

    func toggleFavorite(_ look: WardrobeLook) {
        let id = look.id, value = !look.favorite
        run { try await $0.setLookFavorite(id, value) }
    }

    func delete(_ look: WardrobeLook) {
        let id = look.id
        run { try await $0.deleteLook(id) }
    }

    // MARK: Helpers

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    static func dayText(_ day: EventDay, _ calendar: Calendar) -> String {
        let date = day.start(in: calendar)
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    private func run(_ work: @escaping @Sendable (WardrobeStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }
}

extension WardrobeCategory {
    /// SF Symbol for the category.
    var symbol: String {
        switch self {
        case .tops: return "tshirt"
        case .bottoms: return "figure.walk"
        case .dresses: return "figure.stand.dress"
        case .outerwear: return "hanger"
        case .shoes: return "shoeprints.fill"
        case .bags: return "handbag"
        case .accessories: return "eyeglasses"
        case .activewear: return "figure.run"
        case .sleepwear: return "moon.zzz"
        case .swimwear: return "water.waves"
        case .underwear: return "heart"
        default: return "tag"
        }
    }
}

extension WardrobeColor {
    var swatch: Color { Color(lifeHex: hex) }
}
