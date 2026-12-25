import Foundation
import Testing
@testable import NowfrogCore

/// The R2 bucket's usage (GET /usage on the nowfrog Worker), as Settings › nowfrog draws it.
@Suite struct StorageUsageTests {
    static let gib = 1_073_741_824

    let json = """
    {"usedBytes":1610612736,"limitBytes":10737418240,"objects":2656,
     "components":[{"id":"backup","bytes":536870912,"objects":2000},{"id":"photos","bytes":805306368,"objects":300},
                   {"id":"music","bytes":268435456,"objects":40},{"id":"saved","bytes":0,"objects":0},
                   {"id":"presence","bytes":0,"objects":0},{"id":"social","bytes":0,"objects":0},
                   {"id":"other","bytes":0,"objects":316},{"id":"future","bytes":0,"objects":0}],
     "backup":{"files":1900,"bytes":500000000,"versions":{"bytes":36870912,"objects":100,"days":4}},
     "photos":{"packs":{"bytes":800000000,"objects":250},"index":{"bytes":5306368,"objects":50}},
     "measuredAt":"2026-12-25T10:00:00.000Z"}
    """

    func usage() throws -> StorageUsage {
        try JSONDecoder().decode(StorageUsage.self, from: Data(json.utf8))
    }

    @Test func decodesTheWorkersAnswer() throws {
        let u = try usage()
        #expect(u.usedBytes == 3 * Self.gib / 2)
        #expect(u.limitBytes == 10 * Self.gib)
        #expect(u.backup.versions.days == 4)
        #expect(u.photos.packs.objects == 250)
    }

    @Test func freeSpaceAndFraction() throws {
        let u = try usage()
        #expect(u.freeBytes == 10 * Self.gib - 3 * Self.gib / 2)
        #expect(abs(u.usedFraction - 0.15) < 1e-9)
        // an older Worker, or one without the account's figures: nowfrog's bucket only, and it says so
        #expect(u.summaryLine == "nowfrog uses 1.5 GB of 10 GB · other buckets unknown")
        #expect(u.accountNote == "Other buckets unknown: this server does not report them yet.")
    }

    func withAccount(_ status: String = "ok", message: String? = nil) throws -> StorageUsage {
        var u = try usage()
        u.bucket = "nowfrog-backup"
        u.account = StorageUsage.Account(status: status, buckets: status == "ok" ? [
            .init(name: "nowfrog-backup", bytes: 900_000_000, objects: 2600),
            .init(name: "smile-ai", bytes: 2 * Self.gib, objects: 900),
            .init(name: "empty", bytes: 0, objects: 0),
            .init(name: "exploreit", bytes: Self.gib / 2, objects: 70),
        ] : nil, measuredAt: status == "ok" ? "2026-12-25T09:10:00Z" : nil, message: message)
        u.accountUsedBytes = status == "ok" ? u.usedBytes + 2 * Self.gib + Self.gib / 2 : nil
        return u
    }

    @Test func theWholeAccountCountsAgainstTheFreeTier() throws {
        let u = try withAccount()
        #expect(u.accountKnown)
        #expect(u.totalUsedBytes == 4 * Self.gib)
        #expect(u.freeBytes == 6 * Self.gib)
        #expect(abs(u.usedFraction - 0.4) < 1e-9)
        #expect(u.summaryLine == "4 GB of 10 GB used · 6 GB free")
        #expect(u.accountNote == nil)
        #expect(u.accountMeasuredAt == Date(timeIntervalSince1970: 1_798_189_800))
    }

    @Test func otherBucketsFollowNowfrogsComponentsBiggestFirst() throws {
        let u = try withAccount()
        #expect(u.segments.map(\.id) == ["backup", "photos", "music", "bucket:smile-ai", "bucket:exploreit"])
        #expect(u.segments.map(\.name).suffix(2) == ["SmileAI", "ExploreIT"])
        #expect(abs(u.segments[3].fraction - 0.2) < 1e-9)
        #expect(u.bucketRows.map(\.name) == ["SmileAI", "ExploreIT"])
        #expect(u.bucketRows[0].size == "2 GB")
        #expect(u.bucketRows[0].detail == "900 files")
    }

