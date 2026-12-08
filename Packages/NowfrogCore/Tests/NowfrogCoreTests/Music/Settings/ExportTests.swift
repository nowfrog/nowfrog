import Foundation
import XCTest
@testable import NowfrogCore

/// SF `core/export/formats.test.ts` and `core/export/history.test.ts`.
final class ExportFormatsTests: XCTestCase {
    private func track(id: String = "abc123", title: String = "Titolo", artists: [String] = ["Artista"], album: String? = "Album",
                       durationSec: Int = 214) -> Track {
        Track(id: id, title: title, artists: artists, album: album, durationSec: durationSec)
    }

    private func local(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
        return Calendar.current.date(from: c)!
    }

    // MARK: toCsv

    func testCsvQuotesCommasAndDoublesQuotes() {
        XCTAssertTrue(MusicExport.csv([track(title: "Ciao, \"amico\"")]).contains("\"Ciao, \"\"amico\"\"\""))
    }
    func testCsvBomHeaderCrlf() {
        let csv = MusicExport.csv([track()])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}Titolo,Artista,Album,Durata\r\n"))
        XCTAssertTrue(csv.hasSuffix("\r\n"))
        XCTAssertTrue(csv.contains("Titolo,Artista,Album,3:34\r\n"))
    }
    func testCsvKeepsAccentsAndEmoji() {
        XCTAssertTrue(MusicExport.csv([track(title: "Perché è così 🎵", artists: ["Måneskin"])]).contains("Perché è così 🎵,Måneskin"))
    }
    func testCsvSeveralArtistsUnknownAlbumAndDuration() {
        XCTAssertTrue(MusicExport.csv([track(artists: ["A", "B"], album: nil, durationSec: 0)]).contains("Titolo,\"A, B\",,\r\n"))
    }
    func testCsvNeutralisesFormulas() {
        let csv = MusicExport.csv([track(title: "=HYPERLINK(\"x\")", artists: ["+39"], album: "@user")])
        XCTAssertTrue(csv.contains("\"'=HYPERLINK(\"\"x\"\")\",'+39,'@user,"))
        XCTAssertTrue(MusicExport.csv([track(title: "-1")]).contains("'-1,"))
        XCTAssertTrue(MusicExport.csv([track(title: "Ciao = amico")]).contains("Ciao = amico,"))
    }
    func testCsvEmpty() {
        XCTAssertEqual(MusicExport.csv([]), "\u{FEFF}Titolo,Artista,Album,Durata\r\n")
    }

    // MARK: toM3u

    func testM3u() {
        XCTAssertEqual(MusicExport.m3u("Mix", [track(artists: ["A", "B"])]),
                       "#EXTM3U\n#EXTINF:214,A, B - Titolo\nhttps://music.youtube.com/watch?v=abc123\n")
    }
    func testM3uUnknownDuration() {
        XCTAssertTrue(MusicExport.m3u("Mix", [track(durationSec: 0)]).contains("#EXTINF:-1,"))
    }

    // MARK: toJson

    private let when = Date(timeIntervalSince1970: 1_794_823_200) // 2026-11-16T10:00:00.000Z

    func testJsonPlaylistV1Indented() {
        let expected = """
        {
          "format": "spotifrog-playlist",
          "version": 1,
          "name": "Mix",
          "exportedAt": "2026-11-16T10:00:00.000Z",
          "tracks": [
            {
              "id": "abc123",
              "title": "Titolo",
              "artists": [
                "Artista"
              ],
              "album": "Album",
              "durationSec": 214,
              "url": "https://music.youtube.com/watch?v=abc123"
            }
          ]
        }
        """
        XCTAssertEqual(MusicExport.json(name: "Mix", tracks: [track()], exportedAt: when), expected)
    }
    func testJsonOmitsMissingAlbum() {
        XCTAssertFalse(MusicExport.json(name: "M", tracks: [track(album: nil)], exportedAt: Date(timeIntervalSince1970: 0)).contains("\"album\""))
    }

    // MARK: toPlaylistsJson

    func testPlaylistsJsonInOrder() {
        let json = MusicExport.playlistsJson([
            ("Brani che ti piacciono", [track()]),
            ("Estate", [track(id: "x", artists: ["A", "B"], album: nil)]),
            ("Vuota", []),
        ], exportedAt: when)
        let expected = """
        {
          "format": "spotifrog-playlists",
          "version": 1,
          "exportedAt": "2026-11-16T10:00:00.000Z",
          "playlists": [
            {
              "name": "Brani che ti piacciono",
              "tracks": [
                {
                  "id": "abc123",
                  "title": "Titolo",
                  "artists": [
                    "Artista"
                  ],
                  "album": "Album",
                  "durationSec": 214,
                  "url": "https://music.youtube.com/watch?v=abc123"
                }
              ]
            },
            {
              "name": "Estate",
              "tracks": [
                {
                  "id": "x",
                  "title": "Titolo",
                  "artists": [
                    "A",
                    "B"
                  ],
                  "durationSec": 214,
                  "url": "https://music.youtube.com/watch?v=x"
                }
              ]
            },
            {
              "name": "Vuota",
              "tracks": []
            }
          ]
        }
        """
        XCTAssertEqual(json, expected)
    }
    func testPlaylistsTracksHaveTheSameShapeAsJson() throws {
        let t = track(title: "Perché", artists: ["Måneskin"])
        let one = try JSONSerialization.jsonObject(with: Data(MusicExport.json(name: "M", tracks: [t], exportedAt: Date(timeIntervalSince1970: 0)).utf8)) as? [String: Any]
        let all = try JSONSerialization.jsonObject(with: Data(MusicExport.playlistsJson([("M", [t])], exportedAt: Date(timeIntervalSince1970: 0)).utf8)) as? [String: Any]
        let a = (one?["tracks"] as? [[String: Any]])?.first as NSDictionary?
        let b = ((all?["playlists"] as? [[String: Any]])?.first?["tracks"] as? [[String: Any]])?.first as NSDictionary?
        XCTAssertNotNil(a)
        XCTAssertEqual(a, b)
    }
    func testPlaylistsJsonEmpty() {
        XCTAssertTrue(MusicExport.playlistsJson([], exportedAt: Date(timeIntervalSince1970: 0)).contains("\"playlists\": []"))
    }

    // MARK: file names

    func testPlaylistsFileName() {
        XCTAssertEqual(MusicExport.playlistsFileName(local(2026, 1, 5, 23, 59)), "spotifrog-playlists-2026-01-05.json")
        XCTAssertEqual(MusicExport.playlistsFileName(local(2026, 11, 16)), "spotifrog-playlists-2026-11-16.json")
    }
    func testFileNameReplacesInvalidCharacters() {
        XCTAssertEqual(MusicExport.fileName("Viaggio/2: estate?", .csv), "Viaggio-2- estate-.csv")
    }
    func testFileNameReplacesBackslash() {
        XCTAssertEqual(MusicExport.fileName("AC\\DC", .csv), "AC-DC.csv")
    }
    func testFileNameTrimsLimitsAndFallsBack() {
        XCTAssertEqual(MusicExport.fileName("  Mix  ", .m3u), "Mix.m3u")
        XCTAssertEqual(MusicExport.fileName(String(repeating: "a", count: 300), .json), String(repeating: "a", count: 100) + ".json")
        XCTAssertEqual(MusicExport.fileName("   ", .csv), "Playlist.csv")
    }
    func testHeadersAreNeverTranslated() {
        // no translator involved: the same header in every language
        XCTAssertTrue(MusicExport.csv([track()]).dropFirst().hasPrefix("Titolo,Artista,Album,Durata"))
    }

    // MARK: JSON strings like JSON.stringify

    func testJsonEscapesLikeJavaScript() {
        let s = JSJSON.string("a\"b\\c\n\t\u{01}/é🎵").stringify()
        XCTAssertEqual(s, "\"a\\\"b\\\\c\\n\\t\\u0001/é🎵\"")
        XCTAssertEqual(JSJSON.number(200.4).stringify(), "200.4")
        XCTAssertEqual(JSJSON.number(214).stringify(), "214")
        XCTAssertEqual(JSJSON.number(-0.5).stringify(), "-0.5")
        XCTAssertEqual(JSJSON.object([]).stringify(), "{}")
    }
}

