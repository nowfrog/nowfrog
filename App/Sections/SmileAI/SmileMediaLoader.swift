import SwiftUI
import UIKit
import AVFoundation
import ImageIO
import Network
import UniformTypeIdentifiers
import NowfrogCore

/// Thumbnails and originals of the SmileAI cloud. The cloud has no thumbnails (dossier §5.3): they are made here,
/// once, and kept in Caches (memory → thumb file → local original → network). The token always travels as a header,
/// never in a URL (dossier bug 14). Offline, missing media shows a placeholder, never an error.
@MainActor
final class SmileMediaLoader {
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let store: SmileAIStore
    private let session: SmileAIAppSession

    init(store: SmileAIStore, session: SmileAIAppSession) {
        self.store = store
        self.session = session
        memory.countLimit = 600
        path.start(queue: DispatchQueue(label: "nowfrog.smileai.path"))
    }

    // MARK: Ahead of time

    /// The size the other thumbnails are cut from (the 2-column tile): one download per item makes them all.
    nonisolated static let basePx = 520
    private let path = NWPathMonitor()
    private var prefetching: Task<Void, Never>?
    private var warming: Task<Void, Never>?

    /// Wi-Fi (or another network that is neither metered nor in Low Data Mode).
    private var onWiFi: Bool {
        let p = path.currentPath
        return p.status == .satisfied && !p.isExpensive && !p.isConstrained
    }

    /// The tiles about to scroll into view, made while the ones on screen are looked at (replaces the previous run).
    func prefetch(_ next: [SmileMedia], px: Int) {
        prefetching?.cancel()
        let todo = next.filter { cachedThumbnail($0, px: px) == nil }
        guard !todo.isEmpty else { return }
        prefetching = Task(priority: .utility) { [weak self] in
            for m in todo {
                guard let self, !Task.isCancelled else { return }
                _ = await self.thumbnail(m, px: px)
            }
        }
    }

    /// Every item without a thumbnail gets one, one at a time, only on Wi-Fi and while the app is open: after that
    /// the gallery never waits for the cloud. The original downloaded for a photo is thrown away once its thumbnail
    /// is made (the phone would otherwise keep a copy of the whole cloud).
    func warmUp(_ list: [SmileMedia]) {
        guard warming == nil, onWiFi else { return }
        let dir = SmileAIPaths.thumbs
        let todo = list.filter { !$0.pendingUpload &&
            !FileManager.default.fileExists(atPath: dir.appendingPathComponent(Self.thumbName($0, px: Self.basePx)).path) }
        guard !todo.isEmpty else { return }
        warming = Task(priority: .background) { [weak self] in
            for m in todo {
                guard let self, !Task.isCancelled, self.onWiFi else { break }
                let local = self.store.localFile(m.key)
                let remote = local == nil ? await self.remoteSource(m) : nil
                if local == nil, remote == nil { continue }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("smileai-warm-\(UUID().uuidString)")
                let file = dir.appendingPathComponent(Self.thumbName(m, px: Self.basePx))
                _ = await Self.makeThumbnail(m, px: Self.basePx, local: local, remote: remote, cacheTarget: temp, thumbFile: file)
                try? FileManager.default.removeItem(at: temp)
            }
            self?.warming = nil
        }
    }

    struct Remote: Sendable {
        let url: URL
        let token: String
    }

    func remoteSource(_ m: SmileMedia) async -> Remote? {
        guard !m.pendingUpload, let base = await session.baseURL(), let token = await session.token() else { return nil }
        return Remote(url: SmileAIAPI.mediaURL(base: base, key: m.key), token: token)
    }

    nonisolated static func thumbName(_ m: SmileMedia, px: Int) -> String {
        String(SHA256.hex(Data("\(m.key)|\(m.etag)|\(px)".utf8)).prefix(32)) + ".jpg"
    }

    func cachedThumbnail(_ m: SmileMedia, px: Int) -> UIImage? { memory.object(forKey: "\(m.key)#\(m.etag)#\(px)" as NSString) }

