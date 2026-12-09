import Foundation

/// Offline copies of what each service holds, one file per collection: `mirror-<service>-<collection>.json`.
public actor MirrorStore {
    private struct Envelope<T: Codable>: Codable {
        var savedAt: Date
        var items: [T]
    }

    private struct Stamp: Codable { var savedAt: Date }

    private let store: JSONFileStore

    public init(store: JSONFileStore) {
        self.store = store
    }

    private nonisolated func name(_ service: ServiceID, _ collection: String) -> String { "mirror-\(service.rawValue)-\(collection)" }

    // Reads are nonisolated: each one decodes its own file, so a section reading a big mirror (TV Shows: the whole
    // library and hundreds of episode lists at start-up) no longer makes every other section wait its turn.
    // Writes stay on the actor, so two saves of one collection land in the order they were made.

    /// The saved items, or `[]` when there is no copy yet or the copy is damaged (it is then moved aside).
    public nonisolated func load<T: Codable & Sendable>(_ type: [T].Type, service: ServiceID, collection: String) async -> [T] {
        (try? store.read(Envelope<T>.self, name: name(service, collection)))?.items ?? []
    }

    /// The saved items and when they were saved, from one read; nil when there is no readable copy.
    public nonisolated func loadDated<T: Codable & Sendable>(_ type: [T].Type, service: ServiceID,
                                                             collection: String) async -> (items: [T], savedAt: Date)? {
        guard let envelope = try? store.read(Envelope<T>.self, name: name(service, collection)) else { return nil }
        return (envelope.items, envelope.savedAt)
    }

    public func save<T: Codable & Sendable>(_ items: [T], service: ServiceID, collection: String) throws {
        try store.write(Envelope(savedAt: Date(), items: items), name: name(service, collection))
    }

    public nonisolated func savedAt(service: ServiceID, collection: String) async -> Date? {
        (try? store.read(Stamp.self, name: name(service, collection)))?.savedAt
    }
}
