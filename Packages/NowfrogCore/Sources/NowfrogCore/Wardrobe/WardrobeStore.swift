import Foundation

/// The Wardrobe: `Documents/Wardrobe/` with `Items/` (one JSON per item plus its photos), `Looks/` (one JSON per look
/// plus a preview PNG), `worn.json` (the days outfits were worn) and `activity.jsonl`. The files are the truth;
/// this actor reads them once, then writes each change back atomically.
public actor WardrobeStore {
    public static let wornFileName = "worn.json"

    public nonisolated let directory: URL
    public nonisolated let activity: ActivityLog
    public nonisolated var itemsDirectory: URL { directory.appendingPathComponent("Items", isDirectory: true) }
    public nonisolated var looksDirectory: URL { directory.appendingPathComponent("Looks", isDirectory: true) }
    private nonisolated var wornURL: URL { directory.appendingPathComponent(Self.wornFileName) }

    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var items: [UUID: WardrobeItem] = [:]
    private var itemFiles: [UUID: URL] = [:]
    private var looks: [UUID: WardrobeLook] = [:]
    private var lookFiles: [UUID: URL] = [:]
    private var wears: [WardrobeWear] = []
    private var loaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<WardrobeSnapshot>()

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    /// Where the item's shown photo is (nil without a photo).
    public nonisolated func photoURL(_ item: WardrobeItem) -> URL? {
        item.displayPhoto.map { itemsDirectory.appendingPathComponent($0) }
    }

    public nonisolated func originalPhotoURL(_ item: WardrobeItem) -> URL? {
        item.originalPhoto.map { itemsDirectory.appendingPathComponent($0) }
    }

    public nonisolated func previewURL(_ look: WardrobeLook) -> URL {
        looksDirectory.appendingPathComponent("\(look.id.uuidString).png")
    }

    /// Today in the store's calendar.
    public func today() -> EventDay { EventDay(now(), in: calendar) }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        let (foundItems, foundItemFiles) = Self.read(WardrobeItem.self, in: itemsDirectory, folder: "Items", skipped: &skipped) { $0.id }
        let (foundLooks, foundLookFiles) = Self.read(WardrobeLook.self, in: looksDirectory, folder: "Looks", skipped: &skipped) { $0.id }
        var foundWears: [WardrobeWear] = []
        if FileManager.default.fileExists(atPath: wornURL.path) {
            do {
                foundWears = try JSONFileStore.makeDecoder().decode([WardrobeWear].self, from: Data(contentsOf: wornURL))
            } catch {
                skipped.append(SkippedFile(name: Self.wornFileName, reason: SectionFiles.describe(error)))
            }
        }
        items = foundItems
        itemFiles = foundItemFiles
        looks = foundLooks
        lookFiles = foundLookFiles
        wears = foundWears
        loaded = true
        lastReport = LoadReport(loaded: foundItems.count + foundLooks.count, skipped: skipped)
        listeners.send(makeSnapshot())
        return lastReport
    }

    private static func read<T: Decodable>(_ type: T.Type, in dir: URL, folder: String, skipped: inout [SkippedFile],
                                           id: (T) -> UUID) -> ([UUID: T], [UUID: URL]) {
        var found: [UUID: T] = [:]
        var files: [UUID: URL] = [:]
        let decoder = JSONFileStore.makeDecoder()
        for url in SectionFiles.jsonFiles(in: dir) {
            let name = "\(folder)/\(url.lastPathComponent)"
            do {
                let value = try decoder.decode(T.self, from: Data(contentsOf: url))
                let key = id(value)
                if let other = files[key] {
                    skipped.append(SkippedFile(name: name, reason: "Same id as \(other.lastPathComponent)"))
                    continue
                }
                found[key] = value
                files[key] = url
            } catch {
                skipped.append(SkippedFile(name: name, reason: SectionFiles.describe(error)))
            }
        }
        return (found, files)
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    private func makeSnapshot() -> WardrobeSnapshot {
        let i = items.values.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
        let l = looks.values.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
        return WardrobeSnapshot(items: i, looks: l, wears: Self.sortedWears(wears))
    }

    private static func sortedWears(_ w: [WardrobeWear]) -> [WardrobeWear] {
        w.sorted { ($0.day, $0.at, $0.id.uuidString) > ($1.day, $1.at, $1.id.uuidString) }
    }

    public func snapshot() -> WardrobeSnapshot {
        ensureLoaded()
        return makeSnapshot()
    }

    /// The current state now and after every change.
    public func changes() -> AsyncStream<WardrobeSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: makeSnapshot())
    }

    // MARK: Items

    /// `id`: an item Claude created (its id comes from the Worker); refused when already in use.
    public func createItem(_ draft: WardrobeItemDraft, photo: WardrobePhoto?, id: UUID? = nil) throws -> WardrobeItem {
        ensureLoaded()
        if let id, items[id] != nil { throw LifeStoreError.invalid("That item already exists.") }
        var item = WardrobeItem(id: id ?? UUID(), name: "", category: draft.category, createdAt: now())
        try apply(draft, to: &item)
        if let photo { try writePhoto(photo, to: &item) }
        try save(item)
        return item
    }

    public func updateItem(_ id: UUID, _ draft: WardrobeItemDraft) throws {
        var item = try existingItem(id)
        try apply(draft, to: &item)
        item.updatedAt = now()
        try save(item)
    }

    @discardableResult
    public func setPhoto(_ id: UUID, _ photo: WardrobePhoto) throws -> WardrobeItem {
        var item = try existingItem(id)
        for name in [item.cutoutPhoto, item.originalPhoto].compactMap({ $0 }) {
            try SectionFiles.moveToTrash(itemsDirectory.appendingPathComponent(name), directory: itemsDirectory)
        }
        item.cutoutPhoto = nil
        item.originalPhoto = nil
        try writePhoto(photo, to: &item)
        item.usesCutout = true
        item.updatedAt = now()
        try save(item)
        return item
    }

    @discardableResult
    public func setUsesCutout(_ id: UUID, _ uses: Bool) throws -> WardrobeItem {
        var item = try existingItem(id)
        item.usesCutout = uses
        item.updatedAt = now()
        try save(item)
        return item
    }

    public func setFavorite(_ id: UUID, _ favorite: Bool) throws {
        var item = try existingItem(id)
        item.favorite = favorite
        try save(item)
    }

    public func setArchived(_ id: UUID, _ archived: Bool) throws {
        var item = try existingItem(id)
        item.archived = archived
        item.updatedAt = now()
        try save(item)
    }

    /// Moves the item's file and photos to `Items/.trash/` and takes it out of every look. Worn days keep it.
    public func deleteItem(_ id: UUID) throws {
        let item = try existingItem(id)
        let url = itemFiles[id] ?? itemsDirectory.appendingPathComponent("\(id.uuidString).json")
        try SectionFiles.moveToTrash(url, directory: itemsDirectory)
        for name in [item.cutoutPhoto, item.originalPhoto].compactMap({ $0 }) {
            try SectionFiles.moveToTrash(itemsDirectory.appendingPathComponent(name), directory: itemsDirectory)
        }
        items[id] = nil
        itemFiles[id] = nil
        for var look in looks.values where look.pieces.contains(where: { $0.itemId == id }) {
            look.pieces.removeAll { $0.itemId == id }
            look.updatedAt = now()
            try writeLook(look)
        }
        listeners.send(makeSnapshot())
    }

    // MARK: Laundry

    /// Clean resets the wears since the last wash.
    public func setLaundry(_ ids: [UUID], _ state: LaundryState) throws {
        ensureLoaded()
        for id in ids {
            guard var item = items[id] else { continue }
            item.laundry = state
            if state == .clean { item.wearsSinceWash = 0 }
            try writeItem(item)
        }
        listeners.send(makeSnapshot())
    }

    // MARK: Wearing

    /// Logs a look as worn on `day`.
    @discardableResult
    public func wear(look id: UUID, day: EventDay, note: String) throws -> WardrobeWear {
        ensureLoaded()
        guard let look = looks[id] else { throw LifeStoreError.notFound }
        let present = look.itemIds.filter { items[$0] != nil }
        return try wear(itemIds: present, lookId: id, day: day, note: note)
    }

    /// Logs items (or a look's items) as worn on `day`. Each item counts one wear towards its next wash.
    @discardableResult
    public func wear(itemIds: [UUID], lookId: UUID?, day: EventDay, note: String, id: UUID? = nil) throws -> WardrobeWear {
        ensureLoaded()
        if let id, wears.contains(where: { $0.id == id }) { throw LifeStoreError.invalid("That worn day is already logged.") }
        var unique: [UUID] = []
        for id in itemIds where !unique.contains(id) { unique.append(id) }
        guard !unique.isEmpty else { throw LifeStoreError.invalid("Pick at least one item.") }
        guard unique.allSatisfy({ items[$0] != nil }) else { throw LifeStoreError.notFound }
        let at = now()
        let wear = WardrobeWear(id: id ?? UUID(), day: day, lookId: lookId, itemIds: unique,
                                note: note.trimmingCharacters(in: .whitespacesAndNewlines), at: at)
        var next = wears
        next.append(wear)
        try writeWears(next)
        wears = next
        for id in unique {
            guard var item = items[id] else { continue }
            item.wearsSinceWash = item.wearsSinceWash.saturatingAdd(1)
            if item.laundry == .clean, item.wearsSinceWash >= item.wearsBeforeWash { item.laundry = .dirty }
            try writeItem(item)
        }
        listeners.send(makeSnapshot())
        try? activity.append(ActivityEvent(section: .wardrobe, kind: .wore, itemId: (lookId ?? unique[0]).uuidString,
                                           title: title(of: wear), at: at, value: Decimal(unique.count)))
        return wear
    }

    /// Removes a logged day; its items get the wear back towards their next wash.
    public func removeWear(_ id: UUID) throws {
        ensureLoaded()
        guard let wear = wears.first(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        let next = wears.filter { $0.id != id }
        try writeWears(next)
        wears = next
        for itemId in wear.itemIds {
            guard var item = items[itemId] else { continue }
            item.wearsSinceWash = max(0, item.wearsSinceWash - 1)
            try writeItem(item)
        }
        listeners.send(makeSnapshot())
        try? activity.append(ActivityEvent(section: .wardrobe, kind: .deleted, itemId: (wear.lookId ?? wear.itemIds.first ?? id).uuidString,
                                           title: title(of: wear), at: now(), value: Decimal(wear.itemIds.count)))
    }

    private func title(of wear: WardrobeWear) -> String {
        if let lookId = wear.lookId, let look = looks[lookId], !look.name.isEmpty { return look.name }
        return wear.itemIds.compactMap { items[$0]?.name }.joined(separator: ", ")
    }

    // MARK: Looks

    /// `id`: a look Claude created (its id comes from the Worker); refused when already in use.
    public func createLook(_ draft: WardrobeLookDraft, id: UUID? = nil) throws -> WardrobeLook {
        ensureLoaded()
        if let id, looks[id] != nil { throw LifeStoreError.invalid("That look already exists.") }
        var look = WardrobeLook(id: id ?? UUID(), name: "", pieces: [], createdAt: now())
        try apply(draft, to: &look)
        try save(look)
        return look
    }

    @discardableResult
    public func updateLook(_ id: UUID, _ draft: WardrobeLookDraft) throws -> WardrobeLook {
        ensureLoaded()
        guard var look = looks[id] else { throw LifeStoreError.notFound }
        try apply(draft, to: &look)
        look.updatedAt = now()
        try save(look)
        return look
    }

    public func setLookFavorite(_ id: UUID, _ favorite: Bool) throws {
        ensureLoaded()
        guard var look = looks[id] else { throw LifeStoreError.notFound }
        look.favorite = favorite
        try save(look)
    }

    /// The picture of the look shown in Files (rendered by the app).
    public func setLookPreview(_ id: UUID, _ png: Data) throws {
        ensureLoaded()
        guard let look = looks[id] else { throw LifeStoreError.notFound }
        try FileManager.default.createDirectory(at: looksDirectory, withIntermediateDirectories: true)
        try png.write(to: previewURL(look), options: .atomic)
    }

    /// Moves the look's file and preview to `Looks/.trash/`. Worn days keep pointing at it.
    public func deleteLook(_ id: UUID) throws {
        ensureLoaded()
        guard let look = looks[id] else { throw LifeStoreError.notFound }
        try SectionFiles.moveToTrash(lookFiles[id] ?? looksDirectory.appendingPathComponent("\(id.uuidString).json"),
                                     directory: looksDirectory)
        try SectionFiles.moveToTrash(previewURL(look), directory: looksDirectory)
        looks[id] = nil
        lookFiles[id] = nil
        listeners.send(makeSnapshot())
    }

    // MARK: Helpers

    private func existingItem(_ id: UUID) throws -> WardrobeItem {
        ensureLoaded()
        guard let item = items[id] else { throw LifeStoreError.notFound }
        return item
    }

    private func apply(_ d: WardrobeItemDraft, to item: inout WardrobeItem) throws {
        item.category = d.category
        item.subcategory = Self.clean(d.subcategory)
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.name = name.isEmpty ? (item.subcategory ?? d.category.title) : name
        var colors: [String] = []
        for c in d.colors.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !c.isEmpty && !colors.contains(c) {
            colors.append(c)
        }
        item.colors = colors
        item.seasons = d.seasons
        item.brand = Self.clean(d.brand)
        item.size = Self.clean(d.size)
        if let p = d.price, p < 0 { throw LifeStoreError.invalid("The price can't be negative.") }
        item.price = d.price
        let currency = d.currency.trimmingCharacters(in: .whitespaces).uppercased()
        item.currency = currency.isEmpty ? WardrobeItem.defaultCurrency : currency
        item.purchaseDate = d.purchaseDate
        item.store = Self.clean(d.store)
        item.notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        item.tags = Self.cleanTags(d.tags)
        item.wearsBeforeWash = max(1, d.wearsBeforeWash)
    }

    private func apply(_ d: WardrobeLookDraft, to look: inout WardrobeLook) throws {
        var pieces: [LookPiece] = []
        for p in d.pieces where items[p.itemId] != nil && !pieces.contains(where: { $0.itemId == p.itemId }) {
            pieces.append(p.clamped())
        }
        guard !pieces.isEmpty else { throw LifeStoreError.invalid("Add at least one item to the look.") }
        look.name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        look.pieces = pieces
        look.seasons = d.seasons
        look.notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        look.tags = Self.cleanTags(d.tags)
    }

    private func writePhoto(_ photo: WardrobePhoto, to item: inout WardrobeItem) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
        let original = "\(item.id.uuidString)-original.jpg"
        try photo.original.write(to: itemsDirectory.appendingPathComponent(original), options: .atomic)
        item.originalPhoto = original
        if let cutout = photo.cutout {
            let name = "\(item.id.uuidString).png"
            try cutout.write(to: itemsDirectory.appendingPathComponent(name), options: .atomic)
            item.cutoutPhoto = name
        }
    }

    private func writeItem(_ item: WardrobeItem) throws {
        let url = itemFiles[item.id] ?? itemsDirectory.appendingPathComponent("\(item.id.uuidString).json")
        try SectionFiles.write(item, to: url)
        items[item.id] = item
        itemFiles[item.id] = url
    }

    private func save(_ item: WardrobeItem) throws {
        try writeItem(item)
        listeners.send(makeSnapshot())
    }

    private func writeLook(_ look: WardrobeLook) throws {
        let url = lookFiles[look.id] ?? looksDirectory.appendingPathComponent("\(look.id.uuidString).json")
        try SectionFiles.write(look, to: url)
        looks[look.id] = look
        lookFiles[look.id] = url
    }

    private func save(_ look: WardrobeLook) throws {
        try writeLook(look)
        listeners.send(makeSnapshot())
    }

    private func writeWears(_ list: [WardrobeWear]) throws {
        // Oldest first in the file, so it reads like a diary.
        try SectionFiles.write(Array(Self.sortedWears(list).reversed()), to: wornURL)
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func cleanTags(_ tags: [String]) -> [String] {
        var out: [String] = []
        for t in tags {
            let tag = t.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines))
            if !tag.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { out.append(tag) }
        }
        return out
    }
}
