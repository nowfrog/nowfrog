import Foundation

// MARK: - Wardrobe

/// A wardrobe photo prepared as New Item does it, and the colours guessed from it.
public struct WardrobePreparedPhoto: Equatable, Sendable {
    public var photo: WardrobePhoto
    public var colors: [String]

    public init(photo: WardrobePhoto, colors: [String]) {
        self.photo = photo
        self.colors = colors
    }
}

/// The New Item photo pipeline (the app: downscaled JPEG, the subject lifted by on-device Vision, colours guessed).
/// nil when the data is not an image it can read.
public protocol WardrobePhotoPreparing: Sendable {
    func prepare(_ data: Data) async -> WardrobePreparedPhoto?
}

/// The photo part of `wardrobe.item_create` and `wardrobe.item_photo`.
private struct WardrobePhotoArgs: Decodable {
    let itemId: UUID
    let photo: StagedFileRef?
    /// Show the photo cut out (default true); false keeps the cut-out file but shows the photo as sent, as New Item's switch.
    let removeBackground: Bool?
}

private struct WardrobeItemArgs: Decodable {
    let itemId: UUID
    let name: String?
    let category: WardrobeCategory?
    let subcategory: String?
    let colors: [String]?
    let seasons: [Season]?
    let brand: String?
    let size: String?
    let price: CommandAmount?
    let currency: String?
    let quantity: Int?
    let purchaseDay: EventDay?
    let store: String?
    let notes: String?
    let tags: [String]?
    let favorite: Bool?
    let archived: Bool?

    func apply(to d: inout WardrobeItemDraft) {
        if let v = name { d.name = v }
        if let v = category { d.category = v }
        if let v = subcategory { d.subcategory = v.commandText }
        if let v = colors { d.colors = v }
        if let v = seasons { d.seasons = Set(v) }
        if let v = brand { d.brand = v.commandText }
        if let v = size { d.size = v.commandText }
        if let v = price { d.price = v.value }
        if let v = currency { d.currency = v }
        if let v = quantity { d.quantity = v }
        if let v = purchaseDay { d.purchaseDate = v }
        if let v = store { d.store = v.commandText }
        if let v = notes { d.notes = v }
        if let v = tags { d.tags = v }
    }
}

private struct LookArgs: Decodable {
    let lookId: UUID
    let name: String?
    let itemIds: [UUID]?
    let seasons: [Season]?
    let notes: String?
    let tags: [String]?
    let favorite: Bool?
}

extension ClaudeCommandHandlers {
    static let retiredWardrobeKinds = ["wardrobe.laundry", "wardrobe.wear", "wardrobe.wear_delete"]
    static let retiredWardrobeNote = "Ignored: Wardrobe no longer tracks worn days or laundry."

    static func wardrobe(_ store: WardrobeStore, photos: (any WardrobePhotoPreparing)? = nil) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        /// Downloads the staged photo and runs it through New Item's pipeline; the staged file is deleted after.
        @Sendable func prepared(_ ref: StagedFileRef, _ ctx: ClaudeCommandContext) async throws -> WardrobePreparedPhoto {
            guard let photos else { throw ClaudeCommandError.failed("this nowfrog cannot prepare wardrobe photos") }
            return try await withStagedImage(ref, ctx) { data in
                guard let p = await photos.prepare(data) else { throw ClaudeCommandError.failed("the photo is not an image nowfrog can read") }
                return p
            }
        }
        /// Shows the photo as sent when asked, or when Vision found no subject to lift.
        @Sendable func cutoutNote(_ p: WardrobePreparedPhoto, removeBackground: Bool) -> String? {
            if removeBackground && p.photo.cutout == nil { return "no subject found: the photo is shown as sent" }
            return nil
        }

        @Sendable func item(_ id: UUID) async throws -> WardrobeItem {
            guard let i = await store.snapshot().item(id) else { throw ClaudeCommandError.missing("item") }
            return i
        }
        @Sendable func look(_ id: UUID) async throws -> WardrobeLook {
            guard let l = await store.snapshot().look(id) else { throw ClaudeCommandError.missing("look") }
            return l
        }

