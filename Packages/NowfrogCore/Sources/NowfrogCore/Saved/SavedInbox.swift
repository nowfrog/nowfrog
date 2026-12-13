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

    /// A file Claude sent (`saved_add_file`): its bytes wait in the Worker (`saved/files/<id>`) until taken.
    public struct File: Equatable, Sendable {
        public var id: String
        public var filename: String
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

    private struct FileEntry: Decodable {
        let id: String
        let filename: String?
        let title: String?
        let tags: [String]?
        let note: String?
    }

    /// `files`: absent on an older Worker.
    private struct Answer: Decodable {
        let links: [Entry]
        let files: [FileEntry]?
    }
    private struct Ack: Encodable {
        let urls: [String]
        let files: [String]?
    }
    private struct Empty: Decodable {}

    /// Hands each valid link to `take` and each file (with its bytes) to `takeFile`, then acknowledges every entry seen
    /// (a bad or vanished one too, so it does not come back). An older Worker without the inbox (404) is skipped; when
    /// `take` or `takeFile` throws nothing is acknowledged. Without `takeFile` files are left waiting.
    @discardableResult
    public static func drain(_ api: APIClient, take: (Link) async throws -> Void,
                             takeFile: ((File, Data) async throws -> Void)? = nil) async throws -> Int {
        let answer: Answer
        do {
            answer = try await api.get("saved/inbox")
        } catch APIError.rejected(let status, _) where status == 404 {
            return 0
        }
        let files = takeFile == nil ? [] : (answer.files ?? [])
        guard !answer.links.isEmpty || !files.isEmpty else { return 0 }
        var taken = 0
        for e in answer.links {
            guard let url = URL(string: e.url.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { continue }
            let title = e.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            try await take(Link(url: url, title: title?.isEmpty == false ? title : nil,
                                tags: (e.tags ?? []).flatMap(SavedQuery.parseTags), note: e.note))
            taken += 1
        }
        if let takeFile {
            for f in files where isValidFileID(f.id) {
                let data: Data
                do {
                    data = try await api.raw("GET", "saved/files/\(f.id)", body: nil, headers: ["Accept": "*/*"]).body
                } catch APIError.rejected(let status, _) where status == 404 || status == 410 {
                    continue
                }
                let title = f.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = f.filename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                try await takeFile(File(id: f.id, filename: name.isEmpty ? "file" : name, title: title?.isEmpty == false ? title : nil,
                                        tags: (f.tags ?? []).flatMap(SavedQuery.parseTags), note: f.note), data)
                taken += 1
            }
        }
        let ack = Ack(urls: answer.links.map(\.url), files: files.isEmpty ? nil : files.map(\.id))
        let _: Empty = try await api.send("POST", "saved/inbox/ack", body: ack)
        return taken
    }

    /// Only letters, digits, dashes and underscores: the id becomes part of the address.
    static func isValidFileID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
