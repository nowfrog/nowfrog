import Foundation

/// FrogShop's bridge between the sync queue and the Worker: sends queued changes in order, then refreshes the copy
/// from `/api/specchio` (or, on a server without it, from the old per-container routes).
public struct ShopSyncAdapter: ServiceAdapter {
    public let service: ServiceID = .frogshop
    public let store: ShopStore
    /// The API with the current session; nil when not logged in.
    private let client: @Sendable () async -> FrogShopAPI?

    public init(store: ShopStore, client: @escaping @Sendable () async -> FrogShopAPI?) {
        self.store = store
        self.client = client
    }

    private func api() async throws -> FrogShopAPI {
        guard let api = await client() else { throw APIError.unauthorized }
        return api
    }

    public func push(_ change: PendingChange) async throws {
        let op = try JSONFileStore.makeDecoder().decode(ShopOperation.self, from: change.payload)
        let api = try await api()
        let resolved = op.resolved(await store.idMap())
        do {
            try await send(resolved, api: api)
        } catch FrogShopError.needsServerUpdate {
            // Set aside (Settings › Connections can retry it once the server is updated).
            throw APIError.rejected(status: 404, message: FrogShopError.needsServerUpdate.errorDescription ?? "")
        }
    }

    private func send(_ op: ShopOperation, api: FrogShopAPI) async throws {
        // An id still local means the item it belongs to was never created on the server.
        let created: Set<Int>
        switch op {
        case .create(let l, _, _, _, let ll, _): created = Set([l] + [ll].compactMap { $0 })
        case .photo(_, let p, _): created = [p]
        case .attachLink(_, _, let ll, _): created = [ll]
        default: created = []
        }
        if op.mentionedIds.contains(where: { $0 < 0 && !created.contains($0) }) {
            throw APIError.rejected(status: 0, message: "Its new item was never created on the server.")
        }

        switch op {
        case .create(let localId, let title, let containerId, let link, let localListingId, let ref):
            let answer = try await api.create(title: title, container: containerId, link: link, ref: ref)
            var ids = [localId: answer.oggetto_id]
            if let ll = localListingId, let remote = answer.annuncio_id { ids[ll] = remote }
            await store.didPush(op, newIds: ids)
            if let detail = try? await api.item(answer.oggetto_id) { await store.applyDetail(detail) }
        case .move(let id, let container):
            try await api.move(id, to: container)
            await store.didPush(op, newIds: [:])
        case .rename(let id, let title):
            try await api.rename(id, title: title)
            await store.didPush(op, newIds: [:])
        case .setNote(let id, let note):
            try await api.setNote(id, note: note)
            await store.didPush(op, newIds: [:])
        case .sold(let id, let amount, let listing):
            try await api.markSold(id, amount: amount, listing: listing)
            await store.didPush(op, newIds: [:])
        case .discard(let id):
            try await api.discard(id)
            await store.didPush(op, newIds: [:])
        case .restore(let id):
            try await api.restore(id)
            await store.didPush(op, newIds: [:])
        case .delete(let id):
            do {
                try await api.delete(id)
            } catch APIError.rejected(404, _) {
                // Already gone: that is what was asked.
            }
            await store.didPush(op, newIds: [:])
        case .photo(let itemId, let localId, let file):
            let url = store.uploadsDirectory.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url) else {
                throw APIError.rejected(status: 0, message: "The photo file is missing.")
            }
            let remote = try await api.uploadPhoto(itemId, jpeg: data)
            await store.didPush(op, newIds: [localId: remote])
        case .price(let id, let price):
            try await api.setPrice(id, price: price)
            await store.didPush(op, newIds: [:])
        case .attachLink(let itemId, let url, let localListingId, let ref):
            let remote = try await api.attachLink(itemId, url: url, ref: ref)
            await store.didPush(op, newIds: [localListingId: remote])
            if let detail = try? await api.item(itemId) { await store.applyDetail(detail) }
        }
    }

    public func pull() async throws {
        try await pull(progress: nil)
    }

    /// The mirror is one answer (no count to show while it downloads); the old routes go container by container.
    public func pull(progress: ProgressHandler?) async throws {
        let api = try await api()
        let base = await store.serverSnapshot()
        let fresh: ShopSnapshot
        do {
            await progress?(.running("Downloading the inventory"))
            let answer = try await api.mirror(since: base.complete ? ShopMirrorMerge.since(base.cursor) : nil)
            fresh = ShopMirrorMerge.apply(answer, to: base)
        } catch FrogShopError.needsServerUpdate {
            fresh = try await legacySnapshot(api: api, base: base, progress: progress)
        }
        await progress?(.running("Saving the offline copy"))
        await store.applyServer(fresh)
    }

    /// The whole copy from the old routes: room, each container's list, the trash.
    private func legacySnapshot(api: FrogShopAPI, base: ShopSnapshot, progress: ProgressHandler?) async throws -> ShopSnapshot {
        await progress?(.running("Reading the room"))
        let room = try await api.room()
        var lists: [Int: [FrogShopAPI.ListRow]] = [:]
        let total = room.recipienti.count
        await progress?(.running("Reading containers", done: 0, total: total))
        try await withThrowingTaskGroup(of: (Int, [FrogShopAPI.ListRow]).self) { group in
            var pending = room.recipienti.map(\.id)[...]
            // A few at a time: the Worker is on the free plan.
            for _ in 0..<4 {
                guard let id = pending.popFirst() else { break }
                group.addTask { (id, try await api.container(id)) }
            }
            while let (id, rows) = try await group.next() {
                lists[id] = rows
                await progress?(.running("Reading containers", done: lists.count, total: total))
                if let next = pending.popFirst() { group.addTask { (next, try await api.container(next)) } }
            }
        }
        await progress?(.running("Reading the trash"))
        let trash = try await api.trash()
        return ShopMirrorMerge.legacy(room: room, containers: lists, trash: trash, base: base)
    }

    /// Fetches one item's details (prices, links, photos) into the copy; used when an item screen opens online.
    public func refreshItem(_ id: Int) async throws {
        let api = try await api()
        let remote = await store.serverId(for: id)
        guard remote > 0 else { return }
        await store.applyDetail(try await api.item(remote))
    }
}
