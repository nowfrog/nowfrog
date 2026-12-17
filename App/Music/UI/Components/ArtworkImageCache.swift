import NowfrogCore
import SwiftUI
import ImageIO
import UIKit

/// Decoded artwork kept in memory (SF expo-image memory cache): the same image is not decoded twice, and while a
/// bigger size loads the best size already in memory is shown (the flying cover and the big cover start from the
/// mini player's image instead of a placeholder).
@MainActor
final class ArtworkImageCache {
    static let shared = ArtworkImageCache()

    private let images = NSCache<NSString, UIImage>()
    /// Size-independent key → (bucket px, URL) of the largest image loaded.
    private var best: [String: (px: Int, url: String)] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() {
        images.countLimit = 120
        // by bytes too: every track played adds its 1200 px cover (≈ 6 MB decoded), and 120 of them were ≈ 700 MB
        images.totalCostLimit = 64 * 1024 * 1024
        MemoryTrim.register(images)
    }

    func image(_ url: String) -> UIImage? { images.object(forKey: url as NSString) }

    /// The largest image in memory for the same artwork at any size.
    func fallback(_ url: String) -> UIImage? {
        guard let b = best[ArtworkSize.key(url)] else { return nil }
        return image(b.url)
    }

    func load(_ url: String, px: Int) async -> UIImage? {
        if let hit = image(url) { return hit }
        if let task = inFlight[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            // offline artwork: one 1200 px file for every size; decode only what the view needs ("file:…#<px>")
            if let u = URL(string: url), u.isFileURL { return await Self.thumbnail(u, px: px) }
            guard let u = URL(string: url), let (data, _) = try? await URLSession.shared.data(from: u),
                  let raw = UIImage(data: data) else { return nil }
            return await raw.byPreparingForDisplay() ?? raw
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if let result {
            images.setObject(result, forKey: url as NSString, cost: Self.cost(result))
            let key = ArtworkSize.key(url)
            if px >= (best[key]?.px ?? 0) { best[key] = (px, url) }
        }
        return result
    }

    /// Decoded size in bytes (the cache's cost).
    private static func cost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return Int(image.size.width * image.size.height * image.scale * image.scale * 4) }
        return cg.bytesPerRow * cg.height
    }

    /// Downsampled decode of a local image (ImageIO), off the main thread.
    private nonisolated static func thumbnail(_ url: URL, px: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let path = URL(fileURLWithPath: url.path)
            guard let source = CGImageSourceCreateWithURL(path as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: max(1, px)]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}
