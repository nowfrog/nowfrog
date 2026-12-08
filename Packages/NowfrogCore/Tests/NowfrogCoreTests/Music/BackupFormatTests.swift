import XCTest
@testable import NowfrogCore

let dossierExample = #"""
{"format":"spotifrog-backup","version":1,"createdAt":"2026-12-08T09:15:02.123Z",
 "tracks":[{"id":"aaaaaaaaaa1","title":"Fake Song","artists":["Some Artist"],"album":"Fake Album","albumId":"MPREb_fakealbum01",
   "artistId":"UCfakeartist0000000000","durationSec":215,"artworkUrl":"https://lh3.googleusercontent.com/fakeimage=w544-h544-l90-rj","updatedAt":1765185300000},
   {"id":"bbbbbbbbbb2","title":"Other Song","artists":["Other Artist","Guest"],"durationSec":0,"updatedAt":1765185400000}],
 "liked":[{"trackId":"aaaaaaaaaa1","likedAt":1765185301000}],
 "playlists":[{"id":3,"name":"Morning","createdAt":1765000000000,"updatedAt":1765185500000,"coverPath":"covers/playlist-3-1765000000000.jpg",
   "tracks":[{"trackId":"aaaaaaaaaa1","addedAt":1765000001000},{"trackId":"bbbbbbbbbb2","addedAt":1765000002000}]}],
 "followedArtists":[{"id":"UCfakeartist0000000000","name":"Some Artist","followedAt":1765100000000}],
 "savedAlbums":[{"id":"MPREb_fakealbum01","title":"Fake Album","artists":["Some Artist"],"year":"2024","savedAt":1765100001000}],
 "plays":[{"trackId":"aaaaaaaaaa1","startedAt":1765185000000,"listenedSec":215,"counted":true,"skipped":false,"contextType":"playlist","contextId":"3"},
   {"trackId":"bbbbbbbbbb2","startedAt":1765185215000,"listenedSec":7.4,"counted":false,"skipped":true,"contextType":"radio"}],
 "dislikes":[{"trackId":"bbbbbbbbbb2","artistKey":"other artist","createdAt":1765185230000}],
 "settings":{"onboarding.done":"1","profile.name":"Andrea","playback.transition":"automix","playback.fadeSec":"6","appearance.aurora":"1",
   "appearance.intensity":"0.5","library.layout.albums":"grid","stats.milestonesSeen":"[\"hours:100\"]","milestones.catalog":"2","wrapped.playlist.2026":"3"}}
