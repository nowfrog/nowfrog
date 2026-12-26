import Foundation

// What keeps a widget from ever going blank. The widget extension reads the app's files from the App Group; that read
// can fail (the phone not unlocked since it restarted, the App Group emptied by a reinstall until the app runs, a
// damaged file) or bring a file with nothing in it (the app wrote before its sections had loaded). The extension
// keeps its own copy of the last good files in its container (`WidgetFallback`), logs what went wrong
// (`WidgetDiagnostics`, shown in Settings › Diagnostics), downsamples every picture to the size it is drawn at
// (`WidgetImageSizing`), and the app reloads only the widgets whose file changed (`WidgetReloadPlan`).

// MARK: - Reading with a fallback

/// One read of a widget file.
public enum WidgetFileRead: Equatable, Sendable {
    case data(Data)
    /// No such file (never written, or the App Group was emptied).
    case missing
    /// The file is there but could not be read: protected until the first unlock, or an I/O error.
    case unreadable(String)
}

/// Where a widget's data came from.
public enum WidgetDataOrigin: String, Equatable, Sendable {
    /// The app's file in the App Group.
    case live
    /// The widget's own copy of the last good file.
    case cache
    /// Neither: the widget shows "Open nowfrog to refresh".
    case none
}

public struct WidgetResolved<Value: Sendable>: Sendable {
    public var value: Value?
    public var origin: WidgetDataOrigin
    /// The live file's bytes to keep as the widget's copy (nil: keep the copy as it is).
    public var cacheUpdate: Data?
    /// What went wrong, for the diagnostics log (nil when the live file was good).
    public var problem: String?
}

public enum WidgetFallback {
    /// How a value is judged: decoded (nil when damaged or a newer format), with something to show, and its time.
    public struct Codec<Value: Sendable>: Sendable {
        public var decode: @Sendable (Data) -> Value?
        public var hasContent: @Sendable (Value) -> Bool
        public var generatedAt: @Sendable (Value) -> Date

        public init(decode: @escaping @Sendable (Data) -> Value?, hasContent: @escaping @Sendable (Value) -> Bool,
                    generatedAt: @escaping @Sendable (Value) -> Date) {
            self.decode = decode
            self.hasContent = hasContent
            self.generatedAt = generatedAt
        }
    }

    public static let snapshot = Codec<WidgetSnapshot>(decode: { WidgetSnapshot.decode($0) }, hasContent: { $0.hasContent },
                                                       generatedAt: { $0.generatedAt })
    public static let sidecar = Codec<WidgetSidecar>(decode: { WidgetSidecar.decode($0) }, hasContent: { $0.hasContent },
                                                     generatedAt: { $0.generatedAt })

    /// The order: the live file when it reads and has content (and is not older than the copy); else the copy when it
    /// has content; else the live file even if empty (that is the truth: nothing to show); else the copy; else none.
    /// The copy is only ever replaced by a live file with content, never by an empty or unreadable one.
    public static func resolve<Value: Sendable>(live: WidgetFileRead, cache: WidgetFileRead, codec: Codec<Value>) -> WidgetResolved<Value> {
        var liveValue: Value?
        var liveData: Data?
        var problem: String?
        switch live {
        case .data(let d):
            liveData = d
            liveValue = codec.decode(d)
            if liveValue == nil { problem = "damaged or newer file (\(d.count) bytes)" }
        case .missing:
            problem = "missing"
        case .unreadable(let why):
            problem = "unreadable: \(why)"
        }
        var cacheValue: Value?
        var cacheData: Data?
        if case .data(let d) = cache {
            cacheData = d
            cacheValue = codec.decode(d)
        }
        let liveGood = liveValue.map(codec.hasContent) ?? false
        let cacheGood = cacheValue.map(codec.hasContent) ?? false

        if let lv = liveValue, liveGood {
            if let cv = cacheValue, cacheGood, codec.generatedAt(cv) > codec.generatedAt(lv) {
                return WidgetResolved(value: cv, origin: .cache, cacheUpdate: nil, problem: "live file older than the widget's copy")
            }
            return WidgetResolved(value: lv, origin: .live, cacheUpdate: liveData == cacheData ? nil : liveData, problem: nil)
        }
        if let cv = cacheValue, cacheGood {
            return WidgetResolved(value: cv, origin: .cache, cacheUpdate: nil, problem: problem ?? "live file empty")
        }
        if let lv = liveValue {
            return WidgetResolved(value: lv, origin: .live, cacheUpdate: nil, problem: nil)
        }
        if let cv = cacheValue {
            return WidgetResolved(value: cv, origin: .cache, cacheUpdate: nil, problem: problem)
        }
        return WidgetResolved(value: nil, origin: .none, cacheUpdate: nil, problem: problem)
    }

    /// When a timeline built from a fallback should be asked for again: soon enough to pick up the app's file once
    /// the phone is unlocked or the app has run, not so often that the day's reload budget goes.
    public static let retryAfter: TimeInterval = 30 * 60
    /// With no data at all.
    public static let retryEmptyAfter: TimeInterval = 15 * 60
    /// Past the days the snapshot covers: only the app can bring new data.
    public static let retryBeyondCoverageAfter: TimeInterval = 3 * 3600
}

extension WidgetSidecar {
    /// Anything to show beyond the empty defaults.
    public var hasContent: Bool {
        life != nil || timeSpent != nil || remindersDone > 0 || !releases.isEmpty || nowPlaying != nil
            || lastPlayed != nil || !backlog.isEmpty || !ticker.isEmpty || !shelf.isEmpty || !cinemas.films.isEmpty
            || musicShelf != nil
    }
}

