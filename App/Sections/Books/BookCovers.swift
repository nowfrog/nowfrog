import SwiftUI
import UIKit
import NowfrogCore

enum BookCoverSource: Hashable, Sendable {
    /// An image waiting to be uploaded.
    case local(URL)
    /// A server cover or an external link, cached on disk under `key` (server covers get a new name when they
    /// change, so the key never goes stale).
    case remote(URL, key: String)

    var id: String {
        switch self {
        case .local(let u): return "local:" + u.path
        case .remote(_, let key): return key
        }
    }
}

/// Covers kept as they are viewed (design §7: `Library/Caches`), so the grid also works offline.
actor BookCoverCache {
    private let directory: URL
    /// NSCache is thread-safe; read outside the actor by `cached(_:maxPixel:)` so a cover can show in its first frame.
    nonisolated(unsafe) private let memory = NSCache<NSString, UIImage>()

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("bookfrog-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 300
        MemoryTrim.register(memory)
    }

    private func file(_ key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" ? $0 : "_" }
        return directory.appendingPathComponent(String(safe))
    }

    /// The image bytes: from disk, else downloaded and kept. nil offline with nothing cached.
    func data(for source: BookCoverSource) async -> Data? {
        switch source {
        case .local(let url):
            return try? Data(contentsOf: url)
        case .remote(let url, let key):
            let f = file(key)
            if let d = try? Data(contentsOf: f) { return d }
            guard let d = try? await BooksModel.fetch(url), UIImage(data: d) != nil else { return nil }
            try? d.write(to: f, options: .atomic)
            return d
        }
    }

    /// The decoded image for a source id already in memory, without waiting.
    nonisolated func cached(_ sourceId: String, maxPixel: CGFloat) -> UIImage? {
        memory.object(forKey: "\(sourceId)@\(Int(maxPixel))" as NSString)
    }

    /// A decoded image no larger than `maxPixel` on its long side (grids load many covers).
    func image(for source: BookCoverSource, maxPixel: CGFloat) async -> UIImage? {
        let memoryKey = "\(source.id)@\(Int(maxPixel))" as NSString
        if let hit = memory.object(forKey: memoryKey) { return hit }
        guard let d = await data(for: source), let full = UIImage(data: d) else { return nil }
        let longest = max(full.size.width * full.scale, full.size.height * full.scale)
        var result = full
        if longest > maxPixel, longest > 0 {
            let factor = maxPixel / longest
            let target = CGSize(width: full.size.width * full.scale * factor, height: full.size.height * full.scale * factor)
            result = await full.byPreparingThumbnail(ofSize: target) ?? full
        }
        memory.setObject(result, forKey: memoryKey)
        return result
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func diskBytes() -> Int {
        FolderUsage.bytes(in: directory)
    }
}

/// A book's cover, or the web app's placeholder: the title on a tinted card.
struct BookCoverView: View {
    let book: Book
    var maxPixel: CGFloat = 400
    var cornerRadius: CGFloat = 8
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?
    @State private var loadedKey: String?

    private var key: String {
        // Changes whenever the cover changes (new server name, new link, pending upload).
        "\(book.id)|\(book.cover)|\(book.coverUrl)"
    }

    /// Which cover source each cover key resolved to last time (the lookup is async), so a cover that appears
    /// again (a filter switch, scrolling back) is drawn from memory in its first frame instead of a placeholder.
    @MainActor private static var lastSource: [String: String] = [:]

    var body: some View {
        let shown = image ?? Self.lastSource[key].flatMap { env.books.covers.cached($0, maxPixel: maxPixel) }
        // The 2:3 box sizes the cover; the picture only fills it (see `MediaFrame`).
        MediaFrame(aspect: MediaAspect.poster, cornerRadius: cornerRadius) {
            if let image = shown {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                BookCoverPlaceholder(title: book.title)
            }
        }
        .task(id: key + "|\(env.books.coverRevision)") {
            await load()
        }
        .accessibilityHidden(true)
    }

    private func load() async {
        let model = env.books
        guard let source = await model.coverSource(book) else {
            image = nil
            Self.lastSource[key] = nil
            return
        }
        Self.lastSource[key] = source.id
        if let img = await model.covers.image(for: source, maxPixel: maxPixel) {
            image = img
        } else if loadedKey != key {
            image = nil
        }
        loadedKey = key
    }
}

struct BookCoverPlaceholder: View {
    let title: String

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xf2a23a).opacity(0.85), Color(hex: 0x7a4a06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(5)
                .minimumScaleFactor(0.7)
                .padding(8)
        }
    }
}

extension ReadingStatus {
    /// The web app's dots: green read, blue reading, gray unread, red abandoned.
    var color: Color {
        switch self {
        case .read: return .green
        case .reading: return .blue
        case .notStarted: return .gray
        case .abandoned: return .red
        }
    }

    var symbol: String {
        switch self {
        case .read: return "checkmark.circle.fill"
        case .reading: return "book.fill"
        case .notStarted: return "circle"
        case .abandoned: return "xmark.circle.fill"
        }
    }
}
