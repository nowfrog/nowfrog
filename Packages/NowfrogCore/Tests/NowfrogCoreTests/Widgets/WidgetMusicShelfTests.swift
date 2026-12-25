import Foundation
import Testing
@testable import NowfrogCore

/// The music widgets' shelf: source tokens, what Jump back in, Playlists and Quick Play pick, the listening stats,
/// the wording, the sidecar's privacy and pictures, and the library reads behind it.
@Suite struct WidgetMusicShelfTests {
    let rome = calendar("Europe/Rome")
    let tr = SFTranslator(language: .en, locale: "en-US")

    private func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }

    private func track(_ id: String, art: String? = nil, album: String? = nil, albumId: String? = nil) -> Track {
        Track(id: id, title: "T\(id)", artists: ["A\(id)", "B"], album: album, durationSec: 200, artworkUrl: art, albumId: albumId)
    }

    private func mix(_ id: String, tracks: Int = 3) -> GeneratedPlaylist {
        GeneratedPlaylist(id: id, title: id, subtitle: "X, Y", periodKey: "p",
                          tracks: (0..<tracks).map { track("\(id)\($0)", art: "https://img/\(id)\($0).jpg") }, generatedAt: 0)
    }

    private func collection(_ id: String, _ kind: WidgetMusicCollection.Kind = .playlist, plays: Int = 0,
                            last: Date? = nil) -> WidgetMusicCollection {
        WidgetMusicCollection(id: id, kind: kind, title: id, subtitle: "", plays: plays, lastPlayed: last,
                              link: WidgetMusicSource(token: id)?.link ?? "nowfrog://open/music")
    }

    // MARK: Tokens

    @Test func tokensGoBothWays() {
        let all: [WidgetMusicSource] = [.liked, .lastPlaylist, .playlist(42), .album("MPREb_x-y9"), .mix("daily:2"), .weekly]
        for s in all { #expect(WidgetMusicSource(token: s.token) == s) }
        #expect(WidgetMusicSource.weekly.token == "mix:weekly")
        for bad in ["", "playlist:", "playlist:abc", "playlist:0", "playlist:-1", "playlist:007", "radio:1", "album:", "nope",
                    "album:MPRE/b?x", "album:a b", "album:\u{00E9}t\u{00E9}", "album:" + String(repeating: "a", count: 65),
                    "mix:Weekly", "mix:daily;drop", "mix:"] { #expect(WidgetMusicSource(token: bad) == nil) }
    }

    @Test func onlyAlbumsOpenTheApp() {
        #expect(WidgetMusicSource.liked.playsWithoutOpening)
        #expect(WidgetMusicSource.playlist(1).playsWithoutOpening)
        #expect(WidgetMusicSource.weekly.playsWithoutOpening)
        #expect(WidgetMusicSource.lastPlaylist.playsWithoutOpening)
        #expect(!WidgetMusicSource.album("x").playsWithoutOpening)
        #expect(WidgetMusicSource.liked.shuffles && !WidgetMusicSource.playlist(1).shuffles)
    }

    @Test func linksOpenMusicAndParseBack() {
        let link = WidgetMusicSource.album("MPREb_x-1").link
        guard case .item(let route)? = OpenLink(string: link) else { Issue.record("not an item link"); return }
        #expect(route.section == .music)
        #expect(WidgetMusicSource(token: route.id) == .album("MPREb_x-1"))
        #expect(WidgetMusicSource(token: route.id)?.route == .album(id: "MPREb_x-1", seed: nil))
        #expect(WidgetMusicSource.liked.route == .liked && WidgetMusicSource.lastPlaylist.route == nil)
    }

    @Test func autoplayIsOnlyForWhatIsOnTheShelf() {
        var s = WidgetMusicShelf()
        s.playlists = [collection("playlist:1")]
        s.mixes = [collection("mix:weekly", .mix)]
        s.recents = [collection("album:MPREb1", .album), collection("playlist:7"), collection("mix:daily:3", .mix)]
        #expect(s.allowsAutoplay(.liked) && s.allowsAutoplay(.lastPlaylist))
        #expect(s.allowsAutoplay(.playlist(1)) && s.allowsAutoplay(.playlist(7)))
        #expect(!s.allowsAutoplay(.playlist(2)))
        #expect(s.allowsAutoplay(.weekly) && s.allowsAutoplay(.mix("daily:3")))
        #expect(!s.allowsAutoplay(.mix("daily:1")))
        #expect(s.allowsAutoplay(.album("MPREb1")))
        // an album nobody played here: not from a tap, whatever the link says
        #expect(!s.allowsAutoplay(.album("MPREbSomeoneElse")))
        #expect(!WidgetMusicShelf().allowsAutoplay(.album("MPREb1")))
    }

    // MARK: Jump back in

    @Test func recentsAreNewestFirstEachOnceAndOnlyPlayable() {
        let plays: [WidgetMusicShelfBuilder.ContextPlay] = [
            .init(type: "playlist", id: "1", last: 100, plays: 3),
            .init(type: "search", id: nil, last: 900, plays: 1),
            .init(type: "album", id: "al", last: 500, plays: 9),
            .init(type: "radio", id: "mood:x", last: 800, plays: 2),
            .init(type: "mix", id: "weekly", last: 300, plays: 1),
            .init(type: "liked", id: nil, last: 700, plays: 4),
            .init(type: "playlist", id: "notanumber", last: 999, plays: 1),
            .init(type: "playlist", id: "1", last: 50, plays: 1),
        ]
        let r = WidgetMusicShelfBuilder.recents(plays)
        #expect(r.compactMap(\.token) == ["liked", "album:al", "mix:weekly", "playlist:1"])
        #expect(WidgetMusicShelfBuilder.recents(plays, limit: 2).count == 2)
    }

    @Test func theShelfResolvesWhatWasPlayed() {
        let now = at(2026, 12, 9, 18, 0, rome)
        let input = WidgetMusicShelfBuilder.Input(
            now: now, likedTitle: "Liked Songs", likedCount: 120, likedArtwork: "https://img/liked.jpg",
            playlists: [PlaylistSummary(id: 1, name: "Roadtrip", trackCount: 12, artworkUrls: ["https://img/p1.jpg"]),
                        PlaylistSummary(id: 2, name: "Focus", trackCount: 1, artworkUrls: [])],
            mixes: [mix("daily:2"), mix("weekly"), mix("daily:1"), mix("daily:3", tracks: 0)],
            contextPlays: [.init(type: "playlist", id: "9", last: ms(now) - 10, plays: 5),  // deleted since
                           .init(type: "album", id: "al", last: ms(now) - 20, plays: 9),
                           .init(type: "album", id: "gone", last: ms(now) - 25, plays: 1),     // nothing known about it
                           .init(type: "playlist", id: "1", last: ms(now) - 30, plays: 7),
                           .init(type: "mix", id: "weekly", last: ms(now) - 40, plays: 2)],
            albums: ["al": .init(title: "Abbey Road", artist: "The Beatles", artwork: "https://img/al.jpg")],
            todayMinutes: 42.7, weekMinutes: 310, topArtist: "Queen")
        let s = WidgetMusicShelfBuilder.build(input, calendar: rome, translator: tr)
        #expect(s.liked?.subtitle == "120 songs")
        #expect(s.liked?.artwork == "https://img/liked.jpg")
        #expect(s.playlists.map(\.title) == ["Roadtrip", "Focus"])
        #expect(s.playlists[1].subtitle == "1 song")
        #expect(s.playlists[0].plays == 7)
        #expect(s.playlists[0].lastPlayed == Date(timeIntervalSince1970: Double(ms(now) - 30) / 1000))
        #expect(s.playlists[1].artwork == nil)
        // the Weekly first, then the mixes in order; an empty mix is left out
        #expect(s.mixes.map(\.id) == ["mix:weekly", "mix:daily:1", "mix:daily:2"])
        #expect(s.mixes[0].title == Home.generatedTitle(id: "weekly", title: "weekly", tr))
        #expect(s.mixes[0].artwork == "https://img/weekly0.jpg")
        #expect(s.recents.map(\.id) == ["album:al", "playlist:1", "mix:weekly"])
        #expect(s.recents[0].title == "Abbey Road" && s.recents[0].subtitle == "The Beatles" && s.recents[0].kind == .album)
        #expect(s.stats?.todayMinutes == 42.7)
        #expect(s.stats?.topArtist == "Queen")
        #expect(s.stats?.day == rome.startOfDay(for: now))
    }

    @Test func noLikedSongsNoLikedTile() {
        let s = WidgetMusicShelfBuilder.build(.init(now: Date()), calendar: rome, translator: tr)
        #expect(s.liked == nil)
        #expect(WidgetMusicPicks.quickPlay(.liked, shelf: s).id == "liked")
    }

    @Test func jumpBackInLeavesLikedSongsOutWhenThereIsEnough() {
        var s = WidgetMusicShelf()
        s.recents = [collection("liked", .liked), collection("playlist:1"), collection("album:a", .album)]
        #expect(WidgetMusicPicks.jumpBackIn(s, limit: 2).map(\.id) == ["playlist:1", "album:a"])
        #expect(WidgetMusicPicks.jumpBackIn(s, limit: 4).map(\.id) == ["liked", "playlist:1", "album:a"])
    }

    // MARK: Playlists

    @Test func playlistsByMostPlayedOrRecent() {
        let d = { (h: Double) in Date(timeIntervalSince1970: h * 3600) }
        var s = WidgetMusicShelf()
        s.liked = collection("liked", .liked, plays: 5, last: d(1))
        s.playlists = [collection("playlist:1", plays: 2, last: d(9)),
                       collection("playlist:2", plays: 9, last: d(2)),
                       collection("playlist:3"),
                       collection("playlist:4", plays: 2, last: d(10)),
                       collection("playlist:5")]
        #expect(WidgetMusicPicks.playlists(s, order: .mostPlayed, limit: 4).map(\.id)
                == ["playlist:2", "liked", "playlist:4", "playlist:1"])
        #expect(WidgetMusicPicks.playlists(s, order: .recent, limit: 8).map(\.id)
                == ["playlist:4", "playlist:1", "playlist:2", "liked", "playlist:3", "playlist:5"])
        // never played: the library's order
        #expect(WidgetMusicPicks.playlists(s, order: .recent, limit: 6).suffix(2).map(\.id) == ["playlist:3", "playlist:5"])
    }

    @Test func chosenPlaylistsComeFirstThenTheRestFills() {
        var s = WidgetMusicShelf()
        s.playlists = [collection("playlist:1", plays: 9), collection("playlist:2", plays: 1), collection("playlist:3", plays: 5)]
        let picked = WidgetMusicPicks.playlists(s, chosen: ["playlist:2", "playlist:99", "playlist:2"], order: .mostPlayed, limit: 3)
        #expect(picked.map(\.id) == ["playlist:2", "playlist:1", "playlist:3"])
        #expect(WidgetMusicPicks.playlists(s, chosen: ["playlist:3", "playlist:2"], order: .mostPlayed, limit: 1).map(\.id)
                == ["playlist:3"])
    }

    // MARK: Quick Play

    @Test func quickPlayFallsBackToLikedSongs() {
        var s = WidgetMusicShelf()
        #expect(WidgetMusicPicks.quickPlay(.lastPlaylist, shelf: s).id == "liked")
        #expect(WidgetMusicPicks.quickPlay(.weekly, shelf: nil).id == "liked")
        s.playlists = [collection("playlist:1"), collection("playlist:2")]
        #expect(WidgetMusicPicks.quickPlay(.lastPlaylist, shelf: s).id == "playlist:1")
        s.recents = [collection("album:a", .album), collection("playlist:2")]
        #expect(WidgetMusicPicks.quickPlay(.lastPlaylist, shelf: s).id == "playlist:2")
        s.mixes = [collection("mix:daily:1", .mix)]
        #expect(WidgetMusicPicks.quickPlay(.weekly, shelf: s).id == "mix:daily:1")
        s.mixes.append(collection("mix:weekly", .mix))
        #expect(WidgetMusicPicks.quickPlay(.weekly, shelf: s).id == "mix:weekly")
    }

    // MARK: Stats

    @Test func weeksStartOnMonday() {
        // Wednesday 9 Dec 2026 → Monday 7 Dec; Sunday 13 Dec → still Monday 7 Dec; Monday 14 → itself
        #expect(wall(WidgetMusicStats.weekStart(at(2026, 12, 9, 18, 0, rome), calendar: rome), rome) == "2026-12-07 00:00")
        #expect(wall(WidgetMusicStats.weekStart(at(2026, 12, 13, 23, 0, rome), calendar: rome), rome) == "2026-12-07 00:00")
        #expect(wall(WidgetMusicStats.weekStart(at(2026, 12, 14, 0, 30, rome), calendar: rome), rome) == "2026-12-14 00:00")
        var sunday = rome
        sunday.firstWeekday = 1
        #expect(WidgetMusicStats.weekStart(at(2026, 12, 13, 12, 0, rome), calendar: sunday)
                == WidgetMusicStats.weekStart(at(2026, 12, 13, 12, 0, rome), calendar: rome))
    }

    @Test func statsGoBackToZeroOnANewDayOrWeek() {
        let wed = at(2026, 12, 9, 18, 0, rome)
        let s = WidgetMusicStats(day: rome.startOfDay(for: wed), weekStart: WidgetMusicStats.weekStart(wed, calendar: rome),
                                 todayMinutes: 42, weekMinutes: 300, topArtist: "Queen")
        #expect(s.today(at: wed, calendar: rome) == 42)
        let thu = at(2026, 12, 10, 8, 0, rome)
        #expect(s.today(at: thu, calendar: rome) == 0)
        #expect(s.week(at: thu, calendar: rome) == 300)
        #expect(s.topArtist(at: thu, calendar: rome) == "Queen")
        let nextMon = at(2026, 12, 14, 8, 0, rome)
        #expect(s.week(at: nextMon, calendar: rome) == 0)
        #expect(s.topArtist(at: nextMon, calendar: rome) == nil)
    }

    // MARK: Wording

    @Test func minutesRead() {
        #expect(WidgetMusicText.minutes(0) == "0 min")
        #expect(WidgetMusicText.minutes(42.9) == "42 min")
        #expect(WidgetMusicText.minutes(60) == "1 h")
        #expect(WidgetMusicText.minutes(65) == "1 h 5 min")
        #expect(WidgetMusicText.minutes(12 * 60 + 0.5) == "12 h")
        #expect(WidgetMusicText.minutes(-3) == "0 min")
        #expect(WidgetMusicText.minutes(.nan) == "0 min")
        #expect(WidgetMusicText.compactMinutes(42) == "42m")
        #expect(WidgetMusicText.compactMinutes(125) == "2h 5m")
        #expect(WidgetMusicText.compactMinutes(180) == "3h")
    }

    @Test func clockAndProgress() {
        #expect(WidgetMusicText.clock(0) == "0:00")
        #expect(WidgetMusicText.clock(187.9) == "3:07")
        #expect(WidgetMusicText.clock(3723) == "1:02:03")
        #expect(WidgetMusicText.fraction(elapsed: 50, duration: 200) == 0.25)
        #expect(WidgetMusicText.fraction(elapsed: 500, duration: 200) == 1)
        #expect(WidgetMusicText.fraction(elapsed: 50, duration: 0) == 0)
        #expect(WidgetMusicText.fraction(elapsed: nil, duration: 200) == 0)
    }

    @Test func theInlineLineShortens() {
        #expect(WidgetMusicText.inline(title: "Teardrop", artist: "Massive Attack, Liz Fraser")
                == ["♪ Teardrop — Massive Attack, Liz Fraser", "♪ Teardrop — Massive Attack", "♪ Teardrop"])
        #expect(WidgetMusicText.inline(title: "Teardrop", artist: "Massive Attack") == ["♪ Teardrop — Massive Attack", "♪ Teardrop"])
        #expect(WidgetMusicText.inline(title: "Teardrop", artist: " ") == ["♪ Teardrop"])
    }

    // MARK: Sidecar

    @Test func theSidecarCarriesTheShelfWithPicturesNotURLs() throws {
        let now = at(2026, 12, 9, 18, 0, rome)
        let shelf = WidgetMusicShelfBuilder.build(.init(
            now: now, likedCount: 3, likedArtwork: "https://img/liked.jpg",
            playlists: [PlaylistSummary(id: 1, name: "Roadtrip", trackCount: 12, artworkUrls: ["https://img/p1.jpg"])],
            contextPlays: [.init(type: "playlist", id: "1", last: ms(now), plays: 1)]), calendar: rome, translator: tr)
        let (side, jobs) = WidgetSidecarBuilder.build(.init(now: now, musicShelf: shelf), calendar: rome)
        let m = try #require(side.musicShelf)
        #expect(m.playlists.count == 1 && m.recents.count == 1)
        #expect(m.playlists[0].artwork == nil && m.playlists[0].image != nil)
        // the same playlist in two lists is one picture
        #expect(m.playlists[0].image == m.recents[0].image)
        #expect(Set(jobs.map(\.name)) == m.imageNames)
        #expect(jobs.contains { $0.source == .url("https://img/p1.jpg") })
        #expect(side.imageNames.isSuperset(of: m.imageNames))
        // round trip
        let back = try #require(WidgetSidecar.decode(try side.encoded()))
        #expect(back.musicShelf == m)
    }

    @Test func aCollectionThatDoesNotOpenMusicIsDropped() throws {
        var s = WidgetSidecar(generatedAt: Date())
        var shelf = WidgetMusicShelf()
        shelf.playlists = [collection("playlist:1"),
                           WidgetMusicCollection(id: "playlist:2", kind: .playlist, title: "x", subtitle: "", link: "nowfrog://open/journal/1"),
                           WidgetMusicCollection(id: "radio:1", kind: .playlist, title: "x", subtitle: "", link: "nowfrog://open/music")]
        shelf.liked = WidgetMusicCollection(id: "liked", kind: .liked, title: "L", subtitle: "", link: "https://example.com")
        s.musicShelf = shelf
        let clean = try #require(WidgetSidecarPrivacy.sanitized(s).musicShelf)
        #expect(clean.playlists.map(\.id) == ["playlist:1"])
        #expect(clean.liked == nil)
    }

    @Test func anOlderSidecarStillReads() throws {
        let old = #"{"version":1,"generatedAt":1796835600,"nowPlaying":{"title":"T","artist":"A","isPlaying":true,"link":"nowfrog://open/music"}}"#
        let s = try #require(WidgetSidecar.decode(Data(old.utf8)))
        #expect(s.musicShelf == nil)
        #expect(s.nowPlaying?.title == "T" && s.nowPlaying?.duration == nil && s.nowPlaying?.playingInterval == nil)
    }

    @Test func nowPlayingKnowsWhereTheTrackIs() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let t = track("x", art: "https://img/x.jpg")
        let playing = WidgetSidecarBuilder.build(.init(now: now, nowPlaying: .init(track: t, isPlaying: true, position: 30.4,
                                                                                     duration: 180, shuffle: true)),
                                                 calendar: rome).sidecar.nowPlaying
        let p = try #require(playing)
        #expect(p.duration == 180 && p.shuffle == true && p.elapsed == nil)
        #expect(p.startedAt == Date(timeIntervalSince1970: 999_970))
        #expect(p.playingInterval == Date(timeIntervalSince1970: 999_970)...Date(timeIntervalSince1970: 1_000_150))
        let paused = try #require(WidgetSidecarBuilder.build(.init(now: now, nowPlaying: .init(track: t, isPlaying: false, position: 30)),
                                                             calendar: rome).sidecar.nowPlaying)
        // unknown length from the player: the track's own
        #expect(paused.duration == 200 && paused.elapsed == 30 && paused.startedAt == nil && paused.playingInterval == nil)
    }

    // MARK: Library reads

    @Test func theLibraryCountsPlaysPerContext() async throws {
        let lib = try await MusicLibrary.open(path: ":memory:", now: { 1_000 })
        let a = track("a", art: "https://img/a.jpg", album: "Abbey Road", albumId: "al")
        let b = track("b")
        _ = try await lib.startPlay(a, startedAt: 100, context: PlayContext(type: .album, id: "al", title: "Abbey Road"))
        _ = try await lib.startPlay(b, startedAt: 200, context: PlayContext(type: .playlist, id: "1", title: "P"))
        _ = try await lib.startPlay(a, startedAt: 300, context: PlayContext(type: .album, id: "al", title: "Abbey Road"))
        _ = try await lib.startPlay(b, startedAt: 400, context: PlayContext(type: .search, title: "S"))
        _ = try await lib.startPlay(b, startedAt: 50, context: PlayContext(type: .playlist, id: "2", title: "Old"))
        let rows = try await lib.widgetContextPlays(sinceMs: 60)
        #expect(rows.map(\.token) == ["album:al", "playlist:1"])
        #expect(rows.first?.plays == 2 && rows.first?.last == 300)
        let albums = try await lib.widgetAlbums(["al", "nothing"])
        #expect(albums["al"] == .init(title: "Abbey Road", artist: "Aa", artwork: "https://img/a.jpg"))
        #expect(albums["nothing"] == nil)
        #expect(try await lib.widgetLikedArtwork() == nil)
        try await lib.like(a)
        #expect(try await lib.widgetLikedArtwork() == "https://img/a.jpg")
    }
}
