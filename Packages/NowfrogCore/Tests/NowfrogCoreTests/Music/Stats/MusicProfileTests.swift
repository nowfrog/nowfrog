import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/profile.test.ts`.
final class MusicProfileTests: XCTestCase {
    // MARK: displayName

    func test_senza_nome_tu_in_italiano_you_in_inglese() {
        XCTAssertEqual(MusicProfile.displayName(nil, translator: italian), "Tu")
        XCTAssertEqual(MusicProfile.displayName(nil, translator: english), "You")
    }

    func test_un_nome_vuoto_o_di_soli_spazi_vale_come_assente() {
        XCTAssertEqual(MusicProfile.displayName("", translator: italian), "Tu")
        XCTAssertEqual(MusicProfile.displayName("   ", translator: italian), "Tu")
    }

    func test_il_nome_salvato_senza_spazi_ai_lati_e_al_massimo_di_40_caratteri() {
        XCTAssertEqual(MusicProfile.displayName("  Ada ", translator: italian), "Ada")
        XCTAssertEqual(MusicProfile.displayName(String(repeating: "b", count: 50), translator: italian),
                       String(repeating: "b", count: MusicProfile.nameMax))
    }

    // MARK: initial

    func test_senza_nome_l_iniziale_di_tu() {
        XCTAssertEqual(MusicProfile.initial(nil, translator: italian), "T")
    }

    func test_primo_carattere_in_maiuscolo() {
        XCTAssertEqual(MusicProfile.normalizeName("  ada lovelace "), "ada lovelace")
        XCTAssertEqual(MusicProfile.initial("ada lovelace", translator: italian), "A")
    }

    func test_un_emoji_resta_intero() {
        XCTAssertEqual(MusicProfile.initial("😀x", translator: italian), "😀")
    }

    // MARK: normalizeName

    func test_di_soli_spazi_null() {
        XCTAssertNil(MusicProfile.normalizeName("   "))
        XCTAssertNil(MusicProfile.normalizeName(""))
    }

    func test_45_caratteri_diventano_40() {
        XCTAssertEqual(MusicProfile.nameMax, 40)
        let out = MusicProfile.normalizeName(String(repeating: "a", count: 45))
        XCTAssertEqual(out, String(repeating: "a", count: 40))
        XCTAssertEqual(out?.unicodeScalars.count, 40)
    }

    func test_il_limite_conta_i_caratteri_non_le_unita_utf16_e_non_lascia_spazi_in_fondo() {
        XCTAssertEqual(MusicProfile.normalizeName(String(repeating: "😀", count: 45)), String(repeating: "😀", count: 40))
        XCTAssertEqual(MusicProfile.normalizeName(String(repeating: "a", count: 39) + " xyz"), String(repeating: "a", count: 39))
    }

    // MARK: photo: replace and remove

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private struct DiskFull: Error, Equatable { let message: String }

    private func fake(_ rec: Recorder,
                      pick: (@Sendable () async throws -> String?)? = nil,
                      read: (@Sendable () async throws -> String?)? = nil,
                      write: (@Sendable (String) async throws -> Void)? = nil) -> MusicProfile.PhotoDeps {
        MusicProfile.PhotoDeps(
            pick: pick ?? { "file:///scelta.jpg" },
            store: { _ in "covers/profile-2.jpg" },
            read: read ?? { "covers/profile-1.jpg" },
            write: write ?? { rec.add("write:\($0)") },
            deleteFile: { rec.add("delete:\($0)") })
    }

    func test_se_l_utente_annulla_il_selettore_non_cambia_nulla() async throws {
        let rec = Recorder()
        let changed = try await MusicProfile.replacePhoto(fake(rec, pick: { nil }))
        XCTAssertFalse(changed)
        XCTAssertEqual(rec.calls, [])
    }

    func test_salvata_la_nuova_si_cancella_solo_la_vecchia() async throws {
        let rec = Recorder()
        let changed = try await MusicProfile.replacePhoto(fake(rec))
        XCTAssertTrue(changed)
        XCTAssertEqual(rec.calls, ["write:covers/profile-2.jpg", "delete:covers/profile-1.jpg"])
    }

    func test_senza_foto_precedente_non_si_cancella_nulla() async throws {
        let rec = Recorder()
        _ = try await MusicProfile.replacePhoto(fake(rec, read: { nil }))
        XCTAssertEqual(rec.calls, ["write:covers/profile-2.jpg"])
    }

    func test_se_la_scrittura_fallisce_si_cancella_la_nuova_la_vecchia_resta_e_l_errore_si_rilancia() async {
        let rec = Recorder()
        do {
            _ = try await MusicProfile.replacePhoto(fake(rec, write: { _ in throw DiskFull(message: "disco pieno") }))
            XCTFail("doveva lanciare")
        } catch {
            XCTAssertEqual(error as? DiskFull, DiskFull(message: "disco pieno"))
        }
        XCTAssertEqual(rec.calls, ["delete:covers/profile-2.jpg"])
    }

    func test_rimuovere_svuota_l_impostazione_e_poi_cancella_il_file() async throws {
        let rec = Recorder()
        try await MusicProfile.removePhoto(fake(rec))
        XCTAssertEqual(rec.calls, ["write:", "delete:covers/profile-1.jpg"])
    }

    func test_se_svuotare_l_impostazione_fallisce_il_file_resta() async {
        let rec = Recorder()
        do {
            try await MusicProfile.removePhoto(fake(rec, write: { _ in throw DiskFull(message: "x") }))
            XCTFail("doveva lanciare")
        } catch {
            XCTAssertEqual(error as? DiskFull, DiskFull(message: "x"))
        }
        XCTAssertEqual(rec.calls, [])
    }

    // MARK: photoUri

    private let toUri: (String) -> String? = { "file:///docs/\($0)" }

    func test_percorso_valido_con_il_file_presente_il_suo_uri() {
        XCTAssertEqual(MusicProfile.photoUri("covers/profile-1.jpg", exists: { _ in true }, toUri: toUri), "file:///docs/covers/profile-1.jpg")
    }

    func test_file_mancante_null() {
        XCTAssertNil(MusicProfile.photoUri("covers/profile-1.jpg", exists: { _ in false }, toUri: toUri))
    }

    func test_nessun_percorso_o_percorso_non_valido_null_senza_nemmeno_controllare_il_file() {
        var checked = 0
        let exists: (String) -> Bool = { _ in checked += 1; return true }
        XCTAssertNil(MusicProfile.photoUri(nil, exists: exists, toUri: toUri))
        XCTAssertNil(MusicProfile.photoUri("", exists: exists, toUri: toUri))
        XCTAssertNil(MusicProfile.photoUri("../SQLite/spotifrog.db", exists: exists, toUri: toUri))
        XCTAssertNil(MusicProfile.photoUri("covers/playlist-3-1.jpg", exists: exists, toUri: toUri))
        XCTAssertEqual(checked, 0)
    }

    func test_un_uri_non_risolvibile_null() {
        XCTAssertNil(MusicProfile.photoUri("covers/profile-1.jpg", exists: { _ in true }, toUri: { (_: String) -> String? in nil }))
    }
}
