import Foundation
import NowfrogCore

/// The archive's index files from the Worker (`/photos/manifest`, `/photos/embeddings`, `/photos/vocab`,
/// `/photos/vocab-vectors`), kept in Caches with their ETags so a launch costs one 304 when nothing changed.
actor PhotoDataCache {
    struct Vocab: Sendable {
        let entries: [PhotoVocabEntry]
        let vectors: [Float]?
        let dim: Int
    }

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    nonisolated private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    nonisolated private func etag(_ name: String) -> String? {
        try? String(contentsOf: url(name + ".etag"), encoding: .utf8)
    }

    private static func header(_ r: HTTPResponse, _ name: String) -> String? {
        r.headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Fetches `path` into `name` unless the cached copy is current. Returns true when the file changed; a missing
    /// file on the server (404) leaves the cache as it is.
    private func fetch(_ api: APIClient, _ path: String, _ name: String, force: Bool = false) async throws -> Bool {
        let exists = FileManager.default.fileExists(atPath: url(name).path)
        var headers = ["Accept": "*/*"]
        if exists, !force, let tag = etag(name) { headers["If-None-Match"] = tag }
        let r: HTTPResponse
        do {
            r = try await api.raw("GET", path, body: nil, headers: headers)
        } catch APIError.rejected(304, _) {
            return false
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try r.body.write(to: url(name), options: .atomic)
        if let tag = Self.header(r, "ETag") {
            try? tag.write(to: url(name + ".etag"), atomically: true, encoding: .utf8)
        }
        return true
    }

    /// The manifest first (a 404 there means nothing was published: rethrown), then embeddings and vocabulary.
    func refresh(api: APIClient) async throws -> Bool {
        let manifest = try await fetch(api, "photos/manifest", "manifest.json")
        var changed = manifest
        let missing = { (n: String) in !FileManager.default.fileExists(atPath: self.url(n).path) }
        if manifest || missing("embeddings.f16") {
            changed = (try? await fetch(api, "photos/embeddings", "embeddings.f16", force: manifest)) == true || changed
        }
        let vocab = (try? await fetch(api, "photos/vocab", "vocab.json")) == true
        if vocab || missing("vocab.f16") {
            changed = (try? await fetch(api, "photos/vocab-vectors", "vocab.f16", force: vocab)) == true || changed
        }
        return changed || vocab
    }

    func cachedManifest() -> PhotoManifest? {
        guard let d = try? Data(contentsOf: url("manifest.json")) else { return nil }
        return try? PhotoManifest.decode(d)
    }

    /// Tags, colours, flags and categories of the cached manifest (absent fields → empty).
    func cachedExtras() -> PhotoManifestExtras {
        guard let d = try? Data(contentsOf: url("manifest.json")) else { return .empty }
        return PhotoManifestExtras.decode(d)
    }

    /// Row i = manifest photo i, 512 floats; nil when the file does not match the manifest (an older export).
    func embeddings(expected count: Int, dim: Int = 512) -> [Float]? {
        guard let d = try? Data(contentsOf: url("embeddings.f16"), options: .alwaysMapped), d.count == count * dim * 2 else { return nil }
        return Half.decode(d)
    }

    func vocab() -> Vocab? {
        guard let d = try? Data(contentsOf: url("vocab.json")), let v = try? JSONDecoder().decode(PhotoVocab.self, from: d) else { return nil }
        var vectors: [Float]?
        if let f = try? Data(contentsOf: url("vocab.f16")), f.count == v.entries.count * v.dim * 2 { vectors = Half.decode(f) }
        return Vocab(entries: v.entries, vectors: vectors, dim: v.dim)
    }

    func size() -> Int {
        let names = ["manifest.json", "embeddings.f16", "vocab.json", "vocab.f16"]
        return names.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: url($1).path)[.size] as? Int) ?? 0) }
    }

    func clear() {
        for n in ["manifest.json", "embeddings.f16", "vocab.json", "vocab.f16"] {
            try? FileManager.default.removeItem(at: url(n))
            try? FileManager.default.removeItem(at: url(n + ".etag"))
        }
    }
}
