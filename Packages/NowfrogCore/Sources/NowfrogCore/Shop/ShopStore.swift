import Foundation

/// The Shop section's state: the server copy (MirrorStore), the phone's queued changes laid on top (SyncQueue),
/// local ids for things created offline, and the activity log (`Documents/Shop/activity.jsonl`).
public actor ShopStore: InventoryValuation {
    struct State: Codable {
        var nextLocalId: Int = -1
        /// Local id → server id, for items, listings and photos created here.
        var idMap: [Int: Int] = [:]
        var pulledAt: Date?
    }

    struct Meta: Codable, Sendable {
        var complete: Bool
        var cursor: String?
        var room: ShopRoomSize
    }

    public nonisolated let uploadsDirectory: URL
    public nonisolated let photoCacheDirectory: URL
    public nonisolated let activity: ActivityLog
    private let mirrors: MirrorStore
    private let stateStore: JSONFileStore
    private let queue: SyncQueue
    private let now: @Sendable () -> Date

    private var server = ShopSnapshot.empty
    private var view = ShopCatalog.empty
    private var state = State()
    private var loaded = false
    private var logged: Set<UUID>?
    private var listeners = Broadcaster<ShopCatalog>()
    private var pullChanges: ShopPullChanges?

    public init(mirrors: MirrorStore, stateStore: JSONFileStore, queue: SyncQueue, activityDirectory: URL,
                uploadsDirectory: URL, photoCacheDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.mirrors = mirrors
        self.stateStore = stateStore
        self.queue = queue
        self.activity = ActivityLog(directory: activityDirectory)
        self.uploadsDirectory = uploadsDirectory
        self.photoCacheDirectory = photoCacheDirectory
        self.now = now
    }

    // MARK: Reading

    /// Reads the saved copy (works offline) and lays the queued changes on it.
    public func load() async {
        guard !loaded else { return }
        loaded = true
        state = (try? stateStore.read(State.self, name: "shop-state")) ?? State()
        let meta = await mirrors.load([Meta].self, service: .frogshop, collection: "meta").first
        server = ShopSnapshot(
            containers: await mirrors.load([ShopContainer].self, service: .frogshop, collection: "containers"),
            items: await mirrors.load([ShopItem].self, service: .frogshop, collection: "items"),
            listings: await mirrors.load([ShopListing].self, service: .frogshop, collection: "listings"),
            links: await mirrors.load([ShopLink].self, service: .frogshop, collection: "links"),
            photos: await mirrors.load([ShopPhoto].self, service: .frogshop, collection: "photos"),
            room: meta?.room ?? .standard, complete: meta?.complete ?? false, cursor: meta?.cursor)
        await rebuild()
    }

    public func catalog() async -> ShopCatalog {
        await load()
        return view
    }

    /// The current catalog now and after every change.
    public func changes() async -> AsyncStream<ShopCatalog> {
        await load()
        return listeners.subscribe(initial: view)
    }

    /// The server copy without the phone's pending changes.
    public func serverSnapshot() async -> ShopSnapshot {
        await load()
        return server
    }

    public func lastPull() -> Date? { state.pulledAt }

    /// What the last download brought (nil after the first one, when everything is new), for the sync's result line.
    public func lastPullChanges() -> ShopPullChanges? { pullChanges }

    public func idMap() -> [Int: Int] { state.idMap }

    /// The server id of something created here, once the server has numbered it.
    public func serverId(for id: Int) -> Int { id < 0 ? (state.idMap[id] ?? id) : id }

    public func activityEvents() -> [ActivityEvent] {
        (try? activity.read().events) ?? []
    }

    // MARK: Changing (each change is queued, shown at once, and sent by the sync)

    /// Queues a change for the server and shows it immediately.
    public func perform(_ operation: ShopOperation) async throws {
        await load()
        try validate(operation)
        let payload = try JSONFileStore.makeEncoder().encode(operation)
        try await queue.enqueue(PendingChange(service: .frogshop, kind: operation.kind, payload: payload, createdAt: now()))
        await rebuild()
    }

    /// Adds a new item; returns its (local) id, usable at once for photos and the item screen.
    @discardableResult
    public func create(title: String, containerId: Int?, link: String?) async throws -> Int {
        await load()
        let cleanLink = link?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let id = allocateLocalId()
        let listingId = cleanLink == nil ? nil : allocateLocalId()
        try saveState()
        try await perform(.create(localId: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                  containerId: containerId, link: cleanLink, localListingId: listingId,
                                  ref: UUID().uuidString))
        return id
    }

    /// Keeps the JPEG in the uploads folder and queues its upload.
    public func addPhoto(itemId: Int, jpeg: Data) async throws {
        await load()
        guard !jpeg.isEmpty, jpeg.count <= 2_000_000 else { throw FrogShopError.invalid("The photo is empty or too large.") }
        guard view.item(itemId) != nil else { throw FrogShopError.invalid("That item no longer exists.") }
        try FileManager.default.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)
        let file = "\(UUID().uuidString).jpg"
        try jpeg.write(to: uploadsDirectory.appendingPathComponent(file), options: .atomic)
        let photoId = allocateLocalId()
        try saveState()
        do {
            try await perform(.photo(itemId: itemId, localPhotoId: photoId, file: file))
        } catch {
            try? FileManager.default.removeItem(at: uploadsDirectory.appendingPathComponent(file))
            throw error
        }
    }

    public func attachLink(itemId: Int, url: String) async throws {
        await load()
        let listingId = allocateLocalId()
        try saveState()
        try await perform(.attachLink(itemId: itemId, url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                      localListingId: listingId, ref: UUID().uuidString))
    }

    private func allocateLocalId() -> Int {
        let id = state.nextLocalId
        state.nextLocalId -= 1
        return id
    }

    private func validate(_ op: ShopOperation) throws {
        switch op {
        case .create(_, let title, _, let link, _, _):
            guard !title.isEmpty else { throw FrogShopError.invalid("Give the item a name.") }
            if let link { _ = try ShopLinkParser.parse(link) }
            if let link, let parsed = try? ShopLinkParser.parse(link), let other = linkedTitle(parsed) {
                throw FrogShopError.invalid("This link is already linked to “\(other)”.")
            }
        case .rename(_, let title):
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FrogShopError.invalid("Give the item a name.")
            }
        case .sold(let id, let amount, let listingId):
            if let amount, amount < 0 { throw FrogShopError.invalid("The amount can't be negative.") }
            if amount != nil, listingId == nil, view.listings(of: id).count > 1 {
                throw FrogShopError.invalid("Choose which listing sold.")
            }
        case .price(_, let price):
            if let price, price < 0 || price > 1_000_000 { throw FrogShopError.invalid("That price isn't valid.") }
        case .attachLink(_, let url, _, _):
            let parsed = try ShopLinkParser.parse(url)
            if let other = linkedTitle(parsed) { throw FrogShopError.invalid("This link is already linked to “\(other)”.") }
        default:
            break
        }
    }

    private func linkedTitle(_ parsed: ShopLinkParser.Parsed) -> String? {
        guard let l = view.snapshot.listings.values.first(where: {
            ($0.platform == parsed.platform && $0.externalId == parsed.externalId) || $0.url == parsed.url
        }) else { return nil }
        return l.title ?? view.items(sharing: l.id).first?.title ?? "another item"
    }

    // MARK: Sync side (called by ShopSyncAdapter)

    /// Records what the server answered for a change just sent, and shows its effect in the server copy so nothing
    /// flickers back before the next download.
    public func didPush(_ op: ShopOperation, newIds: [Int: Int]) async {
        await load()
        for (local, remote) in newIds { state.idMap[local] = remote }
        try? saveState()
        let stamp = ShopDate.string(now())
        switch op {
        case .photo(let itemId, let localId, let file):
            let source = uploadsDirectory.appendingPathComponent(file)
            if let remote = newIds[localId] {
                let item = serverId(for: itemId)
                let next = (server.photos.values.filter { $0.itemId == item }.compactMap(\.order).max() ?? -1) + 1
                if server.photos[remote] == nil {
                    server.photos[remote] = ShopPhoto(id: remote, itemId: item, order: next, updatedAt: stamp)
                }
                // The upload becomes the cached thumbnail: no need to download it again.
                try? FileManager.default.createDirectory(at: photoCacheDirectory, withIntermediateDirectories: true)
                let target = photoCacheDirectory.appendingPathComponent("\(remote).jpg")
                try? FileManager.default.removeItem(at: target)
                if (try? FileManager.default.moveItem(at: source, to: target)) == nil {
                    try? FileManager.default.removeItem(at: source)
                }
            } else {
                try? FileManager.default.removeItem(at: source)
            }
        default:
            op.renumbered(state.idMap).apply(to: &server, now: stamp)
        }
        await persistServer()
        await rebuild()
    }

    /// Removes photos in the uploads folder that no queued or set-aside change refers to any more.
    public func cleanUploads() async {
        let decoder = JSONFileStore.makeDecoder()
        let changes = await queue.pending(for: .frogshop) + (await queue.failed()).map(\.change).filter { $0.service == .frogshop }
        var keep = Set<String>()
        for change in changes {
            if case .photo(_, _, let file)? = try? decoder.decode(ShopOperation.self, from: change.payload) { keep.insert(file) }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: uploadsDirectory.path)) ?? []
        for name in names where name.hasSuffix(".jpg") && !keep.contains(name) {
            try? FileManager.default.removeItem(at: uploadsDirectory.appendingPathComponent(name))
        }
    }

    /// A fresh server copy: logs what happened (sold, added, price changes), saves it, and redraws.
    public func applyServer(_ snapshot: ShopSnapshot) async {
        await load()
        let previous = server.isEmpty ? nil : server
        pullChanges = ShopPullChanges.between(old: previous, new: snapshot)
        server = snapshot
        state.pulledAt = now()
        try? saveState()
        logActivity(old: previous, new: snapshot)
        await persistServer()
        await rebuild()
    }

    /// Lays one item's details over the server copy (opening an item while online).
    public func applyDetail(_ detail: FrogShopAPI.ItemDetail) async {
        await load()
        let before = server
        server = ShopMirrorMerge.apply(detail, to: server)
        logActivity(old: before, new: server)
        await persistServer()
        await rebuild()
    }

    /// The queued changes still waiting, decoded.
    public func pendingOperations() async -> [ShopOperation] {
        await queue.pending(for: .frogshop).compactMap { try? JSONFileStore.makeDecoder().decode(ShopOperation.self, from: $0.payload) }
    }

    /// Redraws after the queue changed elsewhere (a change retried or discarded from Settings).
    public func refresh() async {
        await load()
        await rebuild()
    }

    // MARK: Finance

    /// Owned stock at current asking prices (see `ShopStats.valuation`), including changes not yet sent.
    public func inventoryValue() async throws -> InventoryValue {
        await load()
        guard let asOf = state.pulledAt, !view.snapshot.isEmpty else { throw FrogShopError.notSynced }
        return ShopStats.valuation(view, asOf: asOf)
    }

    /// Every sale in the copy (changes not yet sent included), for Finance's "FrogShop sales go to" income link.
    public func salesFeed() async throws -> FrogShopSalesFeed {
        await load()
        guard state.pulledAt != nil, !view.snapshot.isEmpty else { throw FrogShopError.notSynced }
        return FrogShopSalesFeed.from(view.snapshot)
    }

    // MARK: Helpers

    private func rebuild() async {
        var s = server
        let stamp = ShopDate.string(now())
        for change in await queue.pending(for: .frogshop) {
            guard let op = try? JSONFileStore.makeDecoder().decode(ShopOperation.self, from: change.payload) else { continue }
            op.resolved(state.idMap).apply(to: &s, now: stamp)
        }
        view = ShopCatalog(s)
        listeners.send(view)
    }

    private func logActivity(old: ShopSnapshot?, new: ShopSnapshot) {
        if logged == nil {
            logged = Set(((try? activity.read().events) ?? []).map(\.id))
        }
        let fresh = ShopActivity.events(old: old, new: new).filter { !(logged?.contains($0.id) ?? false) }
        guard !fresh.isEmpty else { return }
        do {
            try activity.append(fresh.sorted { $0.at < $1.at })
            logged?.formUnion(fresh.map(\.id))
        } catch {
            // Not written: they are found again on the next download.
        }
    }

    private func persistServer() async {
        let s = server
        try? await mirrors.save(Array(s.containers.values).sorted { $0.id < $1.id }, service: .frogshop, collection: "containers")
        try? await mirrors.save(Array(s.items.values).sorted { $0.id < $1.id }, service: .frogshop, collection: "items")
        try? await mirrors.save(Array(s.listings.values).sorted { $0.id < $1.id }, service: .frogshop, collection: "listings")
        try? await mirrors.save(Array(s.links).sorted { $0.key < $1.key }, service: .frogshop, collection: "links")
        try? await mirrors.save(Array(s.photos.values).sorted { $0.id < $1.id }, service: .frogshop, collection: "photos")
        try? await mirrors.save([Meta(complete: s.complete, cursor: s.cursor, room: s.room)], service: .frogshop, collection: "meta")
    }

    private func saveState() throws {
        try stateStore.write(state, name: "shop-state")
    }
}

extension ShopOperation {
    /// Every local id replaced, including the ones this operation creates (for the server copy after a push).
    func renumbered(_ map: [Int: Int]) -> ShopOperation {
        func r(_ id: Int) -> Int { id < 0 ? (map[id] ?? id) : id }
        switch self {
        case .create(let l, let t, let c, let link, let ll, let ref):
            return .create(localId: r(l), title: t, containerId: c.map(r), link: link, localListingId: ll.map(r), ref: ref)
        case .attachLink(let i, let u, let ll, let ref):
            return .attachLink(itemId: r(i), url: u, localListingId: r(ll), ref: ref)
        case .photo(let i, let p, let f):
            return .photo(itemId: r(i), localPhotoId: r(p), file: f)
        default:
            return resolved(map)
        }
    }
}

// `String.nilIfEmpty` comes from the module-wide extension (RSSStore.swift).
