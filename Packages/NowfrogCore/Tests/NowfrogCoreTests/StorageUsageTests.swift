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
        #expect(u.summaryLine == "1.5 GB of 10 GB used · 8.5 GB free")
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
