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

    private func name(_ service: ServiceID, _ collection: String) -> String { "mirror-\(service.rawValue)-\(collection)" }

    /// The saved items, or `[]` when there is no copy yet or the copy is damaged (it is then moved aside).
    public func load<T: Codable & Sendable>(_ type: [T].Type, service: ServiceID, collection: String) -> [T] {
        (try? store.read(Envelope<T>.self, name: name(service, collection)))?.items ?? []
    }

    public func save<T: Codable & Sendable>(_ items: [T], service: ServiceID, collection: String) throws {
        try store.write(Envelope(savedAt: Date(), items: items), name: name(service, collection))
    }

    public func savedAt(service: ServiceID, collection: String) -> Date? {
        (try? store.read(Stamp.self, name: name(service, collection)))?.savedAt
    }
}
