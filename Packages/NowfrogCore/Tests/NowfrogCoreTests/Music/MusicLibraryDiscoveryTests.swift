import XCTest
@testable import NowfrogCore

/// Port of the SF `src/core/library/library.test.ts` cases for the discovery's library functions
/// (MusicLibrary+Discovery.swift): remote images, mood titles, dislikes, play stats, settings, generated playlists.
final class MusicLibraryDiscoveryTests: XCTestCase {
    final class Tick: @unchecked Sendable {
        private let lock = NSLock()
        private var ms: Int64 = 1_000
        func next() -> Int64 { lock.lock(); defer { lock.unlock() }; ms += 1; return ms }
    }

    /// SF beforeEach: migrated in-memory db, clock from 1000 incremented at every read.
    func lib() async throws -> MusicLibrary {
        let tick = Tick()
        return try await MusicLibrary.open(path: ":memory:", now: { tick.next() })
    }

    func track(_ id: String, artists: [String]? = nil, artistId: String? = nil, durationSec: Int = 200) -> Track {
        Track(id: id, title: "Titolo \(id)", artists: artists ?? ["Artista \(id)"], durationSec: durationSec, artistId: artistId)
    }

    func ids(_ ts: [Track]) -> [String] { ts.map(\.id) }

    func play(_ l: MusicLibrary, _ trackId: String, _ startedAt: Int64, counted: Bool = true) async throws {
        try await l.recordPlay(Play(trackId: trackId, startedAt: startedAt, listenedSec: counted ? 60 : 5, counted: counted, skipped: !counted))
    }

    func test_v11_immagini_remote_salvate_per_tipo_e_chiave_anche_senza_url() async throws {
        let l = try await lib()
        try await l.saveRemoteImage(.artist, "UC1", "https://img/a1")
        try await l.saveRemoteImage(.artist, "UC2", nil)
        try await l.saveRemoteImage(.mood, "UC1", "https://img/m1")
        try await l.saveRemoteImage(.artist, "UC1", "https://img/a1b")
        let got = try await l.remoteImages(.artist, ["UC1", "UC2", "UC3"])
        XCTAssertEqual(got["UC1"]?.url, "https://img/a1b")
        XCTAssertNotNil(got["UC2"])
        XCTAssertNil(got["UC2"]?.url)
        XCTAssertNil(got["UC3"])
        let mood = try await l.remoteImages(.mood, ["UC1"])
        XCTAssertEqual(mood["UC1"]?.url, "https://img/m1")
        let none = try await l.remoteImages(.mood, [])
        XCTAssertEqual(none.count, 0)
    }

    func test_v9_titoli_dei_mood_upsert_e_indice_coprente_su_plays() async throws {
        let l = try await lib()
        try await l.saveMoodTitle("p1", "Chill")
        try await l.saveMoodTitle("p1", "Relax")
        let titles = try await l.db.query("SELECT title FROM mood_titles").map { $0["title"]?.string }
        XCTAssertEqual(titles, ["Relax"])
        let idx = try await l.db.query("PRAGMA index_list(plays)").compactMap { $0["name"]?.string }
        XCTAssertTrue(idx.contains("plays_time_cover"))
    }

    // MARK: v3: discovery

    func test_v3_dislike_salva_il_brano_e_la_chiave_artista() async throws {
        let l = try await lib()
        try await l.dislike(track("a", artists: ["Calcutta"], artistId: "UC1"))
        try await l.dislike(track("b", artists: ["Coez"]))
        // the first artist lowercased too: the same artist with and without id counts together
        var all = try await l.dislikes()
        XCTAssertEqual(all, [Dislike(trackId: "a", artistKey: "UC1", artistName: "calcutta"), Dislike(trackId: "b", artistKey: "coez", artistName: "coez")])
        let b = try await l.track("b")
        XCTAssertEqual(b?.artists, ["Coez"])
        var a = try await l.isDisliked("a")
        XCTAssertTrue(a)
        let z = try await l.isDisliked("zzz")
        XCTAssertFalse(z)
        try await l.undislike("a")
        a = try await l.isDisliked("a")
        XCTAssertFalse(a)
        all = try await l.dislikes()
        XCTAssertEqual(all, [Dislike(trackId: "b", artistKey: "coez", artistName: "coez")])
    }

    func test_v3_topArtists_conta_solo_gli_ascolti_contati_dal_momento_indicato() async throws {
        let l = try await lib()
        for t in [track("a", artists: ["A"], artistId: "UC_A"), track("b", artists: ["B"], artistId: "UC_B"), track("c", artists: ["C"], artistId: "UC_C")] {
            try await l.saveTrack(t)
        }
        try await play(l, "a", 50)
        try await play(l, "a", 100)
        try await play(l, "a", 110)
        try await play(l, "a", 120)
        try await play(l, "b", 130)
        try await play(l, "c", 140, counted: false)
        try await play(l, "c", 150, counted: false)
        let ten = try await l.topArtists(since: 100, limit: 10)
        XCTAssertEqual(ten, [ArtistPlays(artistId: "UC_A", name: "A", plays: 3), ArtistPlays(artistId: "UC_B", name: "B", plays: 1)])
        let one = try await l.topArtists(since: 100, limit: 1)
        XCTAssertEqual(one, [ArtistPlays(artistId: "UC_A", name: "A", plays: 3)])
    }

