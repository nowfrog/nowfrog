import Foundation

// MARK: - Inventory

/// The New Object photo pipeline (the app: downscaled JPEG, the subject lifted by on-device Vision as a PNG cut-out).
/// nil when the data is not an image it can read.
public protocol PossessionPhotoPreparing: Sendable {
    func prepare(_ data: Data) async -> PossessionPhotoData?
}

/// `inventory.item_create` / `item_update` / `item_photo` / `item_delete`. Prices are per piece, as in the editor.
private struct InventoryItemArgs: Decodable {
    let itemId: UUID
    let name: String?
    let brand: String?
    let model: String?
    /// A category id or name (Tech, Furniture…); an unknown one fails with the list.
    let category: String?
    /// A place id, its path ("Home › Bedroom") or its name; "" leaves the object with no place; a name or path that
    /// does not exist yet is added as Places' "New Place…" does.
    let place: String?
    let purchasePrice: CommandAmount?
    let currency: String?
    let quantity: Int?
    let purchaseDay: EventDay?
    let barcode: String?
    let notes: String?
    let photo: StagedFileRef?

    var changesFields: Bool {
        name != nil || brand != nil || model != nil || category != nil || place != nil || purchasePrice != nil
            || currency != nil || quantity != nil || purchaseDay != nil || barcode != nil || notes != nil
    }

    func apply(to d: inout PossessionDraft, category: String?, place: UUID??) throws {
        if let v = name {
            guard let n = v.commandText else { throw ClaudeCommandError.badArgument("the name can't be empty") }
            d.name = n
        }
        if let v = brand { d.brand = v.commandText }
        if let v = model { d.model = v.commandText }
        if let category { d.category = category }
        if let place { d.placeId = place }
        if let v = purchasePrice {
            guard v.value >= 0 else { throw ClaudeCommandError.badArgument("the price can't be negative") }
            d.purchasePrice = v.value
        }
        if let v = currency { d.currency = v }
        if let v = quantity {
            guard PossessionItem.quantityRange.contains(v) else { throw ClaudeCommandError.badArgument("quantity is 1 to 99") }
            d.quantity = v
        }
        if let v = purchaseDay { d.purchaseDate = v }
        if let v = barcode { d.barcode = v.commandText }
        if let v = notes { d.notes = v }
    }
}

/// `inventory.item_photo_remove`: the photo's file name as taken (`PossessionPhoto.original`).
private struct InventoryPhotoRemoveArgs: Decodable {
    let itemId: UUID
    let photoName: String
}

extension ClaudeCommandHandlers {
    static func inventory(_ store: PossessionStore, photos: (any PossessionPhotoPreparing)? = nil) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        /// Downloads the staged photo and runs it through New Object's pipeline; the staged file is deleted after.
        @Sendable func prepared(_ ref: StagedFileRef, _ ctx: ClaudeCommandContext) async throws -> PossessionPhotoData {
            guard let photos else { throw ClaudeCommandError.failed("this nowfrog cannot prepare inventory photos") }
            return try await withStagedImage(ref, ctx) { data in
                guard let p = await photos.prepare(data) else { throw ClaudeCommandError.failed("the photo is not an image nowfrog can read") }
                return p
            }
        }
        @Sendable func item(_ id: UUID) async throws -> PossessionItem {
            guard let i = await store.snapshot().file.item(id) else { throw ClaudeCommandError.missing("object") }
            return i
        }
        /// The args' category and place as the draft holds them (a new place is added first).
        @Sendable func resolved(_ a: InventoryItemArgs) async throws -> (category: String?, place: UUID??) {
            let file = await store.snapshot().file
            let category = try a.category.map { try Self.possessionCategory($0, in: file) }
            guard let raw = a.place else { return (category, nil) }
            guard let ref = raw.commandText else { return (category, .some(nil)) }
            let id = try await store.mutate { f in try Self.possessionPlace(ref, in: &f) }
            return (category, .some(id))
        }

