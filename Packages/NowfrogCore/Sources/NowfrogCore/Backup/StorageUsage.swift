import Foundation

/// What each part of nowfrog keeps in the R2 bucket (GET /usage on the nowfrog Worker, worker/src/usage.ts), plus the
/// account's other buckets (SmileAI…: R2's 10 GB free tier is for the whole account), drawn in Settings › nowfrog as one
/// bar against the limit: nowfrog's components, then one segment per other bucket, then the free space.
public struct StorageUsage: Codable, Equatable, Sendable {
    public struct Count: Codable, Equatable, Sendable {
        public var bytes: Int
        public var objects: Int
    }

    public struct Component: Codable, Equatable, Sendable {
        public var id: String
        public var bytes: Int
        public var objects: Int
    }

    public struct Versions: Codable, Equatable, Sendable {
        public var bytes: Int
        public var objects: Int
        public var days: Int
    }

    /// The phone's backup: mirrored files, and the copies the Worker keeps of deleted ones.
    public struct Backup: Codable, Equatable, Sendable {
        public var files: Int
        public var bytes: Int
        public var versions: Versions
    }

    /// Thumbnail packs and the search index; full photos are never uploaded.
    public struct Photos: Codable, Equatable, Sendable {
        public var packs: Count
        public var index: Count
    }

    public struct AccountBucket: Codable, Equatable, Sendable {
        public var name: String
        public var bytes: Int
        public var objects: Int
    }

    /// The account's buckets from Cloudflare's analytics (up to about an hour late), or why they are not known
    /// (`status` "missing-permission", "not-configured", "unavailable", with `message`).
    public struct Account: Codable, Equatable, Sendable {
        public var status: String
        public var buckets: [AccountBucket]?
        public var measuredAt: String?
        public var message: String?
    }

    /// This bucket (nowfrog's) only.
    public var usedBytes: Int
    public var limitBytes: Int
    public var objects: Int
    public var components: [Component]
    public var backup: Backup
    public var photos: Photos
    public var measuredAt: String
    /// This bucket's name in `account.buckets`.
    public var bucket: String?
    public var account: Account?
    /// This bucket as listed now plus the other buckets' readings; nil when the other buckets are unknown.
    public var accountUsedBytes: Int?

    /// The other buckets are known: the bar and the free space are the account's.
    public var accountKnown: Bool { account?.status == "ok" && accountUsedBytes != nil }

