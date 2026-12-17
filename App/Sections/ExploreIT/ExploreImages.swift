import SwiftUI
import ImageIO
import UIKit
import NowfrogCore

/// Thumbnails, viewer copies and originals: memory → this phone's files → network. Files are cached by
/// variant + filename, never by URL, so a renewed token never downloads everything again (dossier §5).
/// Photos uploaded from this phone show from their own file, offline too.
@MainActor
final class ExploreImageLoader {
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    let filesDirectory: URL
    let cacheDirectory: URL
    private let session: ExploreSessionStore

    init(filesDirectory: URL, cacheDirectory: URL, session: ExploreSessionStore) {
        self.filesDirectory = filesDirectory
        self.cacheDirectory = cacheDirectory
        self.session = session
        memory.countLimit = 500
        MemoryTrim.register(memory)
    }

    typealias Variant = ExploreITAPI.ImageVariant

    private func key(_ filename: String, _ variant: Variant, _ px: Int) -> String { "\(variant.rawValue)/\(filename)#\(px)" }

    func cached(_ filename: String, _ variant: Variant, px: Int) -> UIImage? {
        memory.object(forKey: key(filename, variant, px) as NSString)
    }

    func image(_ filename: String, _ variant: Variant, px: Int) async -> UIImage? {
        let k = key(filename, variant, px)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        if let task = inFlight[k] { return await task.value }
        let files = filesDirectory, cache = cacheDirectory, session = self.session
        let task = Task<UIImage?, Never> {
            guard let file = await Self.file(filename, variant, files: files, cache: cache, session: session) else { return nil }
            return await Self.decode(file, px: px)
        }
        inFlight[k] = task
        let result = await task.value
        inFlight[k] = nil
        if let result { memory.setObject(result, forKey: k as NSString) }
        return result
    }

    /// Warms the viewer copies of the next photos (the web preloads +1, +2, −1, +3).
    func prefetch(_ filenames: [String], px: Int) {
        for name in filenames where cached(name, .view, px: px) == nil {
            Task { _ = await self.image(name, .view, px: px) }
        }
    }

    func originalFile(_ filename: String) async -> URL? {
        await Self.file(filename, .original, files: filesDirectory, cache: cacheDirectory, session: session)
    }

    /// nil for a name that could leave the cache folder (`ExploreFilename`).
    nonisolated static func cachedFile(_ filename: String, _ variant: Variant, cache: URL) -> URL? {
        ExploreFilename.path(in: cache.appendingPathComponent(variant.rawValue, isDirectory: true), filename)
    }

    nonisolated static func file(_ filename: String, _ variant: Variant, files: URL, cache: URL,
                                 session: ExploreSessionStore) async -> URL? {
        guard ExploreFilename.isSafe(filename) else { return nil }
        // Our own original (waiting upload or kept after it) serves every size.
        if let local = ExploreStore.localOriginal(filename, files: files, cache: cache) { return local }
        guard let target = cachedFile(filename, variant, cache: cache) else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { return target }
        guard let base = await session.baseURL(), let token = await session.token() else { return nil }
        guard let tmp = await download(base: base, variant: variant, filename: filename, token: token) else { return nil }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: tmp, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// The token goes only in the `Authorization` header, never in the URL (bug B18; needs the patched Worker in
    /// `backend/exploreit`, the live one only reads `?token=`).
    nonisolated static func download(base: URL, variant: Variant, filename: String, token: String) async -> URL? {
        let spec = ExploreITAPI.imageRequest(base: base, variant: variant, filename: filename, token: token)
        var request = URLRequest(url: spec.url)
        request.httpMethod = spec.method
        for (name, value) in spec.headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            let (tmp, response) = try await URLSession.shared.download(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return tmp }
            try? FileManager.default.removeItem(at: tmp)
            return nil
        } catch {
            return nil
        }
    }

    /// Downsampled decode (ImageIO) off the main thread.
    nonisolated static func decode(_ url: URL, px: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: max(1, px)]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    /// Settings › Clear Downloaded Images: thumbnails, viewer copies and downloaded originals (never waiting uploads).
    func clearDownloads() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    func downloadedBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

/// One square cell of a grid: the 300 px thumbnail, a heart when liked, a cloud while it waits to upload.
struct ExploreThumb: View {
    let photo: ExplorePhoto
    var selected = false
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .transition(.opacity)
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if photo.liked {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(ExplorePalette.like)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .padding(5)
                        .accessibilityLabel("Liked")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo.pendingUpload {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.caption2.weight(.bold))
                        .padding(5)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(4)
                        .accessibilityLabel("Waiting to upload")
                }
            }
            .overlay {
                if selected {
                    Rectangle().strokeBorder(ExplorePalette.action, lineWidth: 3)
                }
            }
            .contentShape(.rect)
            .task(id: photo.filename) {
                let loader = env.exploreit.images
                if let hit = loader.cached(photo.filename, .thumb, px: 300) { image = hit; return }
                let img = await loader.image(photo.filename, .thumb, px: 300)
                withAnimation(.easeIn(duration: 0.3)) { image = img }
            }
    }
}

/// The web's colours (index.css): action blue, like pink, destructive red.
enum ExplorePalette {
    static let action = Color(hex: 0x0095F6)
    static let like = Color(hex: 0xFF2D55)
    static let destructive = Color(hex: 0xFF4444)
}