        h["wardrobe.item_create"] = { args, ctx in
            let a = try ctx.decode(WardrobeItemArgs.self, args)
            let p = try ctx.decode(WardrobePhotoArgs.self, args)
            // The name is optional now (items are shown by type); a name alone still gives the type it mentions.
            guard let category = a.category else { throw ClaudeCommandError.badArgument("missing \"category\"") }
            var d = WardrobeItemDraft()
            a.apply(to: &d)
            if d.subcategory == nil, let name = a.name { d.subcategory = WardrobeTypes.infer(from: name, in: category) }
            guard let ref = p.photo else {
                // No photo sent: the item shows its category until one is added.
                _ = try await store.createItem(d, photo: nil, id: a.itemId)
                return nil
            }
            // The item is added also when its photo cannot be: the note tells why.
            let photo: WardrobePreparedPhoto
            do {
                photo = try await prepared(ref, ctx)
            } catch {
                _ = try await store.createItem(d, photo: nil, id: a.itemId)
                return "added without its photo: \(ClaudeCommandApplier.reason(error))"
            }
            let removeBackground = p.removeBackground ?? true
            if d.colors.isEmpty { d.colors = photo.colors }
            let item = try await store.createItem(d, photo: photo.photo, id: a.itemId)
            if !removeBackground, item.cutoutPhoto != nil { try await store.setUsesCutout(item.id, false) }
            return cutoutNote(photo, removeBackground: removeBackground)
        }
        h["wardrobe.item_photo"] = { args, ctx in
            let p = try ctx.decode(WardrobePhotoArgs.self, args)
            guard let ref = p.photo else { throw ClaudeCommandError.badArgument("missing \"photo\"") }
            let old = try await item(p.itemId)
            let photo = try await prepared(ref, ctx)
            let removeBackground = p.removeBackground ?? true
            // Gone while the photo was prepared: nothing to set it on.
            _ = try await item(p.itemId)
            try await store.setPhoto(p.itemId, photo.photo)
            if !removeBackground, photo.photo.cutout != nil { try await store.setUsesCutout(p.itemId, false) }
            if old.colors.isEmpty, !photo.colors.isEmpty {
                var d = WardrobeItemDraft(try await item(p.itemId))
                d.colors = photo.colors
                try await store.updateItem(p.itemId, d)
            }
            return cutoutNote(photo, removeBackground: removeBackground)
        }
        h["wardrobe.item_update"] = { args, ctx in
            let a = try ctx.decode(WardrobeItemArgs.self, args)
            var d = WardrobeItemDraft(try await item(a.itemId))
            a.apply(to: &d)
            try await store.updateItem(a.itemId, d)
            if let v = a.favorite { try await store.setFavorite(a.itemId, v) }
            if let v = a.archived { try await store.setArchived(a.itemId, v) }
            return nil
        }
        h["wardrobe.item_delete"] = { args, ctx in
            let a = try ctx.decode(WardrobeItemArgs.self, args)
            _ = try await item(a.itemId)
            try await store.deleteItem(a.itemId)
            return nil
        }
        h["wardrobe.item_favorite"] = { args, ctx in
            let a = try ctx.decode(WardrobeItemArgs.self, args)
            guard let v = a.favorite else { throw ClaudeCommandError.badArgument("missing \"favorite\"") }
            _ = try await item(a.itemId)
            try await store.setFavorite(a.itemId, v)
            return nil
        }
        h["wardrobe.item_archive"] = { args, ctx in
            let a = try ctx.decode(WardrobeItemArgs.self, args)
            guard let v = a.archived else { throw ClaudeCommandError.badArgument("missing \"archived\"") }
            _ = try await item(a.itemId)
            try await store.setArchived(a.itemId, v)
            return nil
        }
        // Wears and laundry are no longer tracked. Commands queued before that (the Worker no longer offers them)
        // are acknowledged and do nothing, so an old queue drains without failures.
        for kind in Self.retiredWardrobeKinds {
            h[kind] = { _, _ in Self.retiredWardrobeNote }
        }
        h["wardrobe.look_create"] = { args, ctx in
            let a = try ctx.decode(LookArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            let snap = await store.snapshot()
            var seen = Set<UUID>()
            let items = (a.itemIds ?? []).filter { seen.insert($0).inserted }.compactMap { snap.item($0) }
            guard !items.isEmpty else { throw ClaudeCommandError.missing("items") }
            // Laid out as the look editor's "Arrange" does.
            var draft = WardrobeLookDraft(name: name, pieces: LookLayout.arrange(items))
            if let v = a.seasons { draft.seasons = Set(v) }
            if let v = a.notes { draft.notes = v }
            if let v = a.tags { draft.tags = v }
            _ = try await store.createLook(draft, id: a.lookId)
            return nil
        }
        h["wardrobe.look_favorite"] = { args, ctx in
            let a = try ctx.decode(LookArgs.self, args)
            guard let v = a.favorite else { throw ClaudeCommandError.badArgument("missing \"favorite\"") }
            _ = try await look(a.lookId)
            try await store.setLookFavorite(a.lookId, v)
            return nil
        }
        h["wardrobe.look_delete"] = { args, ctx in
            let a = try ctx.decode(LookArgs.self, args)
            _ = try await look(a.lookId)
            try await store.deleteLook(a.lookId)
            return nil
        }
        return h
    }
}