final class HistoryExportTests: XCTestCase {
    private let bom = "\u{FEFF}"
    private let header = "Data,Titolo,Artisti,Album,Secondi ascoltati,Contato,Saltato,Contesto"
    private let plusOne: @Sendable (Int64) -> Int64 = { _ in 3_600_000 }
    private let started: Int64 = 1_794_922_325_000 // 2026-11-17T13:32:05Z

    private func row(id: Int64 = 1, startedAt: Int64? = nil, title: String = "Titolo", artists: [String] = ["A", "B"], album: String? = nil,
                     listenedSec: Double = 200.4, counted: Bool = true, skipped: Bool = false, contextType: String? = nil) -> ListenExportRow {
        ListenExportRow(id: id, startedAt: startedAt ?? started, title: title, artists: artists, album: album, listenedSec: listenedSec,
                        counted: counted, skipped: skipped, contextType: contextType)
    }

    func testLocalIsoOneHour() {
        XCTAssertEqual(HistoryExport.localIso(started, offsetMs: 3_600_000), "2026-11-17T14:32:05+01:00")
    }
    func testLocalIsoHalfHour() {
        XCTAssertEqual(HistoryExport.localIso(started, offsetMs: 19_800_000), "2026-11-17T19:02:05+05:30")
    }
    func testLocalIsoNegativeAndZero() {
        XCTAssertEqual(HistoryExport.localIso(started, offsetMs: -18_000_000), "2026-11-17T08:32:05-05:00")
        XCTAssertEqual(HistoryExport.localIso(started, offsetMs: 0), "2026-11-17T13:32:05+00:00")
    }

