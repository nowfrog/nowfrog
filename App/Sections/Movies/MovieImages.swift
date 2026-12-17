import SwiftUI
import UIKit
import CryptoKit
import NowfrogCore

/// Posters, faces and screenshots as viewed, kept in Library/Caches so the section still shows them offline.
/// A missing image (offline, never seen) shows a placeholder, never an error.
actor MoviesImageCache {
    static let shared = MoviesImageCache()

    private let directory: URL
    /// NSCache is thread-safe; read outside the actor by `cached(_:)` so a view can draw a hit in its first frame.
    nonisolated(unsafe) private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("movies-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 400
        MemoryTrim.register(memory)
    }

    private func file(_ url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest)
    }

    /// The first of `urls` already in memory, without waiting (a cell appearing draws it in its first frame).
    nonisolated func cached(_ urls: [URL]) -> UIImage? {
        for url in urls {
            if let hit = memory.object(forKey: url as NSURL) { return hit }
        }
        return nil
    }

    /// The first of `urls` that loads (cache, then network), downsampled to `maxPixel`.
    func image(_ urls: [URL], maxPixel: CGFloat) async -> UIImage? {
        for url in urls {
            if let img = await image(url, maxPixel: maxPixel) { return img }
        }
        return nil
    }

    func image(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = url as NSURL
        if let hit = memory.object(forKey: key) { return hit }
        if let task = inFlight[url] { return await task.value }
        let target = file(url)
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            if let data = try? Data(contentsOf: target), let img = Self.decode(data, maxPixel: maxPixel) { return img }
            guard let result = try? await URLSession.shared.data(from: url),
                  let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let img = Self.decode(result.0, maxPixel: maxPixel) else { return nil }
            let data = result.0
            try? data.write(to: target, options: .atomic)
            return img
        }
        inFlight[url] = task
        let img = await task.value
        inFlight[url] = nil
        if let img { memory.setObject(img, forKey: key) }
        return img
    }

    /// Downloads without decoding (Download All Posters).
    func prefetch(_ url: URL) async -> Bool {
        let target = file(url)
        if FileManager.default.fileExists(atPath: target.path) { return true }
        guard let result = try? await URLSession.shared.data(from: url),
              let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
        try? result.0.write(to: target, options: .atomic)
        return true
    }

    func bytesOnDisk() -> Int { FolderUsage.bytes(in: directory) }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    nonisolated static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A remote image with an offline cache and a placeholder.
struct MoviesRemoteImage: View {
    let urls: [URL]
    var maxPixel: CGFloat = 600
    var contentMode: ContentMode = .fill
    var placeholder: String = "film"

    @State private var image: UIImage?
    @State private var failed = false

    init(_ url: URL?, maxPixel: CGFloat = 600, contentMode: ContentMode = .fill, placeholder: String = "film") {
        self.urls = url.map { [$0] } ?? []
        self.maxPixel = maxPixel
        self.contentMode = contentMode
        self.placeholder = placeholder
    }

    init(urls: [URL], maxPixel: CGFloat = 600, contentMode: ContentMode = .fill, placeholder: String = "film") {
        self.urls = urls
        self.maxPixel = maxPixel
        self.contentMode = contentMode
        self.placeholder = placeholder
    }

    var body: some View {
        // A picture already in memory is drawn in the first frame, not after `.task` runs (no blank flash).
        let shown = image ?? MoviesImageCache.shared.cached(urls)
        ZStack {
            if let image = shown {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
                    .overlay {
                        Image(systemName: placeholder)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .opacity(failed || urls.isEmpty ? 1 : 0.4)
                    }
            }
        }
        .task(id: urls) {
            guard !urls.isEmpty else { return }
            let loaded = await MoviesImageCache.shared.image(urls, maxPixel: maxPixel)
            image = loaded
            failed = loaded == nil
        }
    }
}

extension MoviesImageCache {
    /// Local files (screenshots waiting to upload).
    nonisolated static func localImage(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, maxPixel: maxPixel)
    }
}
