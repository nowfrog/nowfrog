import SwiftUI
import UIKit
import NowfrogCore

/// Where a tap in TV Shows goes.
enum TVRoute: Hashable {
    case show(ShowID)
}

/// The pills at the top of TV Shows, as in the web app.
enum TVPage: Hashable {
    case nextUp, following, calendar
    case list(String)

    var title: String {
        switch self {
        case .nextUp: return "Next Up"
        case .following: return "Following"
        case .calendar: return "Calendar"
        case .list(let name): return name
        }
    }

    /// The web app's colours.
    var color: Color {
        switch self {
        case .nextUp: return Color(hex: 0xff9500)
        case .following: return Color(hex: 0xaf52de)
        case .calendar: return Color(hex: 0x5856d6)
        case .list(let name): return TVPage.listColor(name)
        }
    }

    static func listColor(_ name: String) -> Color {
        switch name {
        case "Favourites": return Color(hex: 0xff3b30)
        case "Watchlist": return Color(hex: 0x34c759)
        case "Seen": return Color(hex: 0x007aff)
        case "To Finish": return Color(hex: 0xff9500)
        default: return Color(hex: 0xaf52de)
        }
    }
}

/// Posters, cast photos and screenshots: kept in memory and in a disk cache in Caches, so they show offline.
final class TVImageMemory: @unchecked Sendable {
    static let shared = TVImageMemory()
    let images = NSCache<NSURL, UIImage>()
    let session: URLSession

    private init() {
        images.countLimit = 400
        MemoryTrim.register(images)
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tvfrog-images", isDirectory: true)
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 20 << 20, diskCapacity: 400 << 20, directory: dir)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    static func https(_ string: String?) -> URL? {
        guard var s = string, !s.isEmpty else { return nil }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        return URL(string: s)
    }

    func load(_ url: URL) async -> UIImage? {
        if let hit = images.object(forKey: url as NSURL) { return hit }
        let data: Data
        if url.isFileURL {
            guard let d = try? Data(contentsOf: url) else { return nil }
            data = d
        } else {
            guard let answer = try? await session.data(from: url) else { return nil }
            if let http = answer.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            data = answer.0
        }
        guard let image = UIImage(data: data) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }
}

struct TVRemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        // A picture already in memory is drawn in the first frame, not after `.task` runs (no blank flash).
        let shown = image ?? url.flatMap { TVImageMemory.shared.images.object(forKey: $0 as NSURL) }
        // The rectangle takes the size it is given; the picture fills (or fits) it and is clipped to it.
        Rectangle()
            .fill(Color(.tertiarySystemFill))
            .overlay {
                if let shown {
                    Image(uiImage: shown).resizable().aspectRatio(contentMode: contentMode)
                }
            }
            .clipped()
            .contentShape(.rect)
            .task(id: url) {
                guard let url else { image = nil; return }
                image = await TVImageMemory.shared.load(url)
            }
    }
}

/// A 2:3 poster with rounded corners; the show's initial when there is no image.
struct TVPoster: View {
    let url: String?
    let name: String
    var width: CGFloat = 70

    var body: some View {
        let link = TVImageMemory.https(url)
        ZStack {
            if link != nil {
                TVRemoteImage(url: link)
            } else {
                LinearGradient(colors: [Color(hex: 0x3d7bff), Color(hex: 0x122a6e)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(Text(String(name.prefix(1))).font(.title.bold()).foregroundStyle(.white))
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct TVPill: View {
    let title: String
    let color: Color
    let selected: Bool

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? .white : color)
            .background(selected ? color : color.opacity(0.14), in: .capsule)
    }
}

/// Chips under the show title (genres, status, network).
struct TVChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(.tertiarySystemFill), in: .capsule)
    }
}

extension ShowSnapshot {
    /// "2011 · HBO · 60 min · ★ 8.9"
    var metaLine: String {
        var parts: [String] = []
        if let y = year { parts.append(y) }
        if let n = network, !n.isEmpty { parts.append(n) }
        if let r = runtimeMinutes { parts.append("\(r) min") }
        if let r = rating, r > 0 { parts.append("★ " + String(format: "%.1f", r)) }
        return parts.joined(separator: " · ")
    }

    /// The page of the show on its source (TVMaze, MyAnimeList, Kitsu, AniList).
    var sourceURL: URL? {
        if let u = url, let link = URL(string: u), link.scheme?.hasPrefix("http") == true { return link }
        switch id.source {
        case .tvmaze: return URL(string: "https://www.tvmaze.com/shows/\(id.sourceID)")
        case .jikan: return URL(string: "https://myanimelist.net/anime/\(id.sourceID)")
        case .kitsu: return URL(string: "https://kitsu.app/anime/\(id.sourceID)")
        case .anilist: return URL(string: "https://anilist.co/anime/\(id.sourceID)")
        }
    }
}

extension TVSchedule.Progress {
    var label: String { "\(watched)/\(aired) aired · \(total) total" }
}

/// Screenshots go up as JPEG, at most 1920 px on the long side (the server accepts up to 10 MB).
enum TVScreenshotEncoder {
    static func jpeg(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longSide = max(image.size.width, image.size.height)
        let scale = min(1, 1920 / max(longSide, 1))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
