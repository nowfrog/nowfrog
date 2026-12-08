import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/insights.test.ts`.
final class InsightsTests: XCTestCase {
    private let DAY: Int64 = 86_400_000

    /// Minutes per hour (24 entries) with the given values at the given hours.
    private func hours(_ values: [Int: Double]) -> [Double] {
        var out = Array(repeating: 0.0, count: 24)
        for (h, v) in values { out[h] = v }
        return out
    }

    // MARK: bands and personality

    func test_BANDS_e_bandOf() {
        XCTAssertEqual(Insights.bands, [
            .morning: BandHours(from: 5, to: 12), .afternoon: BandHours(from: 12, to: 18),
            .evening: BandHours(from: 18, to: 23), .night: BandHours(from: 23, to: 5),
        ])
        let expected: [(Int, StatsBand)] = [(0, .night), (4, .night), (5, .morning), (11, .morning), (12, .afternoon),
                                            (17, .afternoon), (18, .evening), (22, .evening), (23, .night)]
        for (h, band) in expected { XCTAssertEqual(Insights.bandOf(h), band, String(h)) }
    }

    func test_bandMinutes_somma_le_ore_di_ogni_fascia() {
        XCTAssertEqual(Insights.bandMinutes(hours([6: 1, 13: 2, 19: 3, 23: 4, 2: 5])),
                       [.morning: 1, .afternoon: 2, .evening: 3, .night: 9])
    }

    func test_personality_minuti_soprattutto_alle_22_evening() {
        XCTAssertEqual(Insights.personality(hours([22: 50, 9: 10, 15: 20])), .evening)
    }

    func test_personality_alle_23_e_alle_2_night() {
        XCTAssertEqual(Insights.personality(hours([23: 20, 2: 20, 20: 30])), .night)
    }

    func test_personality_tutto_0_null_a_parita_vince_l_ordine() {
        XCTAssertNil(Insights.personality(hours([:])))
        XCTAssertEqual(Insights.personality(hours([9: 10, 20: 10])), .morning)
        XCTAssertEqual(Insights.personality(hours([13: 10, 23: 10])), .afternoon)
    }

    // MARK: streak

    func test_streak_la_serie_in_corso_conta_oggi_se_c_e_altrimenti_parte_da_ieri() {
        let d: Int64 = 20_000
        XCTAssertEqual(Insights.streak([d - 2, d - 1, d], today: d).current, 3)
        XCTAssertEqual(Insights.streak([d - 2, d - 1], today: d).current, 2)
        XCTAssertEqual(Insights.streak([d - 3], today: d).current, 0)
        XCTAssertEqual(Insights.streak([], today: d), StatsStreak(current: 0, best: 0))
    }

    func test_streak_best_e_la_serie_piu_lunga() {
        let d: Int64 = 20_000
        XCTAssertEqual(Insights.streak([d - 20, d - 19, d - 18, d - 17, d - 10, d - 1, d], today: d), StatsStreak(current: 2, best: 4))
        XCTAssertEqual(Insights.streak([d - 3], today: d), StatsStreak(current: 0, best: 1))
    }

    // MARK: rings

    func test_rings_frazioni_sugli_obiettivi() {
        XCTAssertEqual(Insights.rings(StatsTotals(minutes: 45, plays: 3, skips: 0, tracks: 4)), StatsRings(plays: 1, minutes: 1, tracks: 0.4))
        XCTAssertEqual(Insights.rings(.zero), StatsRings(plays: 0, minutes: 0, tracks: 0))
    }

    // MARK: mood

    func test_energyScore() {
        XCTAssertEqual(Insights.energyScore(-6, 0.5), 1, accuracy: 0.005)
        XCTAssertEqual(Insights.energyScore(-20, 0.0316), 0, accuracy: 0.005)
        XCTAssertEqual(Insights.energyScore(-13, 0.1), 0.458, accuracy: 0.005)
        XCTAssertEqual(Insights.energyScore(0, 1), 1)
        XCTAssertEqual(Insights.energyScore(-70, 0), 0)
    }

    func test_moodLevel() {
        XCTAssertEqual(Insights.moodLevel(0.39), .calm)
        XCTAssertEqual(Insights.moodLevel(0.4), .balanced)
        XCTAssertEqual(Insights.moodLevel(0.6), .balanced)
        XCTAssertEqual(Insights.moodLevel(0.61), .charged)
    }

    func test_moodCurve_null_dove_gli_ascolti_sono_pochi() {
        let curve = Insights.moodCurve([
            EnergyBucket(plays: 3, loudness: -13, rms: 0.1), EnergyBucket(plays: 2, loudness: -6, rms: 0.5), .empty,
        ])
        XCTAssertEqual(curve, [Insights.energyScore(-13, 0.1), nil, nil])
    }

    func test_moodPhrase_fascia_piu_calma_e_fascia_piu_carica() {
        let byBand: [StatsBand: Double?] = [.morning: 0.2, .afternoon: nil, .evening: 0.8, .night: nil]
        XCTAssertEqual(Insights.moodPhrase(byBand, translator: italian), "Mattine tranquille, serate cariche")
        XCTAssertEqual(Insights.moodPhrase(byBand, translator: english), "Calm mornings, energetic evenings")
    }

    func test_moodPhrase_due_fasce_distanti_ma_dello_stesso_livello_frase_costante() {
        XCTAssertEqual(Insights.moodPhrase([.morning: 0.41, .afternoon: nil, .evening: 0.59, .night: nil], translator: italian),
                       "Equilibrio tutto il giorno")
        XCTAssertEqual(Insights.moodPhrase([.morning: 0.05, .afternoon: 0.3, .evening: nil, .night: nil], translator: italian),
                       "Calma tutto il giorno")
    }

    func test_moodPhrase_senza_differenze_frase_costante() {
        XCTAssertEqual(Insights.moodPhrase([.morning: 0.5, .afternoon: 0.5, .evening: 0.5, .night: 0.5], translator: italian),
                       "Equilibrio tutto il giorno")
        XCTAssertEqual(Insights.moodPhrase([.morning: 0.3, .afternoon: 0.32, .evening: nil, .night: 0.2], translator: italian),
                       "Calma tutto il giorno")
        XCTAssertEqual(Insights.moodPhrase([.morning: 0.7, .afternoon: nil, .evening: 0.8, .night: nil], translator: english),
                       "Energetic all day")
    }

    // MARK: artistLabels

    private let now = utcMs(2026, 10, 17, 12)
    private let warmupEnd = utcMs(2026, 9, 1)
    private func artist(_ key: String) -> RankedArtist { RankedArtist(key: key, name: key.uppercased(), minutes: 10, plays: 3) }

    func test_nuova_fiamma_primo_ascolto_a_now_meno_10_g_tra_i_primi_10() {
        let labels = Insights.artistLabels(top: [artist("a"), artist("b")], firstPlays: ["a": now - 10 * DAY, "b": now - 40 * DAY],
                                           comebacks: [], loops: [], now: now, warmupEnd: warmupEnd)
        XCTAssertEqual(labels, [.newFlame(artist: artist("a"))])
    }

    func test_nuova_fiamma_non_prima_della_fine_dell_avvio_solo_tra_i_primi_10_al_massimo_3() {
        let top = (0..<12).map { artist("k\($0)") }
        var firstPlays = Dictionary(uniqueKeysWithValues: top.map { ($0.key, now - DAY) })
        firstPlays["k0"] = now - 20 * DAY // before the end of the warm-up
        let labels = Insights.artistLabels(top: top, firstPlays: firstPlays, comebacks: [], loops: [], now: now, warmupEnd: now - 15 * DAY)
        let keys = labels.map { l -> String in if case .newFlame(let a) = l { return a.key }; return "" }
        XCTAssertEqual(keys, ["k1", "k2", "k3"])
        let late = Insights.artistLabels(top: top, firstPlays: ["k10": now - DAY], comebacks: [], loops: [], now: now, warmupEnd: warmupEnd)
        XCTAssertEqual(late, [])
    }

    func test_vecchio_amore_e_in_loop_al_massimo_3_per_tipo() {
        let comebacks = (0..<4).map { Comeback(key: "c\($0)", name: "C\($0)", gapDays: 100 + $0, at: now) }
        let loops = (0..<4).map { LoopTrack(track: statsTrack("t\($0)", ["X"]), plays: 6, at: now) }
        let labels = Insights.artistLabels(top: [], firstPlays: [:], comebacks: comebacks, loops: loops, now: now, warmupEnd: warmupEnd)
        let kinds = labels.map { l -> String in
            switch l { case .newFlame: return "newFlame"; case .oldLove: return "oldLove"; case .inLoop: return "inLoop" }
        }
        XCTAssertEqual(kinds, ["oldLove", "oldLove", "oldLove", "inLoop", "inLoop", "inLoop"])
        XCTAssertEqual(labels[0], .oldLove(artist: LabelArtist(key: "c0", name: "C0"), gapDays: 100))
        XCTAssertEqual(labels[3], .inLoop(track: loops[0].track, plays: 6))
    }

    // MARK: periodColors

    func test_periodColors_senza_palette_i_colori_di_ripiego_del_seme() {
        XCTAssertEqual(Insights.periodColors([], seed: "x"), Palette.fallbackAuroraColors("x"))
    }

    func test_periodColors_con_2_palette_9_colori() {
        let p1 = ["#102030", "#000000", "#000000", "#000000", "#a03020", "#000000", "#000000", "#000000", "#000000"]
        let p2 = ["#203a10", "#111111", "#111111", "#111111", "#3050c0", "#111111", "#111111", "#111111", "#111111"]
        let colors = Insights.periodColors([p1, p2], seed: "x")
        XCTAssertEqual(colors.count, 9)
        for c in colors { XCTAssertNotNil(c.range(of: "^#[0-9a-f]{6}$", options: .regularExpression), c) }
        XCTAssertNotEqual(colors, Palette.fallbackAuroraColors("x"))
    }
}