// MARK: - Diagnostics

/// The widgets' log in the App Group (`Widgets/diagnostics.log`): one line per event (a file that would not read, a
/// fallback used, a memory warning), newest last, at most `maxLines`. The extension appends; Settings › Diagnostics
/// shows it. No content ever goes in: only what happened and sizes.
public enum WidgetDiagnostics {
    public static let fileName = "diagnostics.log"
    public static let maxLines = 300

    public static func line(_ message: String, source: String, at date: Date) -> String {
        let clean = message.replacingOccurrences(of: "\n", with: " ")
        return "\(stamp(date)) [\(source)] \(clean)"
    }

    /// The log with `line` added and the oldest lines dropped beyond `maxLines`.
    public static func appending(_ line: String, to existing: String, maxLines: Int = WidgetDiagnostics.maxLines) -> String {
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Appends to the file (created when missing). Best effort: a log never makes anything fail.
    public static func append(_ message: String, source: String, at date: Date = Date(), to url: URL) {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let out = appending(line(message, source: source, at: date), to: existing)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(out.utf8).write(to: url, options: WidgetFileProtection.data)
    }

    /// Newest first.
    public static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init).reversed()
    }

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }
}

// MARK: - Pictures

/// The pixel size to decode a widget picture at: what fills its frame on screen, never more than the file has.
public enum WidgetImageSizing {
    /// Never decode larger than this on the long side, whatever the frame (a 4×6 page is ~1100 px wide at 3×).
    public static let maxPixels = 1200
    /// A blurred background needs very few pixels.
    public static let blurredPixels = 96
    /// Below this much free memory the widget draws title tiles instead of decoding pictures (iOS ends an extension
    /// over its ~30 MB limit, and the widget then goes blank).
    public static let minFreeBytes = 6 * 1024 * 1024
    /// The decoded pictures the extension keeps between entries.
    public static let cacheBytes = 8 * 1024 * 1024
    public static let cacheCount = 24

    /// The long side to ask ImageIO for so a `scaledToFill` picture of `image` pixels covers `frame` points at
    /// `scale`: the frame's covering factor applied to the picture, rounded up to a multiple of 32 (so near sizes
    /// share a cache entry), capped by the picture's own size and `maxPixels`.
    public static func fillMaxPixel(image width: Int, _ height: Int, frame w: Double, _ h: Double, scale: Double) -> Int {
        let long = max(width, height)
        guard width > 0, height > 0, w > 0, h > 0, scale > 0 else { return min(long, maxPixels) }
        let factor = max(w * scale / Double(width), h * scale / Double(height))
        let needed = Double(long) * factor
        let rounded = Int((needed / 32).rounded(.up)) * 32
        return max(1, min(long, maxPixels, rounded))
    }

    /// Bytes a decoded picture of that long side takes at most (RGBA, square).
    public static func cost(maxPixel: Int) -> Int { maxPixel * maxPixel * 4 }

    /// Bytes a picture of `width` × `height` pixels takes decoded with its long side at most `maxPixel` (RGBA, its own
    /// proportions: a 2:3 poster is two thirds of the square).
    public static func cost(maxPixel: Int, width: Int, height: Int) -> Int {
        let long = max(width, height)
        guard width > 0, height > 0 else { return cost(maxPixel: maxPixel) }
        let factor = min(1, Double(maxPixel) / Double(long))
        let w = Int((Double(width) * factor).rounded(.up)), h = Int((Double(height) * factor).rounded(.up))
        return w * h * 4
    }

    /// Whether a picture costing `cost` bytes may be decoded with `free` bytes left before iOS ends the extension
    /// (0: the system gives no figure, as in the simulator, and there is no limit to keep to).
    public static func canDecode(free: Int, cost: Int) -> Bool {
        free <= 0 || free >= minFreeBytes + cost
    }
}

// MARK: - Reloads

/// Which widget kinds to reload for a change, so a change to one file does not spend every widget's reload budget.
public enum WidgetReloadPlan {
    /// The files a widget reads.
    public enum File: Hashable, Sendable {
        case snapshot, sidecar
    }

    /// The newer kinds (`NewKind` in the extension): they read the snapshot and the sidecar.
    public static let bothFilesKinds: Set<String> = Set([
        "now", "life", "timeSpent", "poster", "frog", "tapCounters", "nowPlaying", "ticker", "shelf", "wheel",
        "lockLife", "lockTime", "lockEvent",
    ].map { "com.nowfrog.widgets." + $0 })
    /// The music kinds read the sidecar only.
    public static let musicPrefix = "com.nowfrog.widgets.music."
    /// What a track change or a play/pause reloads.
    public static let musicStateKinds: Set<String> = ["com.nowfrog.widgets.nowPlaying", "com.nowfrog.widgets.music.lock"]

    public static func files(of kind: String) -> Set<File> {
        if kind.hasPrefix(musicPrefix) { return [.sidecar] }
        if bothFilesKinds.contains(kind) { return [.snapshot, .sidecar] }
        if kind.hasPrefix("com.nowfrog.widgets.") { return [.snapshot] }
        return [.snapshot, .sidecar]
    }

    /// The installed kinds to reload: those reading a changed file; for a music-state-only change, the music state
    /// kinds only.
    public static func kinds(installed: Set<String>, changed: Set<File>, musicStateOnly: Bool = false) -> Set<String> {
        if musicStateOnly && changed == [.sidecar] { return installed.intersection(musicStateKinds) }
        return installed.filter { !files(of: $0).isDisjoint(with: changed) }
    }
}
