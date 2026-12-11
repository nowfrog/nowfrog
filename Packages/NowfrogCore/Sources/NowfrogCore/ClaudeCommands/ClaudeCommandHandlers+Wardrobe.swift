import Foundation

// MARK: - Wardrobe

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
    let purchaseDay: EventDay?
    let store: String?
    let notes: String?
    let tags: [String]?
    let wearsBeforeWash: Int?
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
        if let v = purchaseDay { d.purchaseDate = v }
        if let v = store { d.store = v.commandText }
        if let v = notes { d.notes = v }
        if let v = tags { d.tags = v }
        if let v = wearsBeforeWash { d.wearsBeforeWash = min(max(v, 1), 100) }
    }
}

private struct LaundryArgs: Decodable {
    let itemIds: [UUID]
    let state: LaundryState
}

private struct WearArgs: Decodable {
    let wearId: UUID
    let itemIds: [UUID]?
    let lookId: UUID?
    let day: EventDay?
    let note: String?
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
    static func wardrobe(_ store: WardrobeStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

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
            guard a.name != nil else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            guard a.category != nil else { throw ClaudeCommandError.badArgument("missing \"category\"") }
            var d = WardrobeItemDraft()
            a.apply(to: &d)
            // No photo: Claude cannot take one; the item shows its category until one is added on the phone.
            _ = try await store.createItem(d, photo: nil, id: a.itemId)
            return nil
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
        h["wardrobe.laundry"] = { args, ctx in
            let a = try ctx.decode(LaundryArgs.self, args)
            let snap = await store.snapshot()
            let found = a.itemIds.filter { snap.item($0) != nil }
            guard !found.isEmpty else { throw ClaudeCommandError.missing("items") }
            try await store.setLaundry(found, a.state)
            let missing = Set(a.itemIds).count - Set(found).count
            return missing > 0 ? "\(missing) item(s) not found" : nil
        }
        h["wardrobe.wear"] = { args, ctx in
            let a = try ctx.decode(WearArgs.self, args)
            let snap = await store.snapshot()
            guard !snap.wears.contains(where: { $0.id == a.wearId }) else {
                throw ClaudeCommandError.failed("That worn day is already logged.")
            }
            var ids = a.itemIds ?? []
            if let lookId = a.lookId {
                let l = try await look(lookId)
                if ids.isEmpty { ids = l.itemIds.filter { snap.item($0) != nil } }
            }
            guard !ids.isEmpty else { throw ClaudeCommandError.badArgument("give itemIds or a lookId") }
            for id in ids where snap.item(id) == nil { throw ClaudeCommandError.missing("item") }
            try await store.wear(itemIds: ids, lookId: a.lookId, day: a.day ?? ctx.today, note: a.note ?? "", id: a.wearId)
            return nil
        }
        h["wardrobe.wear_delete"] = { args, ctx in
            let a = try ctx.decode(WearArgs.self, args)
            guard await store.snapshot().wears.contains(where: { $0.id == a.wearId }) else {
                throw ClaudeCommandError.missing("worn day")
            }
            try await store.removeWear(a.wearId)
            return nil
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
