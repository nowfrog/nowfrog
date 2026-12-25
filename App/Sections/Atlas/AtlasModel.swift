import Foundation
import UIKit
import NowfrogCore

/// Library › Atlas: the places of Andrea's photos, published by the PC (tools/photos/nfphotos/atlas.py) next to the
/// Photos manifest. Private like Photos: nothing here reaches Today, widgets, Siri, Spotlight or search.
@MainActor @Observable
final class AtlasModel {
    private(set) var file: AtlasFile?
    private(set) var outlines: AtlasOutlines?
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// Flag images by lowercase ISO alpha-2 (Flags style), loaded on demand.
    private(set) var flags: [String: UIImage] = [:]

    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored let cache: AtlasCache
    @ObservationIgnored private var textures: [String: UIImage] = [:]
    @ObservationIgnored private var started = false

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog-atlas", isDirectory: true)
        cache = AtlasCache(directory: caches)
    }

    /// First open of the section: the cached files at once, then the Worker's (a 304 when nothing changed).
    func start() {
        guard !started else { return }
        started = true
        Task {
            await loadCached()
            await refresh()
        }
    }

    func refresh() async {
        guard !loading else { return }
        guard let api = await api?() else {
            if file == nil { error = "Sign in to nowfrog to see your places." }
            loadedOnce = true
            return
        }
        loading = true
        defer {
            loading = false
            loadedOnce = true
        }
        do {
            if try await cache.refresh(api: api) { await loadCached() }
            error = nil
        } catch APIError.rejected(404, _) {
            if file == nil { error = nil }
        } catch {
            if file == nil { self.error = "Could not load your places." }
        }
    }

    private func loadCached() async {
        let loaded = await cache.load()
        guard let loaded else { return }
        file = loaded.file
        outlines = loaded.outlines
        textures = [:]
    }

    // MARK: flags

    func loadFlags(_ codes: [String]) async {
        let missing = codes.filter { flags[$0] == nil }
        guard !missing.isEmpty else { return }
        let api = await api?()
        for code in missing {
            if let img = await cache.flag(code, api: api) { flags[code] = img }
        }
    }

    // MARK: globe texture

    /// The globe texture for a paint, rendered off the main thread and cached on disk by `paint.cacheKey`.
    func texture(for paint: AtlasPaint) async -> UIImage? {
        let key = paint.cacheKey
        if let t = textures[key] { return t }
        guard let outlines else { return nil }
        if paint.style == .flags { await loadFlags(paint.flagsNeeded) }
        let flagImages = flags.compactMapValues { $0.cgImage.map(AtlasImage.init) }
        let image = await cache.texture(key: key) {
            AtlasTextureRenderer.render(paint: paint, outlines: outlines, flags: flagImages,
                                        width: AtlasTextureRenderer.width, height: AtlasTextureRenderer.height)
        }
        if let image {
            if textures.count > 3 { textures.removeAll() }
            textures[key] = image
        }
        return image
    }
}

/// A CGImage handed between threads (immutable once made).
struct AtlasImage: @unchecked Sendable {
    let cg: CGImage
}

/// The Atlas files from the Worker (`/photos/atlas`, `/photos/atlas/shapes`, `/photos/atlas/flags/<iso2>.png`) and the
/// rendered globe textures, in Caches (never backed up: everything here can be fetched or drawn again).
actor AtlasCache {
    struct Loaded: Sendable {
        let file: AtlasFile
        let outlines: AtlasOutlines
    }

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    nonisolated private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func fetch(_ api: APIClient, _ path: String, _ name: String) async throws -> Bool {
        let exists = FileManager.default.fileExists(atPath: url(name).path)
        var headers = ["Accept": "*/*"]
        if exists, let tag = try? String(contentsOf: url(name + ".etag"), encoding: .utf8) { headers["If-None-Match"] = tag }
        let r: HTTPResponse
        do {
            r = try await api.raw("GET", path, body: nil, headers: headers)
        } catch APIError.rejected(304, _) {
            return false
        }
        try FileManager.default.createDirectory(at: url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try r.body.write(to: url(name), options: .atomic)
        if let tag = r.headers.first(where: { $0.key.caseInsensitiveCompare("ETag") == .orderedSame })?.value {
            try? tag.write(to: url(name + ".etag"), atomically: true, encoding: .utf8)
        }
        return true
    }

    /// atlas.json, then shapes.json. True when either changed.
    func refresh(api: APIClient) async throws -> Bool {
        let a = try await fetch(api, "photos/atlas", "atlas.json")
        let missing = !FileManager.default.fileExists(atPath: url("shapes.json").path)
        let s = (a || missing) ? try await fetch(api, "photos/atlas/shapes", "shapes.json") : false
        return a || s
    }

    func load() -> Loaded? {
        guard let a = try? Data(contentsOf: url("atlas.json")), let file = try? AtlasFile.decode(a),
              let s = try? Data(contentsOf: url("shapes.json")), let shapes = try? AtlasShapes.decode(s) else { return nil }
        return Loaded(file: file, outlines: shapes.outlines())
    }

    func flag(_ code: String, api: APIClient?) async -> UIImage? {
        let name = "flags/\(code).png"
        if let d = try? Data(contentsOf: url(name)), let img = UIImage(data: d) { return img }
        guard let api, (try? await fetch(api, "photos/atlas/flags/\(code).png", name)) != nil,
              let d = try? Data(contentsOf: url(name)) else { return nil }
        return UIImage(data: d)
    }

    /// The texture saved for `key`, else drawn by `render` and saved (older textures are removed).
    func texture(key: String, render: @Sendable () -> AtlasImage?) -> UIImage? {
        let name = "globe-\(key).png"
        if let d = try? Data(contentsOf: url(name)), let img = UIImage(data: d) { return img }
        guard let made = render() else { return nil }
        let img = UIImage(cgImage: made.cg)
        if let png = img.pngData() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let keep = Set([name])
            if let old = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                let globes = old.filter { $0.hasPrefix("globe-") && !keep.contains($0) }.sorted()
                for f in globes.dropLast(3) { try? FileManager.default.removeItem(at: url(f)) }
            }
            try? png.write(to: url(name), options: .atomic)
        }
        return img
    }
}