        h["inventory.item_create"] = { args, ctx in
            let a = try ctx.decode(InventoryItemArgs.self, args)
            guard a.name?.commandText != nil else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            guard await store.snapshot().file.item(a.itemId) == nil else { return "already added" }
            var d = PossessionDraft()
            let (category, place) = try await resolved(a)
            try a.apply(to: &d, category: category, place: place)
            guard let ref = a.photo else {
                _ = try await store.createItem(d, id: a.itemId)
                return nil
            }
            // The object is added also when its photo cannot be: the note tells why.
            let photo: PossessionPhotoData
            do {
                photo = try await prepared(ref, ctx)
            } catch {
                _ = try await store.createItem(d, id: a.itemId)
                return "added without its photo: \(ClaudeCommandApplier.reason(error))"
            }
            _ = try await store.createItem(d, photos: [photo], id: a.itemId)
            return photo.cutout == nil ? "no subject found: the photo is shown as sent" : nil
        }
        h["inventory.item_update"] = { args, ctx in
            let a = try ctx.decode(InventoryItemArgs.self, args)
            guard a.changesFields else { throw ClaudeCommandError.badArgument("nothing to change") }
            var d = PossessionDraft(try await item(a.itemId))
            let (category, place) = try await resolved(a)
            try a.apply(to: &d, category: category, place: place)
            try await store.updateItem(a.itemId, d)
            return nil
        }
        h["inventory.item_photo"] = { args, ctx in
            let a = try ctx.decode(InventoryItemArgs.self, args)
            guard let ref = a.photo else { throw ClaudeCommandError.badArgument("missing \"photo\"") }
            _ = try await item(a.itemId)
            let photo = try await prepared(ref, ctx)
            // Added after the ones already there (the first stays the cover), as the editor does.
            do {
                try await store.addPhotos(a.itemId, [photo])
            } catch PossessionError.notFound {
                throw ClaudeCommandError.missing("object")
            }
            return photo.cutout == nil ? "no subject found: the photo is shown as sent" : nil
        }
        h["inventory.item_photo_remove"] = { args, ctx in
            let a = try ctx.decode(InventoryPhotoRemoveArgs.self, args)
            let it = try await item(a.itemId)
            // By the file name the Worker read in the backup, so a photo moved or added since is never the one removed.
            guard let name = a.photoName.commandText, it.photos.contains(where: { $0.original == name }) else {
                throw ClaudeCommandError.missing("photo")
            }
            try await store.removePhotos(a.itemId, named: [name])
            return nil
        }
        h["inventory.item_delete"] = { args, ctx in
            let a = try ctx.decode(InventoryItemArgs.self, args)
            _ = try await item(a.itemId)
            try await store.deleteItem(a.itemId)
            return nil
        }
        return h
    }

    static func possessionFold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// A category by id or name (any case or accents); unknown ones fail with the list.
    static func possessionCategory(_ ref: String, in file: PossessionFile) throws -> String {
        let key = possessionFold(ref)
        if let c = file.categories.first(where: { possessionFold($0.id) == key || possessionFold($0.name) == key }) { return c.id }
        throw ClaudeCommandError.failed("no category \"\(ref)\" (there are \(file.categories.map(\.name).joined(separator: ", ")))")
    }

    /// The components of a place path: "Home › Bedroom", "Home > Bedroom" and "Home / Bedroom" alike.
    static func possessionPathParts(_ ref: String) -> [String] {
        ref.split(whereSeparator: { $0 == "›" || $0 == ">" || $0 == "/" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// A place by id, by its full path, or by its name when only one place has it; otherwise the path is added from
    /// the top level, reusing the places it already names ("Home › Attic" adds Attic inside Home).
    static func possessionPlace(_ ref: String, in file: inout PossessionFile) throws -> UUID {
        if let id = UUID(uuidString: ref) {
            guard file.place(id) != nil else { throw ClaudeCommandError.missing("place") }
            return id
        }
        let parts = possessionPathParts(ref)
        guard !parts.isEmpty else { throw ClaudeCommandError.badArgument("the place has no name") }
        let wanted = parts.map(possessionFold)
        let byPath = file.places.filter { file.chain(of: $0.id).map { possessionFold($0.name) } == wanted }
        if byPath.count == 1 { return byPath[0].id }
        if parts.count == 1 {
            let byName = file.places.filter { possessionFold($0.name) == wanted[0] }
            if byName.count == 1 { return byName[0].id }
            if byName.count > 1 {
                let paths = byName.map { file.path(of: $0.id) }.sorted()
                throw ClaudeCommandError.failed("several places are called \"\(ref)\": \(paths.joined(separator: "; ")); give the path")
            }
        } else if byPath.count > 1 {
            throw ClaudeCommandError.failed("several places have the path \"\(ref)\"")
        }
        var parent: UUID?
        for name in parts {
            if let p = file.children(of: parent).first(where: { possessionFold($0.name) == possessionFold(name) }) {
                parent = p.id
            } else {
                parent = try file.addPlace(name, parent: parent).id
            }
        }
        guard let id = parent else { throw ClaudeCommandError.badArgument("the place has no name") }
        return id
    }
}
