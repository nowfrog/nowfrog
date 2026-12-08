import XCTest
@testable import NowfrogCore

private func album(_ id: String, _ artist: String, artistId: String? = nil, year: String? = nil, kind: ReleaseKind? = nil) -> AlbumSummary {
    AlbumSummary(id: id, title: "Titolo \(id)", artists: [artist], artistId: artistId, year: year, kind: kind)
}
private func artNamed(_ id: String, _ name: String? = nil) -> ArtistSummary { ArtistSummary(id: id, name: name ?? id) }
private let now = romeDate(2026, 10, 15, 12)

@DiscoveryActor
private func runReleases(_ lib: FakeLibraryData, _ data: FakeSourceData) async -> (FakeDiscoverySource, Result<[NewRelease], Error>) {
    let source = FakeDiscoverySource(data)
    do {
        let r = try await NewReleases.collect(source: source, library: FakeLibrary(lib), now: now, calendar: romeCalendar)
        return (source, .success(r.releases))
    } catch {
        return (source, .failure(error))
    }
}

private func summary(_ rs: [NewRelease]) -> [[String]] { rs.map { [$0.id, $0.reason.rawValue] } }

/// Port of SF `src/core/discovery/newReleases.test.ts`.
final class NewReleasesTests: XCTestCase {
    func test_collectNewReleases_mette_prima_le_uscite_degli_artisti_seguiti() async throws {
        try await onDiscovery {
            let (_, releases) = await runReleases(
                FakeLibraryData(topArtists: [ArtistPlays(artistId: "L", name: "Elodie", plays: 9), ArtistPlays(name: "Senza Id", plays: 3)],
                                followed: [artNamed("F", "Fabri"), artNamed("G", "Gemitaiz")]),
                FakeSourceData(artists: ["F": FakeArtist(), "G": FakeArtist()], newReleases: [
                    album("r1", "Elodie", artistId: "L", kind: .single),
                    album("r2", "Fabri", artistId: "F", kind: .album),
                    album("r3", "Sconosciuto", artistId: "Z"),
                    album("r4", "gemitaiz"), // without artistId: recognized by name
                    album("r5", "Senza Id"),
                ]))
            let out = try releases.get()
            XCTAssertEqual(summary(out), [["r2", "followed"], ["r4", "followed"], ["r1", "listened"], ["r5", "listened"]])
            // The release's fields stay.
            XCTAssertEqual(out[0].title, "Titolo r2")
            XCTAssertEqual(out[0].kind, .album)
            XCTAssertEqual(out[0].artistId, "F")
        }
    }

    func test_collectNewReleases_aggiunge_l_uscita_dell_anno_di_un_artista_seguito_assente_dalla_griglia() async throws {
        try await onDiscovery {
            let (_, releases) = await runReleases(
                FakeLibraryData(followed: [artNamed("H", "Halsey"), artNamed("I", "Irama"), artNamed("F", "Fabri")]),
                FakeSourceData(artists: [
                    "H": FakeArtist(name: "Halsey",
                                    albums: [album("h-a1", "", year: "2026"), album("h-a2", "", year: "2026")],
                                    singles: [album("h-s0", "", year: "2025"), album("h-s1", "", year: "2026"), album("h-s2", "", year: "2026")]),
                    "I": FakeArtist(albums: [album("i-a1", "Irama", year: "2025")]),
                    "F": FakeArtist(albums: [album("grid-F", "Fabri", artistId: "F", year: "2026")]),
                ], newReleases: [album("grid-F", "Fabri", artistId: "F")]))
            let out = try releases.get()
            XCTAssertEqual(summary(out), [["grid-F", "followed"], ["h-a1", "followed"], ["h-s1", "followed"]])
            // From the artist page: artist and id completed if missing.
            XCTAssertEqual(out[1].artists, ["Halsey"])
            XCTAssertEqual(out[1].artistId, "H")
            XCTAssertEqual(out[1].year, "2026")
        }
    }

    func test_collectNewReleases_al_massimo_15_artisti_seguiti_e_20_uscite() async throws {
        try await onDiscovery {
            let followed = (0..<20).map { artNamed("A\($0)") }
            var artists: [String: FakeArtist] = [:]
            for a in followed {
                artists[a.id] = FakeArtist(albums: [album("\(a.id)-al", a.id, year: "2026")], singles: [album("\(a.id)-si", a.id, year: "2026")])
            }
            let (source, releases) = await runReleases(FakeLibraryData(followed: followed), FakeSourceData(artists: artists, newReleases: []))
            let out = try releases.get()
            XCTAssertEqual(out.count, 20)
            XCTAssertEqual(source.calls.filter { $0.hasPrefix("getArtist:") }.count, 15)
            // The artist pages are for the releases: never the extra request for the top tracks' durations.
            for o in source.artistOpts { XCTAssertEqual(o, ArtistOptions(topTrackDurations: false)) }
        }
    }

    func test_collectNewReleases_una_pagina_artista_che_fallisce_non_blocca_le_altre_senza_rete_rifiuta() async throws {
        try await onDiscovery {
            let data = FakeSourceData(artists: ["G": FakeArtist(albums: [album("g1", "G", year: "2026")])],
                                      newReleases: [album("r2", "Fabri", artistId: "F")], failures: ["getArtist:F"])
            let ok = try await runReleases(FakeLibraryData(followed: [artNamed("F"), artNamed("G")]), data).1.get()
            XCTAssertEqual(summary(ok), [["r2", "followed"], ["g1", "followed"]])
            let (_, offline) = await runReleases(FakeLibraryData(followed: [artNamed("F")]), FakeSourceData(failures: ["*"]))
            XCTAssertThrowsError(try offline.get())
        }
    }

    func test_collectNewReleases_senza_seguiti_ne_ascolti_nessuna_uscita() async throws {
        try await onDiscovery {
            let out = try await runReleases(FakeLibraryData(), FakeSourceData(newReleases: [album("r1", "X", artistId: "X")])).1.get()
            XCTAssertEqual(out, [])
        }
    }
}
