import Foundation
import XCTest
@testable import NowfrogCore

/// Files and calls recorded by the fake io of the backup service.
private actor BackupIOProbe {
    var local: [Data] = []
    var folder: [(bookmark: String, fileName: String, data: Data)] = []
    var folderFails = false
    var newBookmark: String?
    var restored: [LibrarySnapshot] = []
    var changes = 0

    func writeLocal(_ d: Data) { local.append(d) }
    func writeFolder(_ b: String, _ f: String, _ d: Data) throws -> String? {
        if folderFails { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "cartella non raggiungibile"]) }
        folder.append((b, f, d))
        return newBookmark
    }
    func setFolderFails(_ v: Bool) { folderFails = v }
    func setNewBookmark(_ v: String?) { newBookmark = v }
    func didRestore(_ s: LibrarySnapshot) { restored.append(s) }
    func changed() { changes += 1 }
}

/// SF `platform/backupService.test.ts` (the pickers are SwiftUI's: the service receives the chosen folder and the file).
final class MusicBackupServiceTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")

    private func track(_ id: String) -> Track { Track(id: id, title: "Titolo \(id)", artists: ["Artista \(id)"], durationSec: 200) }

    private func setup(tr: SFTranslator? = nil, snapshot: (@Sendable () async throws -> LibrarySnapshot)? = nil)
        async throws -> (MusicLibrary, BackupIOProbe, MusicBackupService) {
        let lib = try await MusicLibrary.open(path: ":memory:")
        try await lib.like(track("a"))
        let probe = BackupIOProbe()
        let timers = FakeTimers(now: 1_800_000_000_000)
        let deps = MusicBackupDeps(
            setting: { try await lib.setting($0) },
            setSetting: { try await lib.setSetting($0, $1, notify: false) },
            snapshot: snapshot ?? { try await lib.snapshot() },
            restore: { s in
                _ = try await lib.replace(with: s)
                await probe.didRestore(s)
            },
            writeLocalCopy: { await probe.writeLocal($0) },
            writeFolderFile: { try await probe.writeFolder($0, $1, $2) },
            translator: tr ?? it, timers: timers.api,
            onChange: { Task { await probe.changed() } })
        return (lib, probe, await MusicBackupService.create(deps))
    }

    private func backupFile(_ lib: MusicLibrary) async throws -> Data {
        SpotifrogBackup.serialize(try await lib.snapshot(), createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testChoosingAFolderRemembersItButWritesNothingUntilConfirmed() async throws {
        let (lib, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        let bm = try await lib.setting(MusicBackupService.folderBookmarkKey)
        let name = try await lib.setting(MusicBackupService.folderNameKey)
        XCTAssertEqual(bm, "bm-1")
        XCTAssertEqual(name, "iCloud")
        let folder = await probe.folder.count, local = await probe.local.count
        XCTAssertEqual(folder, 0)
        XCTAssertEqual(local, 0)
        let st = try await s.status()
        XCTAssertEqual(st, MusicBackupStatus(folderName: "iCloud", folderConfirmed: false, lastSuccessAt: nil))
    }

    func testWithoutConfirmationOnlyTheLocalCopyIsWritten() async throws {
        let (lib, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        await s.libraryChanged()
        await s.appBackground()
        var local = await probe.local.count
        XCTAssertEqual(local, 1)
        try await s.backupNow()
        local = await probe.local.count
        let folder = await probe.folder.count
        XCTAssertEqual(local, 2)
        XCTAssertEqual(folder, 0)
        let last = try await lib.setting(MusicBackupService.lastSuccessKey)
        XCTAssertNotNil(last.flatMap { Int64($0) })
    }

    func testConfirmingBacksUpAtOnceInTheFolderToo() async throws {
        let (lib, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        try await s.confirmFolder()
        let confirmed = try await lib.setting(MusicBackupService.folderConfirmedKey)
        XCTAssertEqual(confirmed, "1")
        var folder = await probe.folder
        XCTAssertEqual(folder.count, 1)
        XCTAssertEqual(folder.first?.bookmark, "bm-1")
        XCTAssertEqual(folder.first?.fileName, "spotifrog-backup.json")
        let local = await probe.local.count
        XCTAssertEqual(local, 1)
        let st = try await s.status()
        XCTAssertTrue(st.folderConfirmed)
        XCTAssertNotNil(st.lastSuccessAt)
        try await s.backupNow()
        folder = await probe.folder
        XCTAssertEqual(folder.count, 2)
    }

    func testConfirmWithoutAFolderThrowsAndAFolderErrorStaysInLastError() async throws {
        let (_, probe, s) = try await setup()
        do { try await s.confirmFolder(); XCTFail("expected an error") } catch {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("nessuna cartella"), error.localizedDescription)
        }
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        await probe.setFolderFails(true)
        do { try await s.confirmFolder(); XCTFail("expected an error") } catch {
            XCTAssertTrue(error.localizedDescription.contains("iCloud"), error.localizedDescription)
        }
        let st = try await s.status()
        XCTAssertTrue(st.lastError?.contains("cartella «iCloud»: cartella non raggiungibile") == true, st.lastError ?? "nil")
        XCTAssertNil(st.lastSuccessAt)
        XCTAssertTrue(st.folderConfirmed)
    }

    func testAFolderWithoutASavedNameSaysBackupFolder() async throws {
        let (lib, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        try await lib.setSetting(MusicBackupService.folderNameKey, "")
        await probe.setFolderFails(true)
        do { try await s.confirmFolder(); XCTFail("expected an error") } catch {
            XCTAssertEqual(error.localizedDescription, "Backup non riuscito (cartella di backup: cartella non raggiungibile).")
        }
    }

    func testFolderErrorInEnglish() async throws {
        let (lib, probe, s) = try await setup(tr: en)
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        try await lib.setSetting(MusicBackupService.folderNameKey, "")
        await probe.setFolderFails(true)
        do { try await s.confirmFolder(); XCTFail("expected an error") } catch {
            XCTAssertEqual(error.localizedDescription, "Backup failed (backup folder: cartella non raggiungibile).")
        }
    }

    func testChoosingANewFolderResetsTheConfirmation() async throws {
        let (_, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        try await s.confirmFolder()
        try await s.chooseFolder(bookmark: "bm-2", name: "Altro")
        let st = try await s.status()
        XCTAssertEqual(st.folderName, "Altro")
        XCTAssertFalse(st.folderConfirmed)
        try await s.backupNow()
        let folder = await probe.folder.count
        XCTAssertEqual(folder, 1)
    }

    func testClearingForgetsFolderAndConfirmation() async throws {
        let (_, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        try await s.confirmFolder()
        try await s.clearFolder()
        let st = try await s.status()
        XCTAssertNil(st.folderName)
        XCTAssertFalse(st.folderConfirmed)
        try await s.backupNow()
        let folder = await probe.folder.count
        XCTAssertEqual(folder, 1)
    }

    func testASuccessfulRestoreConfirmsTheChosenFolderAFailedOneDoesNot() async throws {
        let (lib, _, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        let bad = await s.restore(file: Data("{ rotto".utf8))
        if case .success = bad { XCTFail("expected a failure") }
        var st = try await s.status()
        XCTAssertFalse(st.folderConfirmed)
        let ok = await s.restore(file: try await backupFile(lib))
        if case .failure(let e) = ok { XCTFail(e.message) }
        st = try await s.status()
        XCTAssertTrue(st.folderConfirmed)
    }

    func testARestoreWithoutAFolderConfirmsNothing() async throws {
        let (lib, _, s) = try await setup()
        let ok = await s.restore(file: try await backupFile(lib))
        if case .failure(let e) = ok { XCTFail(e.message) }
        let confirmed = try await lib.setting(MusicBackupService.folderConfirmedKey)
        XCTAssertNil(confirmed)
    }

    func testAStaleBookmarkIsReplaced() async throws {
        let (lib, probe, s) = try await setup()
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        await probe.setNewBookmark("bm-1-nuovo")
        try await s.confirmFolder()
        let bm = try await lib.setting(MusicBackupService.folderBookmarkKey)
        XCTAssertEqual(bm, "bm-1-nuovo")
    }

    func testEmptyLibraryWritesNothingAndBackupNowSaysSo() async throws {
        let (lib, probe, s) = try await setup()
        try await lib.unlike("a")
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        do { try await s.backupNow(); XCTFail("expected an error") } catch {
            XCTAssertTrue(error is EmptyLibraryBackupError)
            XCTAssertTrue(error.localizedDescription.contains("vuota"))
        }
        try await s.confirmFolder() // no error, nothing written
        let local = await probe.local.count, folder = await probe.folder.count
        XCTAssertEqual(local, 0)
        XCTAssertEqual(folder, 0)
    }

    func testSuccessSavesLastSuccessClearsLastErrorAndNotifies() async throws {
        let (_, probe, s) = try await setup()
        try await s.backupNow()
        let st = try await s.status()
        XCTAssertNotNil(st.lastSuccessAt)
        XCTAssertNil(st.lastError)
        for _ in 0..<100 where await probe.changes == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        let changes = await probe.changes
        XCTAssertGreaterThan(changes, 0)
        let first = await probe.local.first
        let local = try XCTUnwrap(first)
        let json = try JSONSerialization.jsonObject(with: local) as? [String: Any]
        XCTAssertEqual(json?["format"] as? String, "spotifrog-backup")
        XCTAssertEqual(json?["version"] as? Int, 1)
    }

    func testRestoreRunsTheAppStepsWithTheBackupData() async throws {
        let (lib, probe, s) = try await setup()
        let file = try await backupFile(lib) // only track a
        try await lib.like(track("b"))
        let ok = await s.restore(file: file)
        if case .failure(let e) = ok { XCTFail(e.message) }
        let restored = await probe.restored
        XCTAssertEqual(restored.count, 1)
        let likedB = try await lib.isLiked("b"), likedA = try await lib.isLiked("a")
        XCTAssertFalse(likedB)
        XCTAssertTrue(likedA)
    }

    func testAnInvalidFileStopsBeforeAnyStepWithTheReason() async throws {
        let (_, probe, s) = try await setup()
        let r = await s.restore(file: Data(#"{"format":"spotifrog-backup","version":9}"#.utf8))
        guard case .failure(let e) = r else { return XCTFail("expected a failure") }
        XCTAssertTrue(e.message.contains("più recente"), e.message)
        let restored = await probe.restored
        XCTAssertEqual(restored.count, 0)
    }

    func testReadingAnInvalidFileTouchesNothing() async throws {
        let (lib, probe, s) = try await setup()
        guard case .failure(let e) = s.read(Data("{ rotto".utf8)) else { return XCTFail("expected a failure") }
        XCTAssertTrue(e.message.contains("JSON"), e.message)
        let restored = await probe.restored
        XCTAssertEqual(restored.count, 0)
        let liked = try await lib.isLiked("a")
        XCTAssertTrue(liked)
    }

    func testReadThenRestoreTheDataAlreadyRead() async throws {
        let (lib, _, s) = try await setup()
        let file = try await backupFile(lib)
        try await lib.like(track("b"))
        try await s.chooseFolder(bookmark: "bm-1", name: "iCloud")
        guard case .success(let data) = s.read(file) else { return XCTFail("expected a valid file") }
        var likedB = try await lib.isLiked("b")
        XCTAssertTrue(likedB) // nothing changes until confirmed
        let ok = await s.restore(data)
        if case .failure(let e) = ok { XCTFail(e.message) }
        likedB = try await lib.isLiked("b")
        XCTAssertFalse(likedB)
        let st = try await s.status()
        XCTAssertTrue(st.folderConfirmed)
    }

    func testExportFileNameWithTheDateAndValidContents() async throws {
        let (_, _, s) = try await setup()
        let f = try await s.exportFile()
        XCTAssertNotNil(f.fileName.range(of: #"^spotifrog-backup-\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression), f.fileName)
        let json = try JSONSerialization.jsonObject(with: f.contents) as? [String: Any]
        XCTAssertEqual(json?["format"] as? String, "spotifrog-backup")
    }

    func testUnreadLibraryTranslatedMessage() async throws {
        struct ReadFailed: LocalizedError { var errorDescription: String? { "nessun dato letto" } }
        let (_, _, s) = try await setup(snapshot: { throw ReadFailed() })
        do { try await s.backupNow(); XCTFail("expected an error") } catch {
            XCTAssertEqual(error.localizedDescription, "Lettura della libreria non riuscita: nessun dato letto")
        }
        let st = try await s.status()
        XCTAssertEqual(st.lastError, "Lettura della libreria non riuscita: nessun dato letto")
    }
}