"""#

func parse(_ s: String) -> Result<LibrarySnapshot, BackupError> { SpotifrogBackup.parse(Data(s.utf8)) }

func mutated(_ edit: (inout [String: Any]) -> Void) -> String {
    var o = try! JSONSerialization.jsonObject(with: Data(dossierExample.utf8)) as! [String: Any]
    edit(&o)
    return String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
}

final class BackupSettingKeysTests: XCTestCase {
    // Ported from SF/src/core/backup/format.test.ts
    func testContainsProfileName() { XCTAssertTrue(SpotifrogBackup.isSettingKey("profile.name")) }
    func testContainsProfilePhoto() { XCTAssertTrue(SpotifrogBackup.isSettingKey("profile.photo")) }
    func testContainsMilestonesSeenAndPending() {
        XCTAssertTrue(SpotifrogBackup.isSettingKey("stats.milestonesSeen"))
        XCTAssertTrue(SpotifrogBackup.isSettingKey("stats.milestonesPending"))
    }
    func testContainsMilestonesCatalog() { XCTAssertTrue(SpotifrogBackup.isSettingKey("milestones.catalog")) }
    func testContainsNotificationSwitchNotPrompt() {
        XCTAssertTrue(SpotifrogBackup.isSettingKey("stats.milestoneNotifications"))
        XCTAssertFalse(SpotifrogBackup.isSettingKey("stats.notificationsPrompted"))
    }
    func testNoAutomixMemory() { XCTAssertFalse(SpotifrogBackup.isSettingKey("automix.mixMemory")) }
    func testWrappedPrefixAndDeviceKeys() {
        XCTAssertTrue(SpotifrogBackup.isSettingKey("wrapped.playlist.2026"))
        for k in ["player", "backup.folderBookmark", "cache.newReleases"] { XCTAssertFalse(SpotifrogBackup.isSettingKey(k), k) }
        for k in ["appearance.aurora", "appearance.intensity", "playback.transition", "playback.fadeSec", "library.layout.albums"] {
            XCTAssertTrue(SpotifrogBackup.isSettingKey(k), k)
        }
    }
}

final class BackupFormatTests: XCTestCase {
    func testParsesDossierExample() throws {
        let s = try parse(dossierExample).get()
        XCTAssertEqual(s.tracks.count, 2)
        XCTAssertEqual(s.tracks[0].track.album, "Fake Album")
        XCTAssertEqual(s.tracks[1].track.artists, ["Other Artist", "Guest"])
        XCTAssertNil(s.tracks[1].track.album)
        XCTAssertEqual(s.liked, [LikedEntry(trackId: "aaaaaaaaaa1", likedAt: 1765185301000)])
        XCTAssertEqual(s.playlists.first?.id, 3)
        XCTAssertEqual(s.playlists.first?.tracks.count, 2)
        XCTAssertEqual(s.playlists.first?.coverPath, "covers/playlist-3-1765000000000.jpg")
        XCTAssertEqual(s.plays[1].listenedSec, 7.4)
        XCTAssertTrue(s.plays[1].skipped)
        XCTAssertNil(s.plays[1].contextId)
        XCTAssertEqual(s.settings["wrapped.playlist.2026"], "3")
        XCTAssertEqual(s.settings.count, 10)
    }

    func testInvalidJSON() { XCTAssertEqual(parse("{nope").failureReason, .invalidJSON) }
    func testNotABackup() { XCTAssertEqual(parse(#"{"format":"other"}"#).failureReason, .notABackup) }
    func testNewerVersionRejected() {
        XCTAssertEqual(parse(mutated { $0["version"] = 2 }).failureReason, .newer(2))
        XCTAssertEqual(parse(mutated { $0["version"] = 0 }).failureReason, .badVersion)
    }

    func testNullOptionalsAccepted() throws {
        let s = try parse(mutated { o in
            var t = (o["tracks"] as! [[String: Any]]); t[0]["album"] = NSNull(); o["tracks"] = t
        }).get()
        XCTAssertNil(s.tracks[0].track.album)
    }

    func testUnknownKeysIgnored() throws {
        _ = try parse(mutated { $0["future"] = ["x": 1] }).get()
    }

    func testMissingListRejected() {
        let r = parse(mutated { $0["plays"] = nil })
        XCTAssertEqual(r.failurePath, "plays")
    }

    func testUnknownTrackRejected() {
        let r = parse(mutated { o in
            var p = (o["plays"] as! [[String: Any]]); p[0]["trackId"] = "zzzzzzzzzz9"; o["plays"] = p
        })
        XCTAssertEqual(r.failurePath, "plays[0].trackId")
        XCTAssertEqual(r.failureReason, .unknownTrack("zzzzzzzzzz9"))
    }

    func testDuplicateTrackRejected() {
        let r = parse(mutated { o in
            var t = (o["tracks"] as! [[String: Any]]); t.append(t[0]); o["tracks"] = t
        })
        XCTAssertEqual(r.failurePath, "tracks[2]")
    }

    func testBooleanMustBeBoolean() {
        let r = parse(mutated { o in
            var p = (o["plays"] as! [[String: Any]]); p[0]["counted"] = 1; o["plays"] = p
        })
        XCTAssertEqual(r.failurePath, "plays[0].counted")
    }

    func testProfileNameCutAt40Scalars() throws {
        let name = String(repeating: "a", count: 38) + " 👍🏽x"
        let s = try parse(mutated { o in var st = o["settings"] as! [String: Any]; st["profile.name"] = "  " + name; o["settings"] = st }).get()
        // 38 "a" + space + 👍 = 40 scalars (skin tone modifier is a separate scalar and is cut)
        XCTAssertEqual(s.settings["profile.name"], String(repeating: "a", count: 38) + " 👍")
        let blank = try parse(mutated { o in var st = o["settings"] as! [String: Any]; st["profile.name"] = "   "; o["settings"] = st }).get()
        XCTAssertNil(blank.settings["profile.name"])
    }

    func testCoverPathFiltered() throws {
        let s = try parse(mutated { o in
            var p = (o["playlists"] as! [[String: Any]]); p[0]["coverPath"] = "../SQLite/spotifrog.db"; o["playlists"] = p
        }).get()
        XCTAssertNil(s.playlists[0].coverPath)
    }

    func testSettingsFiltered() throws {
        let s = try parse(mutated { o in
            var st = o["settings"] as! [String: Any]
            st["wrapped.playlist.26"] = "3"; st["wrapped.playlist.2025"] = "x1"; st["profile.photo"] = "covers/../x.jpg"
            o["settings"] = st
        }).get()
        XCTAssertNil(s.settings["wrapped.playlist.26"])
        XCTAssertNil(s.settings["wrapped.playlist.2025"])
        XCTAssertNil(s.settings["profile.photo"])
    }

    func testSettingValueMustBeString() {
        let r = parse(mutated { o in var st = o["settings"] as! [String: Any]; st["onboarding.done"] = 1; o["settings"] = st })
        XCTAssertEqual(r.failurePath, "settings.onboarding.done")
    }

    func testSerializeRoundTrip() throws {
        let s = try parse(dossierExample).get()
        let data = SpotifrogBackup.serialize(s, createdAt: Date(timeIntervalSince1970: 1_765_185_302.123))
        let text = String(data: data, encoding: .utf8)!
        XCTAssertTrue(text.contains(#""format":"spotifrog-backup""#))
        XCTAssertTrue(text.contains(#""createdAt":"2025-12-08T09:15:02.123Z""#), text)
        XCTAssertFalse(text.contains("null"))
        XCTAssertEqual(try SpotifrogBackup.parse(data).get(), s)
    }

    func testHugeNumbersRejectedNotCrash() {
        let r = parse(mutated { o in var t = (o["tracks"] as! [[String: Any]]); t[0]["durationSec"] = 1e300; o["tracks"] = t })
        XCTAssertEqual(r.failurePath, "tracks[0].durationSec")
        let r2 = parse(mutated { o in var p = (o["playlists"] as! [[String: Any]]); p[0]["id"] = 1e300; o["playlists"] = p })
        XCTAssertEqual(r2.failurePath, "playlists[0].id")
        let r3 = parse(mutated { o in var p = (o["plays"] as! [[String: Any]]); p[0]["startedAt"] = -1e300; o["plays"] = p })
        XCTAssertEqual(r3.failurePath, "plays[0].startedAt")
    }

    func testIsEmpty() throws {
        var s = try parse(dossierExample).get()
        XCTAssertFalse(SpotifrogBackup.isEmpty(s))
        s.liked = []; s.playlists = []; s.followedArtists = []; s.savedAlbums = []; s.plays = []; s.dislikes = []
        XCTAssertTrue(SpotifrogBackup.isEmpty(s))
    }
}

extension Result where Failure == BackupError {
    var failureReason: BackupErrorReason? { if case .failure(let e) = self { return e.reason }; return nil }
    var failurePath: String? { if case .failure(let e) = self { return e.path }; return nil }
}