    func thumbnail(_ m: SmileMedia, px: Int) async -> UIImage? {
        let key = "\(m.key)#\(m.etag)#\(px)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let task = inFlight[key] { return await task.value }
        let local = store.localFile(m.key)
        let cacheTarget = store.cacheFile(m.key)
        let remote = local == nil ? await remoteSource(m) : nil
        let thumbFile = SmileAIPaths.thumbs.appendingPathComponent(Self.thumbName(m, px: px))
        let task = Task<UIImage?, Never> {
            await Self.makeThumbnail(m, px: px, local: local, remote: remote, cacheTarget: cacheTarget, thumbFile: thumbFile)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }

    /// The original on this iPhone (downloaded first when needed): for the viewer, sharing and saving.
    func file(_ m: SmileMedia) async -> URL? {
        if let local = store.localFile(m.key) { return local }
        guard let remote = await remoteSource(m), let target = store.cacheFile(m.key) else { return nil }
        return await Self.download(remote, to: target)
    }

    /// What the players open: the local file, or the stream with the token as a header (AVPlayer sends it on
    /// every range request).
    func asset(_ m: SmileMedia) async -> AVURLAsset? {
        if let local = store.localFile(m.key) { return AVURLAsset(url: local) }
        guard let remote = await remoteSource(m) else { return nil }
        return Self.remoteAsset(remote)
    }

    nonisolated static func remoteAsset(_ remote: Remote) -> AVURLAsset {
        AVURLAsset(url: remote.url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(remote.token)"]])
    }

    func clearDownloads() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: SmileAIPaths.cache)
    }

    // MARK: Work off the main actor

    nonisolated static func makeThumbnail(_ m: SmileMedia, px: Int, local: URL?, remote: Remote?, cacheTarget: URL?,
                                          thumbFile: URL) async -> UIImage? {
        if let image = await decode(thumbFile, px: px) { return image }
        // A smaller size is cut from the base thumbnail when it is there (no download, no decode of the original).
        if px < basePx {
            let base = thumbFile.deletingLastPathComponent().appendingPathComponent(thumbName(m, px: basePx))
            if let image = await decode(base, px: px) {
                if let jpeg = image.jpegData(compressionQuality: 0.8) { try? jpeg.write(to: thumbFile, options: .atomic) }
                return image
            }
        }
        var image: UIImage?
        if m.isVideo {
            let asset: AVURLAsset? = local.map { AVURLAsset(url: $0) } ?? remote.map(remoteAsset)
            if let asset { image = await poster(asset, px: px) }
        } else {
            var source = local
            if source == nil, let remote, let cacheTarget { source = await download(remote, to: cacheTarget) }
            if let source { image = await decode(source, px: px) }
        }
        if let image, let jpeg = image.jpegData(compressionQuality: 0.8) {
            try? FileManager.default.createDirectory(at: thumbFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? jpeg.write(to: thumbFile, options: .atomic)
        }
        return image
    }

    nonisolated static func download(_ remote: Remote, to target: URL) async -> URL? {
        var request = URLRequest(url: remote.url)
        request.setValue("Bearer \(remote.token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        do {
            let (tmp, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: tmp)
                return nil
            }
            let fm = FileManager.default
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: tmp, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// A frame a little after the start (the web grabbed one at 0.5 s + a random offset).
    nonisolated static func poster(_ asset: AVURLAsset, px: Int) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: px, height: px)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        for seconds in [0.8, 0.0] {
            if let cg = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image {
                return UIImage(cgImage: cg)
            }
        }
        return nil
    }

    /// Downsampled decode with ImageIO (thread-safe).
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
}

/// A square tile's picture: thumbnail when ready, placeholder otherwise.
struct SmileThumbView: View {
    let media: SmileMedia
    var px: Int = 360
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(SmilePalette.card)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: media.isVideo ? "film" : "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: "\(media.key)|\(media.etag)|\(media.pendingUpload)") {
                let loader = env.smileai.loader
                if let hit = loader.cachedThumbnail(media, px: px) { image = hit; return }
                image = await loader.thumbnail(media, px: px)
            }
    }
}
