import Foundation
import XCTest
@testable import NowfrogCore

/// SF `core/settings/labels.test.ts` (formatLastBackup, backupDoneMessage; formatStorage is in DownloadsTests).
final class SettingsLabelsTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")

    private func ms(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Int64 {
        var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
        return Int64(Calendar.current.date(from: c)!.timeIntervalSince1970 * 1000)
    }

    // local time: Monday 16 November 2026, 18:00
    private var now: Int64 { ms(2026, 11, 16, 18, 0) }

    func testTodayWithTheTime() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 16, 14, 32), now: now, it), "oggi alle 14:32")
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 16, 0, 5), now: now, it), "oggi alle 00:05")
    }
    func testYesterday() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 15, 23, 59), now: now, it), "ieri")
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 15, 0, 0), now: now, it), "ieri")
    }
    func testDayAndShortMonthInTheSameYear() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 12, 9, 0), now: now, it), "12 nov")
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 1, 1, 9, 0), now: now, it), "1 gen")
    }
    func testAnotherYearWithTheYear() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2025, 8, 3), now: now, it), "3 ago 2025")
    }
    func testFutureIsADate() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 20, 9, 0), now: now, it), "20 nov")
    }
    func testAcrossTheYear() {
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 12, 31, 22, 0), now: ms(2027, 1, 1, 8, 0), it), "ieri")
    }

    func testDoneMessage() {
        XCTAssertEqual(SettingsLabels.backupDone(folderName: "iCloud", folderConfirmed: false, it), "Backup salvato sul telefono (cartella non attiva)")
        XCTAssertEqual(SettingsLabels.backupDone(folderName: nil, folderConfirmed: false, it), "Backup eseguito")
        XCTAssertEqual(SettingsLabels.backupDone(folderName: "iCloud", folderConfirmed: true, it), "Backup eseguito")
        XCTAssertEqual(SettingsLabels.backupDone(status: nil, it), "Backup eseguito")
    }

    func testEnglish() {
        let today = SettingsLabels.lastBackup(ms(2026, 11, 16, 14, 32), now: now, en)
        XCTAssertTrue(today.hasPrefix("today at 2:32"), today)
        XCTAssertTrue(today.hasSuffix("PM"), today)
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 15, 23, 59), now: now, en), "yesterday")
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2026, 11, 12, 9, 0), now: now, en), "Nov 12")
        XCTAssertEqual(SettingsLabels.lastBackup(ms(2025, 8, 3), now: now, en), "Aug 3, 2025")
        XCTAssertEqual(SettingsLabels.backupDone(status: nil, en), "Backup Complete")
        XCTAssertEqual(SettingsLabels.backupDone(folderName: "Backup", folderConfirmed: false, en), "Backup saved on iPhone (folder not active)")
    }
}
