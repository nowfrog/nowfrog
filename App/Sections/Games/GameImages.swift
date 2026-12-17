import SwiftUI
import ImageIO
import UIKit
import NowfrogCore

/// Covers, thumbnails and screenshots: memory → this device's files (uploads waiting or done, downloads) →
/// network. Files are cached by `kind/name`, never by URL, because the asset token in the URL rotates
/// every 30 days (dossier §4). Missing media offline shows a placeholder, never an error.
@MainActor
final class GameImageLoader {
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    let filesDirectory: URL
    let cacheDirectory: URL
    private let session: GamesSession

    init(filesDirectory: URL, cacheDirectory: URL, session: GamesSession) {
        self.filesDirectory = filesDirectory
        self.cacheDirectory = cacheDirectory
        self.session = session
        memory.countLimit = 400
        MemoryTrim.register(memory)
    }

    enum Source: Hashable, Sendable {
        case asset(GamesStore.FileKind, String)
        case remote(URL)

        var key: String {
            switch self {
            case .asset(let k, let n): return "\(k.rawValue)/\(n)"
            case .remote(let u): return "igdb/\(u.absoluteString)"
            }
        }
    }

    func cached(_ source: Source, px: Int) -> UIImage? { memory.object(forKey: "\(source.key)#\(px)" as NSString) }

    func image(_ source: Source, px: Int) async -> UIImage? {
        let key = "\(source.key)#\(px)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let task = inFlight[key] { return await task.value }
        let files = filesDirectory, cache = cacheDirectory, session = self.session
        let task = Task<UIImage?, Never> {
            guard let file = await Self.file(source, files: files, cache: cache, session: session) else { return nil }
            return await Self.decode(file, px: px)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { memory.setObject(result, forKey: key as NSString) }
        return result
    }

    /// The local file for a source, downloading it first when needed.
    func file(_ source: Source) async -> URL? {
        await Self.file(source, files: filesDirectory, cache: cacheDirectory, session: session)
    }

    nonisolated static func remoteName(_ url: URL) -> String {
        String(SHA256.hex(Data(url.absoluteString.utf8)).prefix(24)) + "." + (url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased())
    }

    nonisolated static func file(_ source: Source, files: URL, cache: URL, session: GamesSession) async -> URL? {
        let fm = FileManager.default
        let target: URL
        let remote: URL?
        switch source {
        case .asset(let kind, let name):
            if let local = GamesStore.localFile(kind, name, files: files, cache: cache) { return local }
            guard !name.contains("/") else { return nil }
            target = cache.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name)
            guard let base = await session.baseURL(), let token = await session.assetToken(),
                  let kindAPI = HalfFrogAPI.AssetKind(rawValue: kind.rawValue) else { return nil }
            remote = HalfFrogAPI.assetURL(base: base, kind: kindAPI, filename: name, token: token)
        case .remote(let url):
            target = cache.appendingPathComponent("igdb", isDirectory: true).appendingPathComponent(remoteName(url))
            if fm.fileExists(atPath: target.path) { return target }
            remote = url
        }
        guard let remote else { return nil }
        do {
            let (tmp, response) = try await URLSession.shared.download(from: remote)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? fm.removeItem(at: tmp)
                return nil
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: tmp, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// Downsampled decode (ImageIO) off the main thread: a 6 MB PNG cover must not be decoded at full size.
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

    func clearDownloads() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}

/// A game's cover in the web's order (IGDB → our copy → title placeholder).
struct GameCoverView: View {
    let game: GameRecord
    var px: Int = 360
    var corner: CGFloat = 10
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?
    @State private var failed = false

    private var sources: [GameImageLoader.Source] {
        GameCover.sources(game).map { s in
            switch s {
            case .remote(let u): return .remote(u)
            case .asset(let n): return .asset(.covers, n)
            }
        }
    }

    /// A cover already in memory, read while the body is built: a cell that appears (filter switch, scrolling back)
    /// draws it in its first frame instead of an empty box until `.task` runs.
    private var cachedImage: UIImage? {
        let loader = env.games.images
        for s in sources {
            if let hit = loader.cached(s, px: px) { return hit }
        }
        return nil
    }

    var body: some View {
        MediaFrame(aspect: MediaAspect.poster, cornerRadius: corner) {
            Color(.tertiarySystemFill)
            if let shown = image ?? cachedImage {
                Image(uiImage: shown).resizable().scaledToFill()
            } else if failed || sources.isEmpty {
                Text(game.title)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
        .task(id: sources.map(\.key).joined(separator: "|")) { await load() }
        .accessibilityLabel(game.title)
    }

    private func load() async {
        let loader = env.games.images
        failed = false
        let list = sources
        if let first = list.first, let hit = loader.cached(first, px: px) { image = hit; return }
        // Whatever is shown stays until the preferred source answers: no blank flash in between.
        for s in list {
            if let img = await loader.image(s, px: px) {
                image = img
                return
            }
        }
        image = nil
        failed = true
    }
}

/// A screenshot thumbnail (`thumbs/<stem>.webp`, falling back to the original).
struct ScreenshotThumbView: View {
    let shot: GameScreenshot
    var px: Int = 360
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        MediaFrame(aspect: MediaAspect.screenshot, cornerRadius: 8) {
            Color(.tertiarySystemFill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .overlay(alignment: .topTrailing) {
            if shot.pendingUpload {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.caption2.weight(.bold))
                    .padding(5)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(4)
                    .accessibilityLabel("Waiting to upload")
            }
        }
        .task(id: shot.filename) {
            let loader = env.games.images
            if let img = await loader.image(.asset(.thumbs, shot.thumbName), px: px) {
                image = img
            } else {
                image = await loader.image(.asset(.screenshots, shot.filename), px: px)
            }
        }
    }
}

/// HalfFrog's palette (style.css): accent violet, status colours.
enum GamesPalette {
    static let accent = Color(hex: 0x8B5CF6)
    static let star = Color(hex: 0xFFCC00)

    static func status(_ s: GameStatus) -> Color {
        switch s {
        case .playing: return Color(hex: 0x0EA5E9)
        case .completed: return Color(hex: 0x34C759)
        case .backlog: return Color(hex: 0x8E8E93)
        }
    }

    static func symbol(_ s: GameStatus) -> String {
        switch s {
        case .backlog: return "tray.full"
        case .playing: return "gamecontroller.fill"
        case .completed: return "checkmark.seal.fill"
        }
    }
}
