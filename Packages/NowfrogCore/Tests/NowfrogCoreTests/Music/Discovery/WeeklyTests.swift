import XCTest
@testable import NowfrogCore

private func songs(_ artistId: String, _ n: Int) -> [Track] {
    (0..<n).map { track("\(artistId)-\($0 + 1)", "Artista \(artistId)", title: "Canzone \(artistId) \($0 + 1)", artistId: artistId) }
}

private let seedIds = ["A1", "A2", "A3", "A4", "A5", "A6", "A7", "A8"]

/// 8 seed artists A1..A8 (the most played), then X (much played in the year, similar of every seed) and "Yname" without
/// id. Every seed Ai has similar Si-a, Si-b and X; every similar has a far Fi-*. All have 5 tracks by the same artist.
private func graph() -> FakeSourceData {
    var artists: [String: FakeArtist] = [:]
    var radio: [String: [Track]] = [:]
    for (i, a) in seedIds.enumerated() {
        let n = i + 1
        artists[a] = FakeArtist(topTracks: songs(a, 5), similar: [art("S\(n)a"), art("S\(n)b"), art("X")])
        artists["S\(n)a"] = FakeArtist(topTracks: songs("S\(n)a", 5), similar: [art("F\(n)a"), art(a)])
        artists["S\(n)b"] = FakeArtist(topTracks: songs("S\(n)b", 5), similar: [art("F\(n)b")])
        artists["F\(n)a"] = FakeArtist(topTracks: songs("F\(n)a", 5))
        artists["F\(n)b"] = FakeArtist(topTracks: songs("F\(n)b", 5))
        // Radio of the seed's most played track: tracks by the seed, X, Yname, heard and new.
        radio["top-\(a)"] = songs(a, 2) + songs("X", 2) + [track("y-\(a)", "Yname"), track("heard-\(a)", "Artista R\(n)", artistId: "R\(n)")] + songs("R\(n)", 3)
    }
    artists["X"] = FakeArtist(topTracks: songs("X", 5), similar: [art("A1")])
    return FakeSourceData(radio: radio, artists: artists)
}

private func library() -> FakeLibraryData {
    let top = seedIds.enumerated().map { ArtistPlays(artistId: $0.element, name: "Artista \($0.element)", plays: 100 - $0.offset) }
        + [ArtistPlays(artistId: "X", name: "Artista X", plays: 50), ArtistPlays(name: "Yname", plays: 40)]
    return FakeLibraryData(dislikes: [Dislike(trackId: "S3a-2", artistKey: "S3a")],
                           heard: seedIds.map { "heard-\($0)" } + ["S1a-1", "S2a-1", "F1a-1"],
                           topArtists: top,
                           topTracks: seedIds.map { track("top-\($0)", "Artista \($0)", artistId: $0) })
}

private let nowMs = utcMs(2026, 10, 16, 8)

@DiscoveryActor
private func runWeekly(_ lib: FakeLibraryData = library(), _ data: FakeSourceData = graph()) async -> (FakeDiscoverySource, Result<[Track], Error>) {
    let source = FakeDiscoverySource(data)
    let deps = GenerationDeps(source: source, library: FakeLibrary(lib), random: seededRandom(7), now: { nowMs }, translator: italian)
    do { return (source, .success(try await Weekly.build(deps))) } catch { return (source, .failure(error)) }
}

private func firstArtist(_ t: Track) -> String { t.artistId ?? t.artists[0] }

/// Port of SF `src/core/discovery/weekly.test.ts`.
final class WeeklyTests: XCTestCase {
    func test_buildWeekly_costanti_della_playlist() {
        XCTAssertEqual(Weekly.id, "weekly")
        XCTAssertEqual(Weekly.subtitle(30, italian), "30 brani mai ascoltati · nuova ogni lunedì")
        XCTAssertEqual(Weekly.subtitle(1, italian), "1 brano mai ascoltato · nuova ogni lunedì")
    }

    func test_buildWeekly_30_brani_mai_ascoltati_al_massimo_2_per_artista() async throws {
        try await onDiscovery {
            let out = try await runWeekly().1.get()
            XCTAssertEqual(out.count, 30)
            XCTAssertEqual(Set(trackIds(out)).count, 30)
            let heard = Set(library().heard ?? [])
            XCTAssertEqual(out.filter { heard.contains($0.id) }, [])
            XCTAssertFalse(trackIds(out).contains("S3a-2")) // Suggest less
            var perArtist: [String: Int] = [:]
            for t in out { perArtist[firstArtist(t), default: 0] += 1 }
            XCTAssertLessThanOrEqual(perArtist.values.max() ?? 0, 2)
            // There are tracks by the far artists too (similar of the similar).
            XCTAssertTrue(out.contains { firstArtist($0).hasPrefix("F") })
        }
    }

