import Foundation

/// The two R2 prefixes of the SmileAI cloud (`cloud-ai`): the AI gallery and the Shorts feed (`tiky`).
public enum SmileFolder: String, Codable, Sendable, CaseIterable {
    case ai, tiky

    public var label: String { self == .ai ? "Gallery" : "Shorts" }
}

public enum SmileMediaKind: String, Codable, Sendable {
    case image, video
}

/// One file of the SmileAI cloud: an AI gallery item (with its tag, model and prompt) or a Short.
/// The server knows files only by name; the key (`ai/<name>`, `tiky/<name>`) is the identity everywhere.
public struct SmileMedia: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var folder: SmileFolder
    public var kind: SmileMediaKind
    /// R2 upload time (or when it was added on this iPhone, while waiting to upload).
    public var date: Date
    public var size: Int64
    public var etag: String
    public var tag: String?
    public var model: String?
    /// The prompt or a note (patched server only; kept on this iPhone otherwise).
    public var prompt: String?
    public var categorized: Bool
    /// Staged on this iPhone, not on the server yet.
    public var pendingUpload: Bool

    public init(name: String, folder: SmileFolder, kind: SmileMediaKind, date: Date, size: Int64, etag: String,
                tag: String? = nil, model: String? = nil, prompt: String? = nil, categorized: Bool, pendingUpload: Bool = false) {
        self.name = name
        self.folder = folder
        self.kind = kind
        self.date = date
        self.size = size
        self.etag = etag
        self.tag = tag
        self.model = model
        self.prompt = prompt
        self.categorized = categorized
        self.pendingUpload = pendingUpload
    }

    public var key: String { SmileMedia.key(folder, name) }
    public var id: String { key }
    public var isVideo: Bool { kind == .video }

    public static func key(_ folder: SmileFolder, _ name: String) -> String { "\(folder.rawValue)/\(name)" }

    /// Splits `ai/<name>` back into folder and name.
    public static func split(_ key: String) -> (folder: SmileFolder, name: String)? {
        guard let slash = key.firstIndex(of: "/"), let folder = SmileFolder(rawValue: String(key[..<slash])) else { return nil }
        let name = String(key[key.index(after: slash)...])
        return name.isEmpty ? nil : (folder, name)
    }

    /// "Photo", "Video" or "Short".
    public var kindLabel: String { folder == .tiky ? "Short" : (isVideo ? "Video" : "Photo") }
}

/// `GET /api/storage-info`.
public struct SmileStorage: Codable, Equatable, Sendable {
    public var usedBytes: Int64
    public var maxBytes: Int64
    public var remainingBytes: Int64

    public init(usedBytes: Int64, maxBytes: Int64, remainingBytes: Int64) {
        self.usedBytes = usedBytes
        self.maxBytes = maxBytes
        self.remainingBytes = remainingBytes
    }

    public var fraction: Double { maxBytes > 0 ? min(1, max(0, Double(usedBytes) / Double(maxBytes))) : 0 }
    /// The web's bar turns red above 90 %.
    public var nearlyFull: Bool { fraction > 0.9 }
}

/// `POST /api/upload` → `{ok, key, name, size}`.
public struct SmileUploadResult: Codable, Equatable, Sendable {
    public var key: String
    public var name: String
    public var size: Int64

    public init(key: String, name: String, size: Int64) {
        self.key = key
        self.name = name
        self.size = size
    }
}

/// What one pull read from the server. `favorites` is nil when the server has no favourites route (live, unpatched).
public struct SmileServerState: Sendable {
    public var gallery: [SmileMedia]
    public var shorts: [SmileMedia]
    public var promptsSupported: Bool
    public var favorites: Set<String>?
    public var storage: SmileStorage?

    public init(gallery: [SmileMedia], shorts: [SmileMedia], promptsSupported: Bool, favorites: Set<String>?, storage: SmileStorage?) {
        self.gallery = gallery
        self.shorts = shorts
        self.promptsSupported = promptsSupported
        self.favorites = favorites
        self.storage = storage
    }
}

/// File names as the server stores them (`upload.js`).
public enum SmileNames {
    /// The server's lists (`ai.js`, `tiky.js`).
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
    public static let videoExtensions: Set<String> = ["mp4", "webm", "mkv", "avi", "mov", "m4v", "flv", "wmv", "3gp", "ts", "mts"]
    /// Cloudflare's request body limit (Free/Pro plans): larger uploads never reach the function.
    public static let maxUploadBytes: Int64 = 100_000_000

    /// `<>:"/\|?*` and control characters become `_` like the server; a leading dot too (the lists hide those).
    public static func sanitize(_ name: String) -> String {
        var out = String(name.unicodeScalars.map { s -> Character in
            if s.value < 0x20 || "<>:\"/\\|?*".unicodeScalars.contains(s) { return "_" }
            return Character(s)
        })
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasPrefix(".") { out = "_" + out.dropFirst() }
        return out
    }

    public static func ext(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    public static func kind(_ name: String) -> SmileMediaKind? {
        let e = ext(name)
        if imageExtensions.contains(e) { return .image }
        if videoExtensions.contains(e) { return .video }
        return nil
    }

    /// Shorts take videos only; the gallery takes the server's image and video types.
    public static func accepts(_ name: String, folder: SmileFolder) -> Bool {
        switch kind(name) {
        case .video: return true
        case .image: return folder == .ai
        case nil: return false
        }
    }

    public static func mime(_ name: String) -> String {
        switch ext(name) {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "mkv": return "video/x-matroska"
        case "avi": return "video/x-msvideo"
        case "3gp": return "video/3gpp"
        default: return "application/octet-stream"
        }
    }

    /// `name.jpg` → `name-2.jpg`, `name-3.jpg`… until it is not taken.
    public static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let e = ext(name)
        let stem = e.isEmpty ? name : String(name.dropLast(e.count + 1))
        var n = 2
        while true {
            let candidate = e.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(name.suffix(e.count))"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }
}

public enum SmileFormat {
    /// The web's storage line: `used MB / max GB`.
    public static func storage(_ s: SmileStorage) -> String {
        let mb = Double(s.usedBytes) / 1_048_576
        let gb = Double(s.maxBytes) / 1_073_741_824
        // Past 1 GB the used part reads in GB too ("5.0 GB / 10.0 GB", not "5120 MB / 10.0 GB").
        let used = mb >= 1024 ? "\(String(format: "%.1f", mb / 1024)) GB" : "\(Int(mb.rounded())) MB"
        return "\(used) / \(String(format: "%.1f", gb)) GB"
    }

    /// R2 dates come from `toISOString()` (with milliseconds).
    public static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