    /// The account's other buckets that take space, biggest first.
    public var otherBuckets: [AccountBucket] {
        guard accountKnown else { return [] }
        return (account?.buckets ?? []).filter { $0.name != bucket && $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }

    /// What counts against the limit: the whole account when known, else nowfrog's bucket.
    public var totalUsedBytes: Int { accountKnown ? (accountUsedBytes ?? usedBytes) : usedBytes }

    public var freeBytes: Int { max(0, limitBytes - totalUsedBytes) }

    public var usedFraction: Double {
        guard limitBytes > 0 else { return 1 }
        return min(1, Double(totalUsedBytes) / Double(limitBytes))
    }

    /// "1.5 GB of 10 GB used · 8.5 GB free", or nowfrog's part only when the other buckets are unknown.
    public var summaryLine: String {
        if accountKnown {
            return "\(Self.format(totalUsedBytes)) of \(Self.format(limitBytes)) used · \(Self.format(freeBytes)) free"
        }
        return "nowfrog uses \(Self.format(usedBytes)) of \(Self.format(limitBytes)) · other buckets unknown"
    }

    /// Why the other buckets are unknown (nil when known).
    public var accountNote: String? {
        guard !accountKnown else { return nil }
        return "Other buckets unknown: " + (account?.message ?? "this server does not report them yet.")
    }

    /// When Cloudflare last measured the other buckets.
    public var accountMeasuredAt: Date? {
        guard accountKnown, let s = account?.measuredAt else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "SmileAI" for "smile-ai": the names Andrea's other apps go by.
    public static func bucketName(_ raw: String) -> String {
        let key = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        let known = ["smileai": "SmileAI", "exploreit": "ExploreIT", "frogshop": "FrogShop", "halffrog": "HalfFrog",
                     "bufferbuddy": "BufferBuddy", "tvfrog": "TVfrog", "bookfrog": "BookFrog", "nowmovies": "NowMovies",
                     // FrogShop's thumbnails, BufferBuddy's (the Social queue's) media
                     "inventario": "FrogShop", "postscheduler": "BufferBuddy"]
        for (k, v) in known where key.hasPrefix(k) { return v }
        return raw
    }

    // MARK: Bar and rows

    /// The components the app knows, in the bar's order.
    public static let known: [(id: String, name: String)] = [
        ("backup", "Phone backup"), ("photos", "Photos"), ("music", "Music"), ("saved", "Saved"),
        ("presence", "Presence"), ("social", "Social"), ("other", "Other"),
    ]

    public struct Segment: Equatable, Sendable {
        public var id: String
        public var name: String
        /// Of the bar's full width; together never more than 1.
        public var fraction: Double
    }

    /// One segment per nowfrog component that takes space, then one per other bucket (id "bucket:<name>"); the rest
    /// of the bar is the free space. Over the limit, they are scaled to fill the bar exactly.
    public var segments: [Segment] {
        var sizes: [(id: String, name: String, bytes: Int)] = Self.known.map { ($0.id, $0.name, bytes(of: $0.id)) }
        sizes += otherBuckets.map { ("bucket:" + $0.name, Self.bucketName($0.name), $0.bytes) }
        sizes = sizes.filter { $0.bytes > 0 }
        let whole = max(Double(limitBytes), Double(sizes.reduce(0) { $0 + $1.bytes }))
        guard whole > 0 else { return [] }
        return sizes.map { Segment(id: $0.id, name: $0.name, fraction: Double($0.bytes) / whole) }
    }

    /// The other buckets as rows (after nowfrog's).
    public var bucketRows: [Row] {
        otherBuckets.map { b in
            Row(id: "bucket:" + b.name, name: Self.bucketName(b.name), size: Self.format(b.bytes),
                detail: b.objects > 0 ? Self.files(b.objects) : nil)
        }
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var size: String
        public var detail: String?

        public init(id: String, name: String, size: String, detail: String?) {
            self.id = id
            self.name = name
            self.size = size
            self.detail = detail
        }
    }

    /// Every known component, in order, with its size and what it holds.
    public var rows: [Row] {
        Self.known.map { k in
            Row(id: k.id, name: k.name, size: Self.format(bytes(of: k.id)), detail: detail(of: k.id))
        }
    }

    private func component(_ id: String) -> Component? { components.first { $0.id == id } }

    /// Components the app does not know yet (a newer Worker) count as Other.
    private func bytes(of id: String) -> Int {
        if id == "other" {
            let knownIDs = Set(Self.known.map(\.id)).subtracting(["other"])
            return components.filter { !knownIDs.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        }
        return component(id)?.bytes ?? 0
    }

    private func objects(of id: String) -> Int {
        if id == "other" {
            let knownIDs = Set(Self.known.map(\.id)).subtracting(["other"])
            return components.filter { !knownIDs.contains($0.id) }.reduce(0) { $0 + $1.objects }
        }
        return component(id)?.objects ?? 0
    }

    private func detail(of id: String) -> String? {
        switch id {
        case "backup":
            guard backup.files > 0 || backup.versions.objects > 0 else { return nil }
            var line = Self.files(backup.files)
            let v = backup.versions
            if v.objects > 0 {
                line += " · \(Self.grouped(v.objects)) older cop\(v.objects == 1 ? "y" : "ies") from \(v.days) day\(v.days == 1 ? "" : "s")"
            }
            return line
        case "photos":
            guard photos.packs.objects + photos.index.objects > 0 else { return nil }
            return "Thumbnails \(Self.format(photos.packs.bytes)) · index \(Self.format(photos.index.bytes))"
        default:
            let n = objects(of: id)
            return n > 0 ? Self.files(n) : nil
        }
    }

    private static func files(_ n: Int) -> String { "\(grouped(n)) file\(n == 1 ? "" : "s")" }

    /// 1,900: the same on every device and in tests.
    static func grouped(_ n: Int) -> String {
        let digits = Array(String(abs(n)))
        var out = ""
        for (i, d) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out += "," }
            out.append(d)
        }
        return (n < 0 ? "-" : "") + out
    }

    /// Binary units, as Cloudflare counts R2 (its 10 GB free tier is 10 × 2^30 bytes).
    public static func format(_ bytes: Int) -> String {
        let b = Double(max(0, bytes))
        let mib = 1_048_576.0, gib = 1_073_741_824.0
        if b < mib { return "\(Int((b / 1024).rounded())) KB" }
        if b < gib {
            let m = b / mib
            return m < 10 ? String(format: "%.1f MB", m) : "\(Int(m.rounded())) MB"
        }
        let g = String(format: "%.1f", b / gib)
        return (g.hasSuffix(".0") ? String(g.dropLast(2)) : g) + " GB"
    }
}
