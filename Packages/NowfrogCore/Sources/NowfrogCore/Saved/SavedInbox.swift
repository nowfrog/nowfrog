import Foundation

/// Links Claude saved through the connector (`save_link`) wait in the nowfrog Worker (`saved/inbox.json`) until the
/// app takes them into Saved and acknowledges them.
public enum SavedInbox {
    public struct Link: Equatable, Sendable {
        public var url: URL
        public var title: String?
        public var tags: [String]
        public var note: String?
    }

    private struct Entry: Decodable {
        let url: String
        let title: String?
        let tags: [String]?
        let note: String?
    }

    private struct Answer: Decodable { let links: [Entry] }
    private struct Ack: Encodable { let urls: [String] }
    private struct Empty: Decodable {}

    /// Hands each valid link to `take`, then acknowledges every entry seen (a bad one too, so it does not come back).
    /// An older Worker without the inbox (404) is skipped; when `take` throws nothing is acknowledged.
    @discardableResult
    public static func drain(_ api: APIClient, take: (Link) async throws -> Void) async throws -> Int {
        let answer: Answer
        do {
            answer = try await api.get("saved/inbox")
        } catch APIError.rejected(let status, _) where status == 404 {
            return 0
        }
        guard !answer.links.isEmpty else { return 0 }
        var taken = 0
        for e in answer.links {
            guard let url = URL(string: e.url.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { continue }
            let title = e.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            try await take(Link(url: url, title: title?.isEmpty == false ? title : nil,
                                tags: (e.tags ?? []).flatMap(SavedQuery.parseTags), note: e.note))
            taken += 1
        }
        let _: Empty = try await api.send("POST", "saved/inbox/ack", body: Ack(urls: answer.links.map(\.url)))
        return taken
    }
}