    func testCsvBomHeaderCrlf() {
        let csv = HistoryExport.csv([row(album: "Disco", skipped: true, contextType: "playlist")], offsetAt: plusOne)
        XCTAssertTrue(csv.hasPrefix("\(bom)\(header)\r\n"))
        XCTAssertEqual(csv.components(separatedBy: "\r\n")[1], "2026-11-17T14:32:05+01:00,Titolo,\"A, B\",Disco,200,1,1,playlist")
    }
    func testCsvWithoutContextEndsWithEmptyColumn() {
        XCTAssertTrue(HistoryExport.csv([row()], offsetAt: plusOne).components(separatedBy: "\r\n")[1].hasSuffix(","))
    }
    func testCsvFormulaTitleNeutralised() {
        XCTAssertTrue(HistoryExport.csv([row(title: "=SUM(A1)")], offsetAt: plusOne).components(separatedBy: "\r\n")[1].contains(",'=SUM(A1),"))
    }
    func testCsvEveryFormulaStart() {
        func line(_ title: String) -> String { HistoryExport.csv([row(title: title, artists: [])], offsetAt: plusOne).components(separatedBy: "\r\n")[1] }
        XCTAssertTrue(line("+1+2").contains(",'+1+2,"))
        XCTAssertTrue(line("-2+3").contains(",'-2+3,"))
        XCTAssertTrue(line("@SUM(A1)").contains(",'@SUM(A1),"))
        XCTAssertTrue(line("\t=1").contains(",'\t=1,"))
        XCTAssertTrue(HistoryExport.csv([row(title: "\r=1", artists: [])], offsetAt: plusOne).contains(",\"'\r=1\","))
        let all = HistoryExport.csv([row(title: "ok", artists: ["-A"], album: "+B", contextType: "@c")], offsetAt: plusOne)
        XCTAssertEqual(all.components(separatedBy: "\r\n")[1], "2026-11-17T14:32:05+01:00,ok,'-A,'+B,200,1,0,'@c")
    }
    func testCsvQuotesCommasNewlines() {
        let csv = HistoryExport.csv([row(title: "Lui disse \"ciao\", poi\nandò via", artists: ["A"], album: "Uno, due")], offsetAt: plusOne)
        XCTAssertEqual(String(csv.dropFirst("\(bom)\(header)\r\n".count)),
                       "2026-11-17T14:32:05+01:00,\"Lui disse \"\"ciao\"\", poi\nandò via\",A,\"Uno, due\",200,1,0,\r\n")
    }
    func testDaylightSavingChange() throws {
        // Europe/Rome, 29/3/2026: at 01:00 UTC 02:00 becomes 03:00 (+01:00 → +02:00)
        let change: Int64 = 1_774_746_000_000
        let rome: @Sendable (Int64) -> Int64 = { $0 < change ? 3_600_000 : 7_200_000 }
        let rows = [row(id: 1, startedAt: change - 1000), row(id: 2, startedAt: change)]
        let lines = HistoryExport.csv(rows, offsetAt: rome).components(separatedBy: "\r\n")
        XCTAssertTrue(lines[1].hasPrefix("2026-03-29T01:59:59+01:00,"))
        XCTAssertTrue(lines[2].hasPrefix("2026-03-29T03:00:00+02:00,"))
        let json = HistoryExport.json(rows, exportedAt: Date(timeIntervalSince1970: Double(change) / 1000), offsetAt: rome)
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual((obj?["plays"] as? [[String: Any]])?.compactMap { $0["playedAt"] as? String },
                       ["2026-03-29T01:59:59+01:00", "2026-03-29T03:00:00+02:00"])
    }
    func testCsvEmptyIsHeaderOnly() {
        XCTAssertEqual(HistoryExport.csv([], offsetAt: plusOne), "\(bom)\(header)\r\n")
    }