    func test_buildWeekly_esclude_gli_artisti_gia_molto_ascoltati() async throws {
        try await onDiscovery {
            let out = try await runWeekly().1.get()
            let excluded = Set(seedIds + ["X", "Yname"])
            XCTAssertEqual(out.filter { excluded.contains(firstArtist($0)) }, [])
        }
    }

    func test_buildWeekly_usa_al_massimo_8_artisti_seme_e_3_richieste_alla_volta() async throws {
        try await onDiscovery {
            var data = graph()
            data.defaultDelay = 1
            let (source, tracks) = await runWeekly(library(), data)
            _ = try tracks.get()
            XCTAssertLessThanOrEqual(source.maxInFlight, 3)
            let seedPages = source.calls.filter { $0.hasPrefix("getArtist:A") && $0.count == "getArtist:A1".count }
            XCTAssertEqual(Set(seedPages).count, 8)
        }
    }

    func test_buildWeekly_senza_ascolti_parte_dagli_artisti_seguiti_senza_seguiti_nessun_brano() async throws {
        try await onDiscovery {
            let followed = FakeLibraryData(dislikes: [], heard: [], topArtists: [], topTracks: [], followed: [art("A1"), art("A2")])
            let out = try await runWeekly(followed).1.get()
            XCTAssertGreaterThan(out.count, 0)
            XCTAssertEqual(out.filter { ["A1", "A2"].contains(firstArtist($0)) }, [])
            let (source, tracks) = await runWeekly(FakeLibraryData(topArtists: [], topTracks: [], followed: []))
            XCTAssertEqual(try tracks.get(), [])
            XCTAssertEqual(source.calls, [])
        }
    }

    func test_buildWeekly_lo_stesso_artista_con_e_senza_artistId_conta_una_volta_per_il_limite_di_2() async throws {
        try await onDiscovery {
            func q(_ n: Int, _ withId: Bool) -> Track { track("q\(n)", "Artista Q", title: "Pezzo Q \(n)", artistId: withId ? "Q" : nil) }
            func other(_ id: String) -> Track { track(id, "Artista \(id)", title: "Pezzo \(id)", artistId: id) }
            let data = FakeSourceData(radio: ["top-A1": [q(1, true), other("Z1"), q(2, false), other("Z2"), q(3, true), other("Y1"), q(4, false), other("Y2")]],
                                      artists: ["A1": FakeArtist(topTracks: [])])
            let lib = FakeLibraryData(topArtists: [ArtistPlays(artistId: "A1", name: "Artista A1", plays: 10)],
                                      topTracks: [track("top-A1", "Artista A1", artistId: "A1")])
            let out = try await runWeekly(lib, data).1.get()
            XCTAssertEqual(out.filter { $0.artists[0] == "Artista Q" }.count, 2)
            XCTAssertTrue(Set(trackIds(out)).isSuperset(of: ["Z1", "Z2", "Y1", "Y2"]))
        }
    }

    func test_buildWeekly_riempie_le_durate_dei_brani_scelti_che_non_le_hanno_brani_popolari_senza_durata() async throws {
        try await onDiscovery {
            var data = withZeroTopDurations(graph())
            data.durations = topTrackDurations(data, 111)
            let (source, tracks) = await runWeekly(library(), data)
            let out = try tracks.get()
            XCTAssertTrue(out.contains { $0.durationSec == 111 })
            for t in out { XCTAssertGreaterThan(t.durationSec, 0) }
            // Only the tracks without duration, once.
            let asked = source.durationIds.flatMap { $0 }
            XCTAssertEqual(asked.count, out.filter { $0.durationSec == 111 }.count)
            XCTAssertEqual(Set(asked).count, asked.count)
        }
    }

    func test_buildWeekly_se_le_durate_non_arrivano_i_brani_restano_a_0() async throws {
        try await onDiscovery {
            var data = withZeroTopDurations(graph())
            data.failures = ["getTrackDurations"]
            let out = try await runWeekly(library(), data).1.get()
            XCTAssertEqual(out.count, 30)
            XCTAssertTrue(out.contains { $0.durationSec == 0 })
        }
    }

    func test_buildWeekly_senza_rete_rifiuta() async throws {
        try await onDiscovery {
            var data = graph()
            data.failures = ["*"]
            let (_, tracks) = await runWeekly(library(), data)
            XCTAssertThrowsError(try tracks.get())
        }
    }

    func test_weeklySubtitle_in_inglese_singolare_e_plurale() {
        XCTAssertEqual(Weekly.subtitle(30, english), "30 songs you’ve never heard · new every Monday")
        XCTAssertEqual(Weekly.subtitle(1, english), "1 song you’ve never heard · new every Monday")
    }
}
