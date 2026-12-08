import Foundation

/// Connects the SyncEngine to BookFrog: replays queued `BookChange`s on the bridge and refreshes the mirror.
public struct BookFrogAdapter: ServiceAdapter {
    public let service = ServiceID.bookfrog
    public let store: BookLibraryStore
    /// The client with the current address and token; nil while no address is set.
    private let api: @Sendable () async -> BookFrogAPI?

    public init(store: BookLibraryStore, api: @escaping @Sendable () async -> BookFrogAPI?) {
        self.store = store
        self.api = api
    }

    private func client() async throws -> BookFrogAPI {
        guard let c = await api() else { throw APIError.offline }
        return c
    }

    public func push(_ change: PendingChange) async throws {
        let c = try await client()
        let bookChange = try BookChange(change)
        if case .uploadCover(let bookId, let file) = bookChange {
            // Replaced or deleted since it was queued: nothing left to send.
            guard let data = await store.pendingCoverData(file: file) else { return }
            if let cover = try await c.push(bookChange, coverData: data) {
                await store.coverUploaded(bookId: bookId, file: file, cover: cover)
            }
            return
        }
        try await c.push(bookChange, coverData: nil)
    }

    public func pull() async throws {
        let c = try await client()
        let rev = await store.serverRev
        let answer = try await c.library(rev: rev)
        if let books = answer.books {
            await store.applyServer(books: books, lists: answer.lists ?? [], rev: answer.rev)
        } else {
            await store.refreshFromQueue()
        }
        // Events need the bridge; without it (old API) the library still syncs.
        guard answer.rev != nil else { return }
        let cursor = await store.eventsCursor
        if let fetched = try? await c.events(after: cursor) {
            await store.mergeServerEvents(fetched.events, cursor: fetched.next)
        }
    }
}