// MARK: - RSS

private struct RSSArgs: Decodable {
    let links: [String]?
    let link: String?
    let read: Bool?
    let starred: Bool?
    let feedUrl: String?
    let title: String?
    let folder: String?
    let name: String?
    let newName: String?
}

extension ClaudeCommandHandlers {
    /// The subscribed feed with this address (exact, else ignoring case, a trailing slash and a missing scheme).
    static func feed(_ subs: RSSSubscriptions, url raw: String) -> RSSFeed? {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let f = subs.feeds.first(where: { $0.url == url }) { return f }
        func key(_ s: String) -> String {
            var t = s.lowercased()
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        let keys = Set([key(url), RSSStore.normalize(url).map { key($0.absoluteString) }].compactMap { $0 })
        return subs.feeds.first { keys.contains(key($0.url)) }
    }

    static func rss(_ store: RSSStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func feed(_ url: String?) async throws -> RSSFeed {
            guard let url, let f = Self.feed(await store.subscriptions(), url: url) else { throw ClaudeCommandError.missing("feed") }
            return f
        }
        @Sendable func folder(_ name: String?) async throws -> String {
            guard let name, let f = existingFolder(name, in: await store.subscriptions().folders) else {
                throw ClaudeCommandError.missing("folder")
            }
            return f
        }

        h["rss.set_read"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            guard let links = a.links, let read = a.read else { throw ClaudeCommandError.badArgument("give links and read") }
            let ids = await store.articleIDs(links: links)
            guard !ids.isEmpty else { throw ClaudeCommandError.missing("article") }
            try await store.setRead(ids, read)
            return ids.count < Set(links).count ? "\(Set(links).count - ids.count) article(s) not found" : nil
        }
        h["rss.mark_all_read"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            if let url = a.feedUrl {
                try await store.markAllRead(.feed(try await feed(url).id))
            } else {
                try await store.markAllRead(.all)
            }
            return nil
        }
        h["rss.star"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            guard let link = a.link, let starred = a.starred else { throw ClaudeCommandError.badArgument("give link and starred") }
            guard let id = await store.articleIDs(links: [link]).first else { throw ClaudeCommandError.missing("article") }
            try await store.setStarred(id, starred)
            return nil
        }
        h["rss.unsubscribe"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            try await store.unsubscribe(try await feed(a.feedUrl).id)
            return nil
        }
        h["rss.feed_update"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            let f = try await feed(a.feedUrl)
            if let t = a.title { try await store.renameFeed(f.id, to: t) }
            if let raw = a.folder {
                // "": top level. A folder that does not exist yet is added.
                let existing = await store.subscriptions().folders
                let target = raw.commandText.map { existingFolder($0, in: existing) ?? $0 }
                try await store.moveFeed(f.id, to: target)
            }
            return nil
        }
        h["rss.folder_create"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            try await store.addFolder(name)
            return nil
        }
        h["rss.folder_rename"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            guard let new = a.newName else { throw ClaudeCommandError.badArgument("missing \"newName\"") }
            try await store.renameFolder(try await folder(a.name), to: new)
            return nil
        }
        h["rss.folder_delete"] = { args, ctx in
            let a = try ctx.decode(RSSArgs.self, args)
            // Its feeds move to the top level, as in the app.
            try await store.deleteFolder(try await folder(a.name))
            return nil
        }
        return h
    }
}
