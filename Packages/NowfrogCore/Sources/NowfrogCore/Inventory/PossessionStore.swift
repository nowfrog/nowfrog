import Foundation

/// A photo ready to be saved with an item: the JPEG as taken and the cut-out PNG when there is one.
public struct PossessionPhotoData: Equatable, Sendable {
    public var original: Data
    public var cutout: Data?

    public init(original: Data, cutout: Data? = nil) {
        self.original = original
        self.cutout = cutout
    }
}

/// What the screens see.
public struct PossessionSnapshot: Equatable, Sendable {
    public var file: PossessionFile
    /// false while `inventory.json` exists but can't be read (locked phone): nothing may be written then.
    public var available: Bool

    public init(file: PossessionFile, available: Bool) {
        self.file = file
        self.available = available
    }

    public static let empty = PossessionSnapshot(file: PossessionFile(), available: true)
}

/// Reading a small JSON file without ever mistaking "can't read it now" for "there is nothing".
public enum PossessionJSONFile {
    public enum Read<T> {
        /// No file yet.
        case missing
        case loaded(T)
        /// The file is there but could not be read now (locked phone, data protection, I/O): nothing may overwrite it.
        case unavailable
        /// The file read but did not decode: moved aside (kept next to it as `*.unreadable-<time>.json`).
        case corrupt
    }

    public static func read<T: Decodable>(_ type: T.Type, from url: URL, fileManager: FileManager = .default,
                                          data reader: (URL) throws -> Data = { try Data(contentsOf: $0) }) -> Read<T> {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? reader(url) else { return .unavailable }
        if let v = try? JSONFileStore.makeDecoder().decode(T.self, from: data) { return .loaded(v) }
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        guard (try? fileManager.moveItem(at: url, to: aside)) != nil else { return .unavailable }
        return .corrupt
    }

    /// Readable once the phone was unlocked after a restart, so the background backup can still copy the files.
    static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: writeOptions)
    }
}

