import XCTest
@testable import NowfrogCore

private func content(_ title: String, _ ids: [String]) -> GeneratedContent {
    GeneratedContent(title: title, subtitle: "Sottotitolo", tracks: ids.map { track($0, "Artista \($0)") })
}
private func idsOf(_ p: GeneratedPlaylist?) -> [String]? { p?.tracks.map(\.id) }
private let opts: @Sendable () -> Int64 = { 42 }
private struct NetworkDown: Error {}

@DiscoveryActor
private final class DurationsFake: TrackDurationSource {
    let impl: @DiscoveryActor @Sendable ([String]) async throws -> [String: Int]
    init(_ impl: @escaping @DiscoveryActor @Sendable ([String]) async throws -> [String: Int]) { self.impl = impl }
    func getTrackDurations(_ ids: [String]) async throws -> [String: Int] { try await impl(ids) }
}

/// Port of SF `src/core/discovery/generated.test.ts` (in-memory SQLite library, as SF openTestDb + migrate).
final class GeneratedTests: XCTestCase {
    // MARK: ensureGenerated

    func test_ensureGenerated_stessa_chiave_non_ricostruisce() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let calls = Calls()
            let build: Generated.Build = { _ in calls.hit(); return content("Scoperte", ["a", "b"]) }
            let first = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts, build)
            let c = content("Scoperte", ["a", "b"])
            XCTAssertEqual(first, GeneratedPlaylist(id: "weekly", title: c.title, subtitle: c.subtitle, periodKey: "2026-11-16", tracks: c.tracks, generatedAt: 42))
            let again = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts, build)
            XCTAssertEqual(again, first)
            XCTAssertEqual(calls.count, 1)
            // New key: rebuilt and saved.
            let next = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: opts) { _ in content("Scoperte", ["c"]) }
            XCTAssertEqual(idsOf(next), ["c"])
            let saved = try await lib.generatedPlaylist("weekly")
            XCTAssertEqual(saved?.periodKey, "2026-11-23")
        }
    }

    func test_ensureGenerated_rigenerazione_fallita_tiene_la_playlist_precedente() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            _ = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts) { _ in content("Scoperte", ["a"]) }
            let failing: [Generated.Build] = [
                { _ in throw NetworkDown() },
                { _ in nil },
                { _ in content("Scoperte", []) },
            ]
            for build in failing {
                let p = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: opts, build)
                XCTAssertEqual(p?.periodKey, "2026-11-16")
                XCTAssertEqual(idsOf(p), ["a"])
            }
            let saved = try await lib.generatedPlaylist("weekly")
            XCTAssertEqual(saved?.periodKey, "2026-11-16")
        }
    }

    func test_ensureGenerated_senza_playlist_precedente_un_fallimento_restituisce_null() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let p = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16") { _ in throw NetworkDown() }
            XCTAssertNil(p)
            let saved = try await lib.generatedPlaylist("weekly")
            XCTAssertNil(saved)
        }
    }

    func test_ensureGenerated_due_chiamate_insieme_costruiscono_una_volta_sola() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let gate = Gate()
            let calls = Calls()
            let build: Generated.Build = { _ in
                calls.hit()
                await gate.wait()
                return content("Scoperte", ["a"])
            }
            let one = spawn { try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts, build) }
            let two = spawn { try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts, build) }
            gate.release()
            let a = try await awaited(one)
            let b = try await awaited(two)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(a, b)
            XCTAssertEqual(idsOf(a), ["a"])
            // Once the build is over, a new key starts again.
            _ = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: opts, build)
            XCTAssertEqual(calls.count, 2)
        }
    }

    func test_ensureGenerated_una_costruzione_oltre_60_s_conta_come_fallita_e_non_salva_il_risultato_tardivo() async throws {
        let lib = try await openMemoryLibrary()
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            _ = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-16", now: opts) { _ in content("Scoperte", ["a"]) }
            let deadlineHit = Box(false)
            let finishLate = Gate()
            let p = spawn {
                try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: opts) { deadline in
                    deadline.onFire { deadlineHit.value = true }
                    await finishLate.wait()
                    return content("Tardiva", ["z"])
                }
            }
            await clock.advance(Generated.generationTimeoutMs - 1)
            XCTAssertNil(p.value)
            await clock.advance(1)
            XCTAssertEqual(idsOf(try settled(p)), ["a"])
            XCTAssertEqual(deadlineHit.value, true)
            finishLate.release()
            await clock.advance(0)
            let saved = try await lib.generatedPlaylist("weekly")
            XCTAssertEqual(saved?.periodKey, "2026-11-16")
        }
    }

    // MARK: after a failed generation

    func test_dopo_una_generazione_fallita_non_si_riprova_per_30_minuti_ogni_ritorno_in_primo_piano_poi_si() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let t = TestNow(1_000_000)
            let calls = Calls()
            let build: Generated.Build = { _ in calls.hit(); throw NetworkDown() }
            _ = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: t.ms, build)
            t.value += Generated.retryAfterFailureMs - 1
            let none = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: t.ms, build)
            XCTAssertNil(none)
            XCTAssertEqual(calls.count, 1)
            // other playlists are not touched
            let other = try await Generated.ensureGenerated(lib, id: "other", periodKey: "2026-11-23", now: t.ms) { _ in content("Altra", ["o"]) }
            XCTAssertEqual(idsOf(other), ["o"])
            t.value += 1
            let ok = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: t.ms) { _ in content("Scoperte", ["a"]) }
            XCTAssertEqual(idsOf(ok), ["a"])
        }
    }

    func test_dopo_una_generazione_fallita_anche_il_tempo_scaduto_conta_come_fallimento() async throws {
        let lib = try await openMemoryLibrary()
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let t = TestNow(0)
            let never = Gate()
            let p = spawn {
                try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: t.ms) { _ in await never.wait(); return nil }
            }
            await clock.advance(Generated.generationTimeoutMs)
            _ = try settled(p)
            let calls = Calls()
            t.value = 60_000
            let again = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: t.ms) { _ in calls.hit(); return content("Scoperte", ["a"]) }
            XCTAssertNil(again)
            XCTAssertEqual(calls.count, 0)
        }
    }

    func test_dopo_una_generazione_fallita_una_risposta_vuota_nessun_seme_non_blocca_la_generazione_successiva() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let clock: @Sendable () -> Int64 = { 5 }
            _ = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: clock) { _ in nil }
            let ok = try await Generated.ensureGenerated(lib, id: "weekly", periodKey: "2026-11-23", now: clock) { _ in content("Scoperte", ["a"]) }
            XCTAssertEqual(idsOf(ok), ["a"])
        }
    }

    func test_dopo_una_generazione_fallita_vale_anche_per_gli_insiemi_Mix_giornalieri() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let t = TestNow(0)
            _ = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: t.ms) { _ in throw NetworkDown() }
            let calls = Calls()
            let build: Generated.BuildSet = { _ in calls.hit(); return [content("Mix 1", ["a"])] }
            t.value = Generated.retryAfterFailureMs - 1
            let none = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: t.ms, build)
            XCTAssertEqual(none, [])
            XCTAssertEqual(calls.count, 0)
            t.value = Generated.retryAfterFailureMs
            let set = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: t.ms, build)
            XCTAssertEqual(set.map(\.id), ["daily:1"])
        }
    }

    // MARK: ensureGeneratedSet

    func test_ensureGeneratedSet_salva_un_insieme_daily_N_con_la_stessa_chiave_e_non_lo_ricostruisce_nello_stesso_giorno() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let calls = Calls()
            let build: Generated.BuildSet = { _ in calls.hit(); return [content("Mix 1", ["a"]), content("Mix 2", ["b"])] }
            let set = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts, build)
            XCTAssertEqual(set.map { [$0.id, $0.title, $0.periodKey] }, [["daily:1", "Mix 1", "2026-11-15"], ["daily:2", "Mix 2", "2026-11-15"]])
            let again = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts, build)
            XCTAssertEqual(again, set)
            XCTAssertEqual(calls.count, 1)
        }
    }

    func test_ensureGeneratedSet_con_meno_mix_del_giorno_prima_i_daily_N_in_piu_spariscono() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let four = ["a", "b", "c", "d"].enumerated().map { content("Mix \($0.offset + 1)", [$0.element]) }
            _ = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-14", now: opts) { _ in four }
            let d4 = try await lib.generatedPlaylist("daily:4")
            XCTAssertEqual(d4?.title, "Mix 4")
            let three = ["e", "f", "g"].enumerated().map { content("Mix \($0.offset + 1)", [$0.element]) }
            let set = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts) { _ in three }
            XCTAssertEqual(set.map(\.id), ["daily:1", "daily:2", "daily:3"])
            XCTAssertEqual(set.map { idsOf($0) ?? [] }, [["e"], ["f"], ["g"]])
            let gone = try await lib.generatedPlaylist("daily:4")
            XCTAssertNil(gone)
            // Read again the same day: still three.
            let again = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts) { _ in [] }
            XCTAssertEqual(again.map(\.id), ["daily:1", "daily:2", "daily:3"])
        }
    }

    func test_ensureGeneratedSet_un_mix_vuoto_si_salta_e_i_successivi_scalano() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let set = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts) { _ in
                [content("Mix 1", ["a"]), content("Mix 2", []), content("Mix 3", ["c"])]
            }
            XCTAssertEqual(set.map(\.id), ["daily:1", "daily:2"])
            XCTAssertEqual(set.map { idsOf($0) ?? [] }, [["a"], ["c"]])
        }
    }

    func test_ensureGeneratedSet_rigenerazione_fallita_tiene_l_insieme_precedente() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            _ = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-14", now: opts) { _ in
                [content("Mix 1", ["a"]), content("Mix 2", ["b"])]
            }
            let builds: [Generated.BuildSet] = [
                { _ in throw NetworkDown() },
                { _ in [] },
                { _ in [content("Mix 1", [])] },
            ]
            for build in builds {
                let set = try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts, build)
                XCTAssertEqual(set.map { [$0.id, $0.periodKey] }, [["daily:1", "2026-11-14"], ["daily:2", "2026-11-14"]])
            }
        }
    }

    func test_ensureGeneratedSet_due_chiamate_insieme_costruiscono_una_volta_sola() async throws {
        let lib = try await openMemoryLibrary()
        try await onDiscovery {
            let calls = Calls()
            let build: Generated.BuildSet = { _ in calls.hit(); return [content("Mix 1", ["a"])] }
            let one = spawn { try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts, build) }
            let two = spawn { try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts, build) }
            let a = try await awaited(one)
            let b = try await awaited(two)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(a, b)
        }
    }

    func test_ensureGeneratedSet_un_insieme_oltre_60_s_conta_come_fallito() async throws {
        let lib = try await openMemoryLibrary()
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let never = Gate()
            let p = spawn {
                try await Generated.ensureGeneratedSet(lib, prefix: "daily", max: 4, periodKey: "2026-11-15", now: opts) { _ in await never.wait(); return [] }
            }
            await clock.advance(Generated.generationTimeoutMs)
            XCTAssertEqual(try settled(p), [])
        }
    }

    // MARK: fillDurations

    private func zero(_ id: String) -> Track {
        var t = track(id, "Artista \(id)")
        t.durationSec = 0
        return t
    }

    func test_fillDurations_chiede_solo_i_brani_a_0_una_volta_per_id_e_lascia_0_a_quelli_senza_risposta() async throws {
        let input = [zero("a"), track("b", "B"), zero("c"), zero("a")]
        try await onDiscovery {
            let asked = Box<[[String]]>([])
            let source = DurationsFake { ids in
                asked.value!.append(ids)
                var out: [String: Int] = [:]
                for id in ids where id != "c" { out[id] = 150 }
                return out
            }
            let out = await Generated.fillDurations(source, input)
            XCTAssertEqual(out.map(\.durationSec), [150, 200, 0, 150])
            XCTAssertEqual(asked.value!.flatMap { $0 }, ["a", "c"])
        }
    }

    func test_fillDurations_a_gruppi_allo_scadere_del_tempo_tiene_le_durate_gia_arrivate() async throws {
        let tracks = (0..<25).map { zero("t\($0)") }
        try await onDiscovery {
            let calls = Calls()
            let never = Gate()
            // The first group answers, the second never.
            let source = DurationsFake { ids in
                calls.hit()
                if calls.count == 1 { return Dictionary(uniqueKeysWithValues: ids.map { ($0, 120) }) }
                await never.wait()
                return [:]
            }
            let out = await Generated.fillDurations(source, tracks, timeoutMs: 50)
            XCTAssertGreaterThan(out.filter { $0.durationSec == 120 }.count, 0)
            XCTAssertGreaterThan(out.filter { $0.durationSec == 0 }.count, 0)
        }
    }

    func test_fillDurations_al_massimo_30_brani_per_generazione_i_primi_della_lista() async throws {
        let tracks = (0..<80).map { zero("t\($0)") }
        try await onDiscovery {
            let asked = Box<[String]>([])
            let source = DurationsFake { ids in
                asked.value!.append(contentsOf: ids)
                return Dictionary(uniqueKeysWithValues: ids.map { ($0, 150) })
            }
            let out = await Generated.fillDurations(source, tracks)
            XCTAssertEqual(Generated.maxDurationLookups, 30)
            XCTAssertEqual(asked.value!, tracks.prefix(30).map(\.id))
            XCTAssertTrue(out.prefix(30).allSatisfy { $0.durationSec == 150 })
            XCTAssertTrue(out.dropFirst(30).allSatisfy { $0.durationSec == 0 })
        }
    }

    func test_fillDurations_un_errore_della_sorgente_lascia_le_durate_a_0() async throws {
        let input = [zero("a")]
        try await onDiscovery {
            let source = DurationsFake { _ in throw NetworkDown() }
            let out = await Generated.fillDurations(source, input)
            XCTAssertEqual(out.map(\.durationSec), [0])
        }
    }
}
