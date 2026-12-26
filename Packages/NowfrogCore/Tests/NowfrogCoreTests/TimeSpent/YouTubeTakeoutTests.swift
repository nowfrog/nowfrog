import Foundation
import Testing
@testable import NowfrogCore

/// The PC script's parsing tests (`scripts/tests/test_youtube_takeout.py`), ported: same synthetic fixtures
/// (`scripts/tests/fixtures/youtube-takeout/`, fake ids only), same expectations.
@Suite struct YouTubeTakeoutParsingTests {
    static let json = #"""
[
  {
    "header": "YouTube",
    "title": "Watched Synthetic video one",
    "titleUrl": "https://www.youtube.com/watch?v=FAKEvid0001",
    "subtitles": [
      {
        "name": "Test channel",
        "url": "https://www.youtube.com/channel/UCfakefakefakefakefake00"
      }
    ],
    "time": "2026-12-20T10:00:00.123Z",
    "products": [
      "YouTube"
    ],
    "activityControls": [
      "YouTube watch history"
    ]
  },
  {
    "header": "YouTube",
    "title": "Watched Synthetic short",
    "titleUrl": "https://www.youtube.com/shorts/FAKEshort01",
    "time": "2026-12-20T10:05:00Z",
    "products": [
      "YouTube"
    ]
  },
  {
    "header": "YouTube",
    "title": "Watched Synthetic video one",
    "titleUrl": "https://www.youtube.com/watch?v=FAKEvid0001",
    "time": "2026-12-21T20:00:00.5Z",
    "products": [
      "YouTube"
    ]
  },
  {
    "header": "YouTube",
    "title": "Watched Synthetic ad",
    "titleUrl": "https://www.youtube.com/watch?v=FAKEadvert1",
    "time": "2026-12-21T20:10:00Z",
    "products": [
      "YouTube"
    ],
    "details": [
      {
        "name": "From Google Ads"
      }
    ]
  },
  {
    "header": "YouTube",
    "title": "Watched a video that has been removed",
    "time": "2026-12-21T20:20:00Z",
    "products": [
      "YouTube"
    ]
  },
  {
    "header": "YouTube Music",
    "title": "Watched Synthetic song",
    "titleUrl": "https://music.youtube.com/watch?v=FAKEsong001",
    "time": "2026-12-21T20:30:00Z",
    "products": [
      "YouTube"
    ]
  },
  {
    "header": "YouTube",
    "title": "Viewed Synthetic post",
    "titleUrl": "https://www.youtube.com/post/Ugkxfakefake",
    "time": "2026-12-21T20:40:00Z",
    "products": [
      "YouTube"
    ]
  }
]
"""#

    static let html = #"""
<html><head><meta charset="utf-8"><title>Cronologia</title></head><body><div class="mdl-grid"><div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp"><div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col"><p class="mdl-typography--title">YouTube<br></p></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">Hai guardato&nbsp;<a href="https://www.youtube.com/watch?v=FAKEvid0001">Video sintetico uno</a><br><a href="https://www.youtube.com/channel/UCfakefakefakefakefake00">Canale di prova</a><br>20 dic 2026, 11:00:00 CET<br></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1 mdl-typography--text-right"></div><div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption"><b>Prodotti:</b><br>&emsp;YouTube<br></div></div></div>
<div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp"><div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col"><p class="mdl-typography--title">YouTube<br></p></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">Hai guardato&nbsp;<a href="https://www.youtube.com/watch?v=FAKEvid0002">Video estivo</a><br>1 lug 2026, 00:30:00 CEST<br></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1 mdl-typography--text-right"></div><div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption"><b>Prodotti:</b><br>&emsp;YouTube<br></div></div></div>
<div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp"><div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col"><p class="mdl-typography--title">YouTube<br></p></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">Hai guardato&nbsp;<a href="https://www.youtube.com/watch?v=FAKEadvert1">Annuncio</a><br>20 dic 2026, 11:10:00 CET<br></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1 mdl-typography--text-right"></div><div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption"><b>Prodotti:</b><br>&emsp;YouTube<br><b>Dettagli:</b><br>&emsp;Da Google Ads<br></div></div></div>
<div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp"><div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col"><p class="mdl-typography--title">YouTube<br></p></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">Hai guardato un video che è stato rimosso<br>20 dic 2026, 11:20:00 CET<br></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1 mdl-typography--text-right"></div><div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption"><b>Prodotti:</b><br>&emsp;YouTube<br></div></div></div>
<div class="outer-cell mdl-cell mdl-cell--12-col mdl-shadow--2dp"><div class="mdl-grid"><div class="header-cell mdl-cell mdl-cell--12-col"><p class="mdl-typography--title">YouTube Music<br></p></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1">Hai guardato&nbsp;<a href="https://music.youtube.com/watch?v=FAKEsong001">Canzone</a><br>20 dic 2026, 11:30:00 CET<br></div><div class="content-cell mdl-cell mdl-cell--6-col mdl-typography--body-1 mdl-typography--text-right"></div><div class="content-cell mdl-cell mdl-cell--12-col mdl-typography--caption"><b>Prodotti:</b><br>&emsp;YouTube<br></div></div></div></div></body></html>
"""#

    static func ts(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Int {
        YouTubeTakeout.utc(y, mo, d, h, mi, s)!
    }

    typealias Row = YouTubeTakeout.Row

    @Test func jsonKeepsViewsAndSkipsAdsRemovedMusicAndPosts() {
        let p = YouTubeTakeout.parseJSON(Data(Self.json.utf8))
        #expect(p.rows == [
            Row("FAKEvid0001", Self.ts(2026, 12, 20, 10), 0),
            Row("FAKEshort01", Self.ts(2026, 12, 20, 10, 5), 1),
            Row("FAKEvid0001", Self.ts(2026, 12, 21, 20), 0),
        ])
        #expect([p.ads, p.removed, p.music, p.other] as [Int] == [1, 1, 1, 1])
    }

    @Test func jsonWithABOMEscapedQuotesAndBracesInStrings() {
        let text = "\u{FEFF}[{\"header\":\"YouTube\",\"title\":\"A \\\"quoted\\\" {title} [x]\",\"titleUrl\":\"https://youtu.be/FAKEvid0001\",\"time\":\"2026-12-20T11:00:00+01:00\"}]"
        let p = YouTubeTakeout.parse(member: "x/watch-history.json", data: Data(text.utf8))
        #expect(p.rows == [Row("FAKEvid0001", Self.ts(2026, 12, 20, 10), 0)])
    }

    @Test func italianHTMLWithDatesAndZones() {
        let p = YouTubeTakeout.parseHTML(Self.html)
        #expect(p.rows == [
            Row("FAKEvid0001", Self.ts(2026, 12, 20, 10), 0),
            Row("FAKEvid0002", Self.ts(2026, 6, 30, 22, 30), 0),
        ])
        #expect([p.ads, p.removed, p.music] as [Int] == [1, 1, 1])
        #expect(YouTubeTakeout.parse(member: "a/cronologia visualizzazioni.html", data: Data(Self.html.utf8)) == p)
    }

    @Test func englishActivityDates() {
        #expect(YouTubeTakeout.parseActivityDate("Dec 20, 2026, 11:00:00 AM CET") == Self.ts(2026, 12, 20, 10))
        #expect(YouTubeTakeout.parseActivityDate("Dec 20, 2026, 12:30:00\u{202f}AM GMT") == Self.ts(2026, 12, 20, 0, 30))
        #expect(YouTubeTakeout.parseActivityDate("Jul 1, 2026, 3:04:05 PM GMT+02:00") == Self.ts(2026, 7, 1, 13, 4, 5))
        #expect(YouTubeTakeout.parseActivityDate("20 dic 2026, 11:00:00 CET") == Self.ts(2026, 12, 20, 10))
        #expect(YouTubeTakeout.parseActivityDate("20 dic 2026, 11:00:00 XYZT") == nil)
        #expect(YouTubeTakeout.parseActivityDate("nonsense") == nil)
        #expect(YouTubeTakeout.parseActivityDate("31 feb 2026, 11:00:00 CET") == nil)
    }

    @Test func isoTimes() {
        #expect(YouTubeTakeout.parseISO("2026-12-20T10:00:00.123Z") == Self.ts(2026, 12, 20, 10))
        #expect(YouTubeTakeout.parseISO("2026-12-20T10:00:00") == Self.ts(2026, 12, 20, 10))
        #expect(YouTubeTakeout.parseISO("2026-12-20T12:00:00+02:00") == Self.ts(2026, 12, 20, 10))
        #expect(YouTubeTakeout.parseISO("yesterday") == nil)
    }

    @Test func links() {
        #expect(YouTubeTakeout.video(from: "https://www.youtube.com/watch?v=FAKEvid0001&t=10s").map { [$0.id, "\($0.shorts)"] } == ["FAKEvid0001", "0"])
        #expect(YouTubeTakeout.video(from: "https://youtu.be/FAKEvid0001").map { [$0.id, "\($0.shorts)"] } == ["FAKEvid0001", "0"])
        #expect(YouTubeTakeout.video(from: "https://m.youtube.com/shorts/FAKEshort01").map { [$0.id, "\($0.shorts)"] } == ["FAKEshort01", "1"])
        #expect(YouTubeTakeout.video(from: "https://www.youtube.com/watch?v\\u003dFAKEvid0001")?.id == "FAKEvid0001")
        #expect(YouTubeTakeout.video(from: "https://www.youtube.com/watch?v=FAKEvid0001&amp;t=1")?.id == "FAKEvid0001")
        #expect(YouTubeTakeout.video(from: "https://music.youtube.com/watch?v=FAKEsong001") == nil)
        #expect(YouTubeTakeout.video(from: "https://www.youtube.com/channel/UCx") == nil)
        #expect(YouTubeTakeout.video(from: "https://example.com/watch?v=FAKEvid0001") == nil)
        #expect(YouTubeTakeout.video(from: nil) == nil)
    }

    @Test func historyMembersItalianAndEnglishJSONFirst() {
        let names = [
            "Takeout/YouTube e YouTube Music/cronologia/cronologia delle ricerche.html",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.html",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json",
            "Takeout/YouTube and YouTube Music/history/watch-history.json",
            "Takeout/Chrome/History.json",
        ]
        #expect(YouTubeTakeout.historyMembers(names) == [
            "Takeout/YouTube and YouTube Music/history/watch-history.json",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.html",
        ])
        #expect(YouTubeTakeout.historyMembers(["Takeout/Other/watch-history.json"]).isEmpty)
    }

    @Test func dedupeMergesTheShortsHint() {
        #expect(YouTubeTakeout.dedupe([Row("b", 2, 0), Row("a", 1, 0), Row("a", 1, 1), Row("a", 3, 0)])
                == [Row("a", 1, 1), Row("b", 2, 0), Row("a", 3, 0)])
    }
}