/// The Inventory: `Documents/Inventory/inventory.json` plus `Photos/`. The file is the truth; this actor reads it once
/// (again while it was unreadable), then writes every change back atomically.
public actor PossessionStore {
    public nonisolated let directory: URL
    public nonisolated var fileURL: URL { directory.appendingPathComponent("inventory.json") }
    public nonisolated var photosDirectory: URL { directory.appendingPathComponent("Photos", isDirectory: true) }

    private let now: @Sendable () -> Date
    private let reader: @Sendable (URL) throws -> Data
    private var file = PossessionFile()
    private var loaded = false
    private var available = true
    private var listeners = Broadcaster<PossessionSnapshot>()

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() },
                reader: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
        self.directory = directory
        self.now = now
        self.reader = reader
    }

    public nonisolated func photoURL(_ name: String) -> URL { photosDirectory.appendingPathComponent(name) }

    // MARK: Reading

    /// Reads the file. Unreadable now (locked): keeps what it had and refuses writes until a later load succeeds.
    @discardableResult
    public func load() -> PossessionSnapshot {
        switch PossessionJSONFile.read(PossessionFile.self, from: fileURL, data: reader) {
        case .missing, .corrupt:
            file = PossessionFile()
            available = true
        case .loaded(let f):
            file = f
            available = true
        case .unavailable:
            available = false
        }
        loaded = true
        let s = current
        listeners.send(s)
        return s
    }

    private func ensureLoaded() {
        if !loaded || !available { load() }
    }

    private var current: PossessionSnapshot { PossessionSnapshot(file: file, available: available) }

    public func snapshot() -> PossessionSnapshot {
        ensureLoaded()
        return current
    }

    public func changes() -> AsyncStream<PossessionSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: current)
    }

    // MARK: Writing

    /// Applies a change to the file and saves it; refused (nothing written) while the file can't be read.
    public func mutate<T: Sendable>(_ change: (inout PossessionFile) throws -> T) throws -> T {
        ensureLoaded()
        guard available else { throw PossessionError.unavailable }
        var copy = file
        let result = try change(&copy)
        copy.normalize()
        try save(copy)
        file = copy
        listeners.send(current)
        return result
    }

    private func save(_ f: PossessionFile) throws {
        try PossessionJSONFile.write(try JSONFileStore.makeEncoder().encode(f), to: fileURL)
    }

    // MARK: Places and categories (the pickers' "New Place…" / "New Category…")

    @discardableResult
    public func addPlace(_ name: String, parent: UUID? = nil) throws -> PossessionPlace {
        try mutate { f in try f.addPlace(name, parent: parent) }
    }

    @discardableResult
    public func addCategory(_ name: String, symbol: String? = nil) throws -> PossessionCategory {
        try mutate { f in try f.addCategory(name, symbol: symbol) }
    }

    // MARK: Items

    @discardableResult
    public func createItem(_ draft: PossessionDraft, photos: [PossessionPhotoData] = [], id: UUID = UUID()) throws -> PossessionItem {
        ensureLoaded()
        guard available else { throw PossessionError.unavailable }
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PossessionError.invalid("Give it a name.") }
        guard file.item(id) == nil else { throw PossessionError.invalid("That item already exists.") }
        let at = now()
        var item = PossessionItem(id: id, name: draft.name, createdAt: at)
        draft.apply(to: &item, now: at)
        item.photos = try writePhotos(photos, for: id)
        let made = item
        return try mutate { f in
            f.items.append(made)
            return made
        }
    }

    public func updateItem(_ id: UUID, _ draft: PossessionDraft) throws {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PossessionError.invalid("Give it a name.") }
        let at = now()
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            draft.apply(to: &f.items[i], now: at)
            f.items[i].updatedAt = at
        }
    }

    public func deleteItem(_ id: UUID) throws {
        let removed: PossessionItem = try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            return f.items.remove(at: i)
        }
        removeFiles(of: removed.photos)
    }

    public func addPhotos(_ id: UUID, _ photos: [PossessionPhotoData]) throws {
        ensureLoaded()
        guard available else { throw PossessionError.unavailable }
        guard file.item(id) != nil else { throw PossessionError.notFound }
        let written = try writePhotos(photos, for: id)
        let at = now()
        do {
            try mutate { f in
                guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
                f.items[i].photos += written
                f.items[i].updatedAt = at
            }
        } catch {
            removeFiles(of: written)
            throw error
        }
    }

    public func removePhoto(_ id: UUID, at index: Int) throws {
        let at = now()
        let removed: PossessionPhoto = try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }), f.items[i].photos.indices.contains(index) else {
                throw PossessionError.notFound
            }
            f.items[i].updatedAt = at
            return f.items[i].photos.remove(at: index)
        }
        removeFiles(of: [removed])
    }

    /// Removes the photos with these file names (as taken: `PossessionPhoto.original`) and deletes their files, the
    /// cut-outs too. A name the item no longer has throws `notFound` and nothing is removed.
    public func removePhotos(_ id: UUID, named originals: [String]) throws {
        guard !originals.isEmpty else { return }
        let at = now()
        let removed: [PossessionPhoto] = try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            let names = Set(originals)
            let gone = f.items[i].photos.filter { names.contains($0.original) }
            guard Set(gone.map(\.original)) == names else { throw PossessionError.notFound }
            f.items[i].photos.removeAll { names.contains($0.original) }
            f.items[i].updatedAt = at
            return gone
        }
        removeFiles(of: removed)
    }

    /// Puts a photo first (the one the grid shows).
    public func makeCover(_ id: UUID, photoAt index: Int) throws {
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }), f.items[i].photos.indices.contains(index) else {
                throw PossessionError.notFound
            }
            let p = f.items[i].photos.remove(at: index)
            f.items[i].photos.insert(p, at: 0)
        }
    }

    /// "Use This Value" after an eBay check: the median of the ticked listings becomes the current value, with its
    /// date and source. With a match (and `track` on) the Worker re-prices it every week from then on.
    public func acceptEbay(_ id: UUID, _ estimate: PossessionEbayEstimate, match: PossessionEbayMatch? = nil,
                           track: Bool = true) throws {
        let at = now()
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            f.items[i].currentValue = .accepted(estimate, at: at)
            if track, let match {
                let notify = f.items[i].ebayTracking?.notifyRises ?? true
                f.items[i].ebayTracking = PossessionEbayTracking(
                    match: match, notifyRises: notify, riseReference: estimate.median,
                    history: [PossessionValuePoint(at: at, value: estimate.median)], checkedAt: at)
            } else {
                f.items[i].ebayTracking = nil
            }
            f.items[i].updatedAt = at
        }
    }

    /// A value typed by hand (nil: back to the purchase price). Either way the weekly eBay re-pricing stops.
    public func setManualValue(_ id: UUID, _ amount: Decimal?, currency: String? = nil) throws {
        let at = now()
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            f.items[i].currentValue = amount.map {
                PossessionValue(amount: $0, currency: currency ?? f.items[i].currency, source: .manual, at: at)
            }
            f.items[i].ebayTracking = nil
            f.items[i].updatedAt = at
        }
    }

    /// "Track eBay Price" off: the value stays as it is, the Worker stops checking.
    public func stopTracking(_ id: UUID) throws {
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            f.items[i].ebayTracking = nil
        }
    }

    public func setNotifyRises(_ id: UUID, _ on: Bool) throws {
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }), f.items[i].ebayTracking != nil else { throw PossessionError.notFound }
            f.items[i].ebayTracking?.notifyRises = on
        }
    }

    public func setNotifyEbayRises(_ on: Bool) throws {
        try mutate { f in f.notifyEbayRises = on }
    }

    /// The Worker's weekly results; returns the big rises to notify. Nothing is written when nothing changed.
    public func applyWatchResults(_ results: [PossessionEbayWatchResult]) throws -> [PossessionRiseAlert] {
        ensureLoaded()
        guard available else { throw PossessionError.unavailable }
        var copy = file
        let alerts = copy.apply(results)
        guard copy != file else { return [] }
        return try mutate { f in
            f = copy
            return alerts
        }
    }

    public func setIncluded(_ id: UUID, _ included: Bool) throws {
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            f.items[i].includeInNetWorth = included
        }
    }

    public func setPlace(_ id: UUID, _ placeId: UUID?) throws {
        try mutate { f in
            guard let i = f.items.firstIndex(where: { $0.id == id }) else { throw PossessionError.notFound }
            if let placeId, f.place(placeId) == nil { throw PossessionError.notFound }
            f.items[i].placeId = placeId
        }
    }

    // MARK: Books

    public func setBookPlace(_ bookId: String, _ placeId: UUID?) throws {
        try mutate { f in
            if let placeId, f.place(placeId) == nil { throw PossessionError.notFound }
            f.bookPlaces[bookId] = placeId
        }
    }

    public func setBookIncluded(_ bookId: String, _ included: Bool) throws {
        try mutate { f in
            if included { f.excludedBooks.remove(bookId) } else { f.excludedBooks.insert(bookId) }
        }
    }

    /// A physical book's current value typed by hand (nil: back to its purchase price). Stored in the Inventory file,
    /// never in BookFrog.
    public func setBookValue(_ bookId: String, _ amount: Decimal?, currency: String = PossessionItem.defaultCurrency) throws {
        let at = now()
        try mutate { f in
            f.bookRecords[bookId, default: PossessionBookRecord()].currentValue = amount.map {
                PossessionValue(amount: $0, currency: PossessionDraft.clean(currency)?.uppercased() ?? PossessionItem.defaultCurrency,
                                source: .manual, at: at)
            }
        }
    }

    /// "Use This Value" in the eBay picker for a physical book: the median of the ticked listings becomes its value.
    /// Books are not re-priced weekly (the Worker's watch list holds objects only).
    public func acceptBookEbay(_ bookId: String, _ estimate: PossessionEbayEstimate) throws {
        let at = now()
        try mutate { f in
            f.bookRecords[bookId, default: PossessionBookRecord()].currentValue = .accepted(estimate, at: at)
        }
    }

    public func setWardrobeDepreciates(_ on: Bool) throws {
        try mutate { f in f.wardrobeDepreciates = on }
    }

    // MARK: Photo files

    private func writePhotos(_ photos: [PossessionPhotoData], for id: UUID) throws -> [PossessionPhoto] {
        var out: [PossessionPhoto] = []
        do {
            for p in photos {
                let stem = "\(id.uuidString)-\(UUID().uuidString.prefix(8).lowercased())"
                let original = stem + ".jpg"
                try PossessionJSONFile.write(p.original, to: photoURL(original))
                var cutout: String?
                if let c = p.cutout {
                    cutout = stem + "-cutout.png"
                    try PossessionJSONFile.write(c, to: photoURL(cutout!))
                }
                out.append(PossessionPhoto(original: original, cutout: cutout))
            }
        } catch {
            removeFiles(of: out)
            throw error
        }
        return out
    }

    private func removeFiles(of photos: [PossessionPhoto]) {
        let fm = FileManager.default
        for p in photos {
            try? fm.removeItem(at: photoURL(p.original))
            if let c = p.cutout { try? fm.removeItem(at: photoURL(c)) }
        }
    }
}
