import XCTest
@testable import NowfrogCore

/// The idempotent operations the app queues offline and `ops.php` applies on the server (same rules on both sides).
final class TVOpTests: XCTestCase {
    func base() throws -> TVDocument { try TVDocument.decode(Data(TVDocumentTests.sample.utf8)) }

    func snapshot(_ id: ShowID, _ name: String, added: String? = nil) -> ShowSnapshot {
        var s = ShowSnapshot(id: id, name: name)
        s.addedDate = added
        return s
    }

    func testWatchSetsOnlyMissingKeysAndKeepsExistingValues() throws {
        var d = try base()
        d.apply(.watch(show: .number(4), episodes: [EpisodeKey(season: 1, number: 1), EpisodeKey(season: 2, number: 1)],
                       at: "2026-12-10T08:00:00Z"), today: "2026-12-10")
        XCTAssertEqual(d.watched["4"]?["1-1"], .stamp("2017-07-30"))
        XCTAssertEqual(d.watched["4"]?["2-1"], .stamp("2026-12-10T08:00:00Z"))
        d.apply(.watch(show: .number(99), episodes: [EpisodeKey(season: 1, number: 1)], at: nil), today: "2026-12-10")
        XCTAssertEqual(d.watched["99"]?["1-1"], .flag)
    }

    func testUnwatchRemovesKeysAndEmptyShows() throws {
        var d = try base()
        d.apply(.unwatch(show: .string("al-1111"), episodes: [EpisodeKey(season: 1, number: 1), EpisodeKey(season: 1, number: 2)]),
                today: "2026-12-10")
        XCTAssertNil(d.watched["al-1111"])
        d.apply(.unwatch(show: .number(4), episodes: [EpisodeKey(season: 1, number: 2)]), today: "2026-12-10")
        XCTAssertEqual(d.watchedKeys(.number(4)), ["1-1", "1-3"])
    }

    func testFollowIsASet() throws {
        var d = try base()
        d.apply(.follow(.number(64501)), today: "x")
        XCTAssertEqual(d.followed.count, 2)
        d.apply(.follow(.number(5)), today: "x")
        XCTAssertEqual(d.followed.last, .number(5))
        d.apply(.unfollow(.string("64501")), today: "x")
        XCTAssertEqual(d.followed, [.string("al-1401"), .number(5)])
        XCTAssertTrue(d.isFollowed(.number(5)))
    }

    func testListOperations() throws {
        var d = try base()
        d.apply(.listAdd(list: "Seen", show: .number(4)), today: "x")
        XCTAssertEqual(d.lists["Seen"]?.count, 3)
        d.apply(.listAdd(list: "Seen", show: .number(7)), today: "x")
        XCTAssertEqual(d.lists["Seen"]?.last, .number(7))
        d.apply(.listRemove(list: "Seen", show: .number(169)), today: "x")
        XCTAssertEqual(d.lists["Seen"], [.number(4), .string("al-1111"), .number(7)])
        // Adding to a list that is gone (deleted elsewhere) brings it back at the end.
        d.apply(.listAdd(list: "Later", show: .number(1)), today: "x")
        XCTAssertEqual(d.listOrder.last, "Later")
        d.apply(.listCreate("Later"), today: "x")
        XCTAssertEqual(d.lists["Later"], [.number(1)])
        d.apply(.listDelete("Later"), today: "x")
        XCTAssertNil(d.lists["Later"])
        XCTAssertFalse(d.listOrder.contains("Later"))
        XCTAssertEqual(d.lists(containing: .number(4)), ["Seen", "My Picks"])
    }

    func testUpsertKeepsTheFirstAddedDate() throws {
        var d = try base()
        var fresh = snapshot(.number(4), "Renamed")
        fresh.extra = [:]
        d.apply(.upsertShow(fresh), today: "2026-12-10")
        XCTAssertEqual(d.shows["4"]?.name, "Renamed")
        XCTAssertEqual(d.shows["4"]?.addedDate, "2026-01-02")
        // Fields the app does not know survive a refresh.
        XCTAssertEqual(d.shows["4"]?.extra["futureField"], .object(["x": .int(1)]))
        d.apply(.upsertShow(snapshot(.number(8), "New")), today: "2026-12-10")
        XCTAssertEqual(d.shows["8"]?.addedDate, "2026-12-10")
    }

    func testPruneOnlyRemovesOrphans() throws {
        var d = try base()
        d.apply(.upsertShow(snapshot(.number(8), "Orphan")), today: "2026-12-10")
        d.apply(.pruneShow(.number(8)), today: "x")
        XCTAssertNil(d.shows["8"])
        d.apply(.pruneShow(.number(4)), today: "x")
        XCTAssertNotNil(d.shows["4"])
        XCTAssertEqual(d.orphanShowKeys, [])
    }

    func testOpsEncodeLikeTheServerExpects() throws {
        let batch = TVOpBatch(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, createdAt: Date(timeIntervalSince1970: 0),
                              ops: [.watch(show: .number(4), episodes: [EpisodeKey(season: 1, number: 2)], at: nil),
                                    .listAdd(list: "Seen", show: .string("al-1")),
                                    .upsertShow(snapshot(.number(4), "X"))])
        let data = try JSONFileStore.makeEncoder().encode(batch)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["opId"] as? String, "00000000-0000-0000-0000-000000000001")
        let ops = try XCTUnwrap(obj["ops"] as? [[String: Any]])
        XCTAssertEqual(ops[0]["type"] as? String, "watch")
        XCTAssertEqual(ops[0]["showId"] as? Int, 4)
        XCTAssertEqual(ops[0]["episodes"] as? [String], ["1-2"])
        XCTAssertTrue(ops[0]["at"] is NSNull)
        XCTAssertEqual(ops[1]["showId"] as? String, "al-1")
        XCTAssertEqual(ops[1]["list"] as? String, "Seen")
        XCTAssertEqual((ops[2]["show"] as? [String: Any])?["name"] as? String, "X")
        let back = try JSONFileStore.makeDecoder().decode(TVOpBatch.self, from: data)
        XCTAssertEqual(back, batch)
    }
}