    private let exportedAt = Date(timeIntervalSince1970: 1_794_916_800) // 2026-11-17T12:00:00Z

    func testJsonWithoutContextAndAlbumHasNoKeys() {
        let json = HistoryExport.json([row()], exportedAt: exportedAt, offsetAt: plusOne)
        XCTAssertFalse(json.contains("\"context\""))
        XCTAssertFalse(json.contains("\"album\""))
    }
    func testJsonStructureAndIndentation() {
        let text = HistoryExport.json([row(album: "X", contextType: "radio")], exportedAt: exportedAt, offsetAt: plusOne)
        XCTAssertEqual(text, """
        {
          "format": "spotifrog-history",
          "version": 1,
          "exportedAt": "2026-11-17T12:00:00.000Z",
          "plays": [
            {
              "playedAt": "2026-11-17T14:32:05+01:00",
              "title": "Titolo",
              "artists": [
                "A",
                "B"
              ],
              "album": "X",
              "listenedSec": 200.4,
              "counted": true,
              "skipped": false,
              "context": "radio"
            }
          ]
        }
        """)
    }

    func testFileName() {
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 17; c.hour = 9
        XCTAssertEqual(HistoryExport.fileName(.csv, Calendar.current.date(from: c)!), "spotifrog-ascolti-2026-11-17.csv")
        c.month = 1; c.day = 5; c.hour = 0
        XCTAssertEqual(HistoryExport.fileName(.json, Calendar.current.date(from: c)!), "spotifrog-ascolti-2026-01-05.json")
    }

    func testReadsTheWholeHistoryInPagesWithoutProvisionalRows() async throws {
        let lib = try await MusicLibrary.open(path: ":memory:")
        let t = Track(id: "a", title: "Brano", artists: ["Artista"], album: "Disco", durationSec: 200)
        try await lib.saveTrack(t)
        let base: Int64 = 1_767_225_600_000
        try await lib.db.transaction { db in
            for i in 0..<12_001 {
                try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', ?, 30, 1, 0)",
                               [.int(base + Int64(i) * 1000)])
            }
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', ?, 0, 0, 0)", [.int(base + 99_999_000)])
        }
        let pages = PageLog()
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 17
        let out = try await HistoryExport.export(page: { after, limit in
            let p = try await lib.exportHistoryPage(afterId: after, limit: limit)
            await pages.add(p.count)
            return p
        }, format: .csv, now: Calendar.current.date(from: c)!)
        let seen = await pages.sizes
        XCTAssertEqual(seen, [5000, 5000, 2001])
        XCTAssertEqual(out.fileName, "spotifrog-ascolti-2026-11-17.csv")
        XCTAssertEqual(out.contents.components(separatedBy: "\r\n").count, 12_001 + 2)
        let first = try await lib.exportHistoryPage(afterId: 0, limit: 1)
        XCTAssertEqual(first.first?.title, "Brano")
        XCTAssertEqual(first.first?.artists, ["Artista"])
        XCTAssertEqual(first.first?.album, "Disco")
        XCTAssertEqual(first.first?.counted, true)
    }
}

private actor PageLog {
    var sizes: [Int] = []
    func add(_ n: Int) { sizes.append(n) }
}
