import XCTest
@testable import NowfrogCore

final class ExploreModelTests: XCTestCase {
    func p(_ id: String, _ tags: String = "", rating: Int = 0, ts: Int64 = 0, created: Int64? = nil) -> ExplorePhoto {
        ExplorePhoto(id: id, filename: "\(id).jpg", hashtags: tags, rating: rating, timestamp: ts, createdAt: created)
    }

    // MARK: Decoding

    func testDecodesTheWorkersPhotoRows() throws {
        let json = ##"[{"id":"a","filename":"a.JPG","hashtags":"#Sea #sun","rating":5,"timestamp":1700000000000},"##
            + #"{"id":"b","filename":"b.png","hashtags":null,"rating":"3","timestamp":1.7e12,"created_at":1600000000000}]"#
        let photos = try JSONDecoder().decode([ExplorePhoto].self, from: Data(json.utf8))
        XCTAssertEqual(photos.count, 2)
        XCTAssertEqual(photos[0].hashtags, "#Sea #sun")
        XCTAssertTrue(photos[0].liked)
        XCTAssertNil(photos[0].createdAt)
        XCTAssertEqual(photos[0].sortDate, 1_700_000_000_000)
        XCTAssertEqual(photos[1].hashtags, "")
        XCTAssertEqual(photos[1].rating, 3)
        XCTAssertFalse(photos[1].liked, "legacy ratings 1-4 are not liked (B25)")
        XCTAssertEqual(photos[1].timestamp, 1_700_000_000_000)
        XCTAssertEqual(photos[1].sortDate, 1_600_000_000_000, "created_at (patched Worker) wins over timestamp (B3)")
        XCTAssertFalse(photos[1].pendingUpload)
    }

    func testMirrorRoundTripKeepsLocalFlags() throws {
        var photo = p("x", "#a", rating: 5, ts: 9, created: 7)
        photo.pendingUpload = true
        let data = try JSONFileStore.makeEncoder().encode([photo])
        let back = try JSONFileStore.makeDecoder().decode([ExplorePhoto].self, from: data)
        XCTAssertEqual(back, [photo])
    }

    // MARK: Tags

    func testParsesTagsLikeTheServer() {
        XCTAssertEqual(ExploreTags.parse("#Sea  #sun,beach ,, #sea"), ["sea", "sun", "beach"])
        XCTAssertEqual(ExploreTags.parse(nil), [])
        XCTAssertEqual(ExploreTags.parse("   "), [])
    }

    func testNormalisesEditorInputLikeTheWeb() {
        XCTAssertEqual(ExploreTags.normalize("nature, #Beautiful  sky"), "#nature #beautiful #sky")
        XCTAssertEqual(ExploreTags.normalize(" , "), "")
        XCTAssertEqual(ExploreTags.normalize("#a #a b"), "#a #b")
    }

    func testTagSummariesCountEveryPhotoAndPreviewTheNewest() {
        let photos = [p("1", "#b #a", ts: 1), p("2", "#a", ts: 4), p("3", "#a", ts: 3), p("4", "#a", ts: 2), p("5", "", ts: 9)]
        let tags = ExploreTags.summaries(photos)
        XCTAssertEqual(tags.map(\.name), ["a", "b"])
        XCTAssertEqual(tags[0].count, 4)
        XCTAssertEqual(tags[0].previews.map(\.id), ["2", "3", "4"])
        XCTAssertEqual(tags[1].count, 1)
    }

    // MARK: Order

    func testShuffleScoreMatchesTheWebsFNVHash() {
        // Values computed with the PWA's utils/shuffle.ts scoreOf().
        XCTAssertEqual(ExploreOrder.score("a1", seed: 1), 837_668_803)
        XCTAssertEqual(ExploreOrder.score("e5", seed: 12345), 752_337_459)
        XCTAssertEqual(ExploreOrder.score("0f1d2c3b-aaaa-4bbb-8ccc-123456789abc", seed: 2_147_483_646), 821_774_365)
    }

    func testShuffleIsStableForASeed() {
        let ids = ["a1", "b2", "c3", "d4", "e5", "0f1d2c3b-aaaa-4bbb-8ccc-123456789abc"]
        let photos = ids.map { p($0) }
        XCTAssertEqual(ExploreOrder.sorted(photos, by: .random, seed: 12345).map(\.id),
                       ["b2", "e5", "d4", "0f1d2c3b-aaaa-4bbb-8ccc-123456789abc", "a1", "c3"])
        XCTAssertEqual(ExploreOrder.sorted(photos, by: .random, seed: 1).map(\.id),
                       ["0f1d2c3b-aaaa-4bbb-8ccc-123456789abc", "a1", "c3", "b2", "e5", "d4"])
    }

