import Foundation

/// The R2 storage of the whole Cloudflare account, from the nowfrog Worker (`GET /storage`): the free tier's 10 GB
/// are shared by every bucket (SmileAI, the nowfrog backups, ExploreIT, HalfFrog…), so SmileAI shows this total.
/// Cloudflare updates the figures with a delay (tens of minutes).
public struct CloudStorage: Codable, Equatable, Sendable {
    public struct Bucket: Codable, Equatable, Sendable {
        public var name: String
        public var bytes: Int64

        public init(name: String, bytes: Int64) {
            self.name = name
            self.bytes = bytes
        }

        /// What the bucket holds, in words; unknown buckets keep their name.
        public var label: String {
            switch name {
            case "smile-ai": "SmileAI"
            case "nowfrog-backup": "nowfrog backup and photo thumbnails"
            case "exploreit-photos": "ExploreIT"
            case "halffrog-assets": "HalfFrog"
            case "post-scheduler-media": "Social"
            case "inventario-miniature": "FrogShop"
            default: name
            }
        }
    }

    public var usedBytes: Int64
    public var maxBytes: Int64
    /// Biggest first.
    public var buckets: [Bucket]
    /// ISO 8601: the newest reading.
    public var measuredAt: String?

    public init(usedBytes: Int64, maxBytes: Int64, buckets: [Bucket], measuredAt: String? = nil) {
        self.usedBytes = usedBytes
        self.maxBytes = maxBytes
        self.buckets = buckets
        self.measuredAt = measuredAt
    }

    /// SmileAI's bucket.
    public var smileBytes: Int64 { buckets.first { $0.name == "smile-ai" }?.bytes ?? 0 }
    /// Every other app's buckets.
    public var otherBytes: Int64 { max(0, usedBytes - smileBytes) }
    public var freeBytes: Int64 { max(0, maxBytes - usedBytes) }

    /// "SmileAI 2.6 GB · Other apps 2.7 GB · 4.7 GB free".
    public var summary: String {
        "SmileAI \(Self.size(smileBytes)) · Other apps \(Self.size(otherBytes)) · \(Self.size(freeBytes)) free"
    }

    /// GB with one decimal from 1 GB, else MB (GB of 1,073,741,824 bytes, as Cloudflare counts).
    public static func size(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb.rounded())) MB"
    }

    /// The same figures as SmileAI's own storage, for its bar.
    public var asSmile: SmileStorage {
        SmileStorage(usedBytes: usedBytes, maxBytes: maxBytes, remainingBytes: max(0, maxBytes - usedBytes))
    }
}
