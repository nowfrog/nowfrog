import Foundation

/// What each part of nowfrog keeps in the R2 bucket (GET /usage on the nowfrog Worker, worker/src/usage.ts), drawn in
/// Settings › nowfrog as a bar against the limit (R2's free tier unless the Worker says otherwise).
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

    public var usedBytes: Int
    public var limitBytes: Int
    public var objects: Int
    public var components: [Component]
    public var backup: Backup
    public var photos: Photos
    public var measuredAt: String

    public var freeBytes: Int { max(0, limitBytes - usedBytes) }

    public var usedFraction: Double {
        guard limitBytes > 0 else { return 1 }
        return min(1, Double(usedBytes) / Double(limitBytes))
    }

    /// "1.5 GB of 10 GB used · 8.5 GB free"
    public var summaryLine: String {
        "\(Self.format(usedBytes)) of \(Self.format(limitBytes)) used · \(Self.format(freeBytes)) free"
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

    /// One segment per known component that takes space. Over the limit, they are scaled to fill the bar exactly.
    public var segments: [Segment] {
        let sizes = Self.known.map { k in (k, bytes(of: k.id)) }.filter { $0.1 > 0 }
        let whole = max(Double(limitBytes), Double(sizes.reduce(0) { $0 + $1.1 }))
        guard whole > 0 else { return [] }
        return sizes.map { Segment(id: $0.0.id, name: $0.0.name, fraction: Double($0.1) / whole) }
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var size: String
        public var detail: String?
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
