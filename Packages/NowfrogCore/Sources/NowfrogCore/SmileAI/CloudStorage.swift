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

    /// The same figures as SmileAI's own storage, for its bar.
    public var asSmile: SmileStorage {
        SmileStorage(usedBytes: usedBytes, maxBytes: maxBytes, remainingBytes: max(0, maxBytes - usedBytes))
    }
}
