import XCTest
@testable import NowfrogCore

final class ProfileTests: XCTestCase {
    let rome = RomeTime()
    let created = ISO8601DateFormatter().date(from: "2026-12-08T09:00:00Z")!

    func folders() throws -> LocalFolders {
        let root = try makeTempDir(self)
        return LocalFolders(documents: root.appendingPathComponent("Documents"), support: root.appendingPathComponent("Support"))
    }

    func testProfileFolder() throws {
        XCTAssertEqual(UserFolder.profile.rawValue, "Profile")
        XCTAssertEqual(ProfileStore.relativePath, "Profile/profile.json")
        let f = try folders()
        XCTAssertEqual(ProfileStore(folders: f).fileURL.path, f.documents.appendingPathComponent("Profile/profile.json").path)
    }

    func testBirthWithTime() {
        let tz = TimeZone(identifier: "Europe/Rome")!
        let d = Profile.birthDate(year: 1990, month: 5, day: 10, hour: 8, minute: 30, timeZone: tz)
        XCTAssertEqual(d, ISO8601DateFormatter().date(from: "1990-05-10T06:30:00Z"))
    }

    func testUnknownTimeIsNoonLocal() {
        let tz = TimeZone(identifier: "Europe/Rome")!
        XCTAssertEqual(Profile.birthDate(year: 1990, month: 5, day: 10, hour: nil, minute: nil, timeZone: tz),
                       ISO8601DateFormatter().date(from: "1990-05-10T10:00:00Z"))
        XCTAssertEqual(Profile.birthDate(year: 1990, month: 1, day: 10, hour: nil, minute: nil, timeZone: tz),
                       ISO8601DateFormatter().date(from: "1990-01-10T11:00:00Z"))
    }

    func testCalendarUsesProfileZoneAndFallsBack() {
        let p = Profile(birth: created, birthTimeKnown: true, timeZoneId: "Europe/Rome", createdAt: created)
        XCTAssertEqual(p.calendar.timeZone.identifier, "Europe/Rome")
        let bad = Profile(birth: created, birthTimeKnown: true, timeZoneId: "Nowhere/Land", createdAt: created)
        XCTAssertEqual(bad.calendar.timeZone.secondsFromGMT(for: created), 0)
    }

    func testMissingFileLoadsNil() throws {
        XCTAssertNil(try ProfileStore(folders: try folders()).load())
    }

    func testSaveAndLoadRoundTripAsPrettyISOJSON() throws {
        let f = try folders()
        let store = ProfileStore(folders: f)
        let birth = rome.date(1990, 5, 10, 8, 30)
        let p = Profile(birth: birth, birthTimeKnown: true, timeZoneId: "Europe/Rome", sex: .male,
                        answers: LongevityAnswers(smoking: .never, heightCm: 180, weightKg: 75),
                        createdAt: created, updatedAt: created)
        try store.save(p)
        XCTAssertEqual(try store.load(), p)
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains(#""birth" : "1990-05-10T06:30:00Z""#), text)
        XCTAssertTrue(text.contains(#""sex" : "male""#), text)
        XCTAssertTrue(text.contains("\n"), "pretty printed")
    }

    func testOptionalFieldsMayBeMissingInFile() throws {
        let f = try folders()
        let url = f.url(.profile).appendingPathComponent("profile.json")
        try FileManager.default.createDirectory(at: f.url(.profile), withIntermediateDirectories: true)
        let json = #"{"birth":"1990-05-10T10:00:00Z","birthTimeKnown":false,"timeZoneId":"Europe/Rome","createdAt":"2026-12-08T09:00:00Z","updatedAt":"2026-12-08T09:00:00Z"}"#
        try Data(json.utf8).write(to: url)
        let p = try XCTUnwrap(try ProfileStore(folders: f).load())
        XCTAssertNil(p.sex)
        XCTAssertNil(p.answers)
        XCTAssertFalse(p.birthTimeKnown)
    }

    func testEstimateUsesAgeAtNow() {
        let birth = rome.date(1990, 5, 10, 8, 30)
        let p = Profile(birth: birth, birthTimeKnown: true, timeZoneId: "Europe/Rome", sex: .female,
                        answers: LongevityAnswers(smoking: .former), createdAt: created)
        let e = p.estimate(now: rome.date(2026, 12, 8))
        XCTAssertEqual(e.years, 84.0, accuracy: 1e-9)
        XCTAssertEqual(p.lifeClock(now: rome.date(2026, 12, 8)).expectedYears, 84.0, accuracy: 1e-9)
        XCTAssertEqual(p.lifeClock(now: rome.date(2026, 12, 8)).calendar.timeZone.identifier, "Europe/Rome")
    }

    func testUpdatedAtDefaultsToCreatedAt() {
        let p = Profile(birth: created, birthTimeKnown: true, timeZoneId: "UTC", createdAt: created)
        XCTAssertEqual(p.updatedAt, created)
    }
}