    func testNewestAndOldestSortTheWholeLibrary() {
        // B2: the order covers every photo, not just the first page.
        let photos = [p("a", ts: 5), p("b", ts: 50, created: 1), p("c", ts: 20), p("d", ts: 20)]
        XCTAssertEqual(ExploreOrder.sorted(photos, by: .newest, seed: 1).map(\.id), ["c", "d", "a", "b"])
        XCTAssertEqual(ExploreOrder.sorted(photos, by: .oldest, seed: 1).map(\.id), ["b", "a", "c", "d"])
    }

    func testTaggedFiltersCaseInsensitively() {
        let photos = [p("1", "#Sea"), p("2", "#seaside"), p("3", "sea, #x")]
        XCTAssertEqual(ExploreOrder.tagged(photos, "#SEA").map(\.id), ["1", "3"])
    }

    // MARK: Profile

    func testLikedFollowSavedOrderThenServerOrder() {
        let photos = [p("1", rating: 5, ts: 9), p("2", rating: 0, ts: 8), p("3", rating: 5, ts: 7), p("4", rating: 5, ts: 6)]
        XCTAssertEqual(ExploreProfile.liked(photos, order: ["4", "2", "gone"]).map(\.id), ["4", "1", "3"])
    }

    func testSettingsJSONMatchesTheWeb() throws {
        XCTAssertEqual(ExploreProfile.decodeOrder(#"["a","b"]"#), ["a", "b"])
        XCTAssertEqual(ExploreProfile.decodeOrder(nil), [])
        XCTAssertEqual(ExploreProfile.decodeOrder("not json"), [])
        XCTAssertEqual(ExploreProfile.decodeTexts(#"{"0":"hello","2":"bye","x":"skip"}"#), [0: "hello", 2: "bye"])
        XCTAssertEqual(ExploreProfile.encodeTexts([2: "bye", 0: "hello", 1: "  "]), #"{"0":"hello","2":"bye"}"#)
        XCTAssertEqual(ExploreProfile.encodeOrder(["a", "b"]), #"["a","b"]"#)
    }

    func testTapToMoveMatchesTheWebsSplice() {
        XCTAssertEqual(ExploreProfile.move(["a", "b", "c", "d"], from: 0, to: 2), ["b", "c", "a", "d"])
        XCTAssertEqual(ExploreProfile.move(["a", "b", "c", "d"], from: 3, to: 1), ["a", "d", "b", "c"])
        XCTAssertEqual(ExploreProfile.move(["a", "b"], from: 5, to: 0), ["a", "b"])
    }

    func testCaptionsFollowTheirRowWhenAPhotoIsUnliked() {
        // B14: unliking a photo in row 0 shifts every later photo; captions stay with their photos.
        let old = ["a", "b", "c", "d", "e", "f", "g"]
        let new = ["a", "c", "d", "e", "f", "g"]
        let texts = [0: "first", 1: "second", 2: "third"]
        // row 1 started with "d" (now index 2 -> row 0), row 2 started with "g" (now index 5 -> row 1).
        // "first" stays on row 0, "second" joins it.
        XCTAssertEqual(ExploreProfile.rekey(texts, old: old, new: new), [0: "first\nsecond", 1: "third"])
    }

    func testCaptionsUseTheRowsNextPhotoWhenTheAnchorIsGone() {
        let old = ["a", "b", "c", "d", "e", "f"]
        let new = ["a", "b", "c", "e", "f"]
        XCTAssertEqual(ExploreProfile.rekey([1: "row two"], old: old, new: new), [1: "row two"])
        XCTAssertEqual(ExploreProfile.rekey([1: "x"], old: old, new: ["a", "b", "c"]), [0: "x"], "row gone: the last row")
        XCTAssertEqual(ExploreProfile.rekey([0: "x"], old: old, new: []), [0: "x"], "nothing liked: unchanged")
        XCTAssertEqual(ExploreProfile.rekey([0: "x"], old: old, new: old), [0: "x"])
    }
}