    @Test func aTokenWithoutTheRightPermissionFallsBackToNowfrogsBucket() throws {
        let u = try withAccount("missing-permission", message: "The Worker's CF_ANALYTICS_TOKEN cannot read R2 analytics.")
        #expect(!u.accountKnown)
        #expect(u.otherBuckets.isEmpty)
        #expect(u.totalUsedBytes == u.usedBytes)
        #expect(u.segments.map(\.id) == ["backup", "photos", "music"])
        #expect(u.accountNote == "Other buckets unknown: The Worker's CF_ANALYTICS_TOKEN cannot read R2 analytics.")
        #expect(u.accountMeasuredAt == nil)
    }

    @Test func bucketNames() {
        #expect(StorageUsage.bucketName("smile-ai") == "SmileAI")
        #expect(StorageUsage.bucketName("exploreit-photos") == "ExploreIT")
        #expect(StorageUsage.bucketName("something-else") == "something-else")
        #expect(StorageUsage.bucketName("halffrog-assets") == "HalfFrog")
        #expect(StorageUsage.bucketName("inventario-miniature") == "FrogShop")
        #expect(StorageUsage.bucketName("post-scheduler-media") == "BufferBuddy")
    }

    @Test func overTheLimitIsAFullBarAndNoFreeSpace() throws {
        var u = try usage()
        u.usedBytes = 12 * Self.gib
        #expect(u.freeBytes == 0)
        #expect(u.usedFraction == 1)
    }

    @Test func segmentsInOrderOnlyWhatTakesSpaceAndNeverPastTheEnd() throws {
        var u = try usage()
        #expect(u.segments.map(\.id) == ["backup", "photos", "music"])
        #expect(abs(u.segments[1].fraction - 0.075) < 1e-9)
        // over the limit: the segments are scaled to fill the bar exactly
        u.limitBytes = Self.gib
        let total = u.segments.reduce(0) { $0 + $1.fraction }
        #expect(abs(total - 1) < 1e-9)
    }

    @Test func rowsNameEveryKnownComponentWithItsDetail() throws {
        let rows = try usage().rows
        #expect(rows.map(\.name) == ["Phone backup", "Photos", "Music", "Saved", "Presence", "Social", "Other"])
        let backup = rows[0]
        #expect(backup.size == "512 MB")
        #expect(backup.detail == "1,900 files · 100 older copies from 4 days")
        #expect(rows[1].detail == "Thumbnails 763 MB · index 5.1 MB")
        #expect(rows[2].detail == "40 files")
        #expect(rows[6].detail == "316 files")
        #expect(rows[3].detail == nil)
    }

    @Test func binaryUnitsLikeCloudflare() {
        #expect(StorageUsage.format(0) == "0 KB")
        #expect(StorageUsage.format(1536) == "2 KB")
        #expect(StorageUsage.format(5 * 1_048_576 + 104_858) == "5.1 MB")
        #expect(StorageUsage.format(10 * Self.gib) == "10 GB")
        #expect(StorageUsage.format(Self.gib + Self.gib / 10) == "1.1 GB")
    }
}

/// "1.0.0 (55)" from the bundle, for Settings › About.
@Suite struct AppVersionTests {
    @Test func versionAndBuild() {
        #expect(NowfrogCore.versionLabel(["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "55"]) == "1.0.0 (55)")
    }

    @Test func missingParts() {
        #expect(NowfrogCore.versionLabel(["CFBundleShortVersionString": "1.0.0"]) == "1.0.0")
        #expect(NowfrogCore.versionLabel(["CFBundleVersion": "55"]) == "? (55)")
        #expect(NowfrogCore.versionLabel(nil) == "?")
    }
}