    func test_v3_topArtists_a_parita_vince_l_ascolto_piu_recente() async throws {
        let l = try await lib()
        try await l.saveTrack(track("a", artists: ["A"], artistId: "UC_A"))
        try await l.saveTrack(track("b", artists: ["B"], artistId: "UC_B"))
        try await play(l, "a", 100)
        try await play(l, "b", 200)
        let names = try await l.topArtists(since: 0, limit: 10).map(\.name)
        XCTAssertEqual(names, ["B", "A"])
    }

    func test_v3_topArtists_raggruppa_per_nome_quando_manca_artist_id() async throws {
        let l = try await lib()
        try await l.saveTrack(track("g1", artists: ["Gazzelle"]))
        try await l.saveTrack(track("g2", artists: ["gazzelle"]))
        try await play(l, "g1", 100)
        try await play(l, "g2", 200)
        let top = try await l.topArtists(since: 0, limit: 10)
        XCTAssertEqual(top, [ArtistPlays(name: "gazzelle", plays: 2)])
    }

    func test_v3_topTracks_ordina_per_ascolti_contati() async throws {
        let l = try await lib()
        for id in ["a", "b", "c"] { try await l.saveTrack(track(id)) }
        try await play(l, "a", 100)
        try await play(l, "b", 110)
        try await play(l, "b", 120)
        try await play(l, "c", 130, counted: false)
        try await play(l, "c", 140, counted: false)
        try await play(l, "a", 10)
        let ten = try await l.topTracks(since: 50, limit: 10)
        XCTAssertEqual(ids(ten), ["b", "a"])
        let one = try await l.topTracks(since: 50, limit: 1)
        XCTAssertEqual(ids(one), ["b"])
    }

    func test_v3_heardTrackIds_contiene_solo_brani_con_ascolti_contati() async throws {
        let l = try await lib()
        for id in ["a", "b"] { try await l.saveTrack(track(id)) }
        try await play(l, "a", 1)
        try await play(l, "b", 2, counted: false)
        let heard = try await l.heardTrackIds()
        XCTAssertEqual(heard, ["a"])
    }

    /// SF also checks `loadPlayerSnapshot()` is undefined: the Swift library has no player snapshot (skipped part).
    func test_v3_impostazioni_getSetting_assente_e_undefined_setSetting_sovrascrive() async throws {
        let l = try await lib()
        let missing = try await l.setting(DiscoverySettings.familiarity)
        XCTAssertNil(missing)
        try await l.setSetting(DiscoverySettings.familiarity, "30")
        try await l.setSetting(DiscoverySettings.familiarity, "60")
        let value = try await l.setting(DiscoverySettings.familiarity)
        XCTAssertEqual(value, "60")
        XCTAssertEqual(DiscoverySettings.autoplay, "discovery.autoplay")
        XCTAssertEqual(DiscoverySettings.onboardingDone, "onboarding.done")
    }

    func test_v3_playlist_generata_salva_e_rilegge_con_i_brani_nell_ordine() async throws {
        let l = try await lib()
        let none = try await l.generatedPlaylist("mix")
        XCTAssertNil(none)
        try await l.saveGeneratedPlaylist(GeneratedPlaylist(id: "mix", title: "Mix", subtitle: "Sub", periodKey: "2026-W46", tracks: [track("b"), track("a")], generatedAt: 5))
        try await l.saveGeneratedPlaylist(GeneratedPlaylist(id: "mix", title: "Mix 2", subtitle: "Sub", periodKey: "2026-W46", tracks: [track("c"), track("a"), track("b")], generatedAt: 5))
        let p = try await l.generatedPlaylist("mix")
        XCTAssertEqual(p?.title, "Mix 2")
        XCTAssertEqual(ids(p?.tracks ?? []), ["c", "a", "b"])
        XCTAssertEqual(p?.generatedAt, 5)
    }

    func test_v3_deleteGeneratedPlaylist_toglie_solo_la_playlist_indicata() async throws {
        let l = try await lib()
        for id in ["daily:1", "daily:2"] {
            try await l.saveGeneratedPlaylist(GeneratedPlaylist(id: id, title: "Mix", subtitle: "Sub", periodKey: "2026-11-15", tracks: [track("a")], generatedAt: 5))
        }
        try await l.deleteGeneratedPlaylist("daily:2")
        try await l.deleteGeneratedPlaylist("assente")
        let gone = try await l.generatedPlaylist("daily:2")
        XCTAssertNil(gone)
        let kept = try await l.generatedPlaylist("daily:1")
        XCTAssertEqual(kept?.id, "daily:1")
    }

    // MARK: startPlay / finishPlay

    func test_startPlay_finishPlay_le_statistiche_e_la_scoperta_ignorano_le_righe_non_contate() async throws {
        let l = try await lib()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        _ = try await l.startPlay(track("a", artists: ["X"]), startedAt: now, context: nil)
        let id = try await l.startPlay(track("b", artists: ["Y"]), startedAt: now, context: nil)
        try await l.finishPlay(id, track("b", artists: ["Y"]), Play(trackId: "b", startedAt: now, listenedSec: 4, counted: false, skipped: true))
        let tracks = try await l.topTracks(since: 0, limit: 10)
        XCTAssertEqual(tracks, [])
        let artists = try await l.topArtists(since: 0, limit: 10)
        XCTAssertEqual(artists, [])
        let recent = try await l.recentTracks(limit: 10)
        XCTAssertEqual(ids(recent).sorted(), ["a", "b"])
    }
}
