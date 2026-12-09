import XCTest
@testable import NowfrogCore

final class JournalImportTests: XCTestCase {
    let cal = calendar()

    /// Shaped like Apple Journal's HTML export (Settings › Journal › Export): one page per entry in `Entries/`,
    /// media in `Resources/`.
    static let entryHTML = """
    <!DOCTYPE html>
    <html dir="auto"><head><meta http-equiv="Content-Type" content="text/html; charset=UTF-8"><title></title></head>
    <body>
    <p class="p1"><span class="s1"><div class='pageContainer'>    <div class="pageHeader">Sunday, 3 November 2024</div>    <div class="assetGrid">    <div id="M1" class="gridItem assetType_stateOfMind">
            <div class="gridItemOverlayText gridItemOverlayHeader">Calm, Grateful</div>
            <img src="../Resources/M1.heic" class="asset_image"/>
            <div class="gridItemOverlayText gridItemOverlayFooter">Health</div>
        </div>    <div id="P1" class="gridItem assetType_photo">
            <img src="../Resources/P1.heic" class="asset_image"/>
        </div>    <div id="L1" class="gridItem assetType_multiPinMap">
            <div class="gridItemOverlayFooter">Old Town &amp; Port</div>
        </div>    <div id="S1" class="gridItem assetType_thirdPartyMedia">
            <div class="thirdPartyAssetOverlay"><div class="mediaTitle">Running Up That Hill</div><div class="mediaCategory">Music</div></div>
        </div>    <div id="A1" class="gridItem assetType_audio">
            <audio src="../Resources/A1.m4a"></audio>
        </div></div><div class='reflectionPrompt'>What made you smile?</div><div class='title'>Sea &amp; sun</div><div class='bodyText'></span></p>
    <p class="p2"><span class="s2">Paragraph one with &quot;quotes&quot; &#38; caf&#233;.</span></p>
    <p class="p2"><span class="s2"><br></span></p>
    <p class="p2"><span class="s2">Paragraph <b>two</b>.</span></p>
    <p class="p1"><span class="s1"></div></div></span></p>
    </body></html>
    """

    func testParseAppleJournalPage() {
        let e = AppleJournalImport.parse(html: Self.entryHTML, fileName: "2024-11-03_1.html", calendar: cal)
        XCTAssertEqual(e.date.map { wall($0) }, "2024-11-03 12:00")
        XCTAssertEqual(e.title, "Sea & sun")
        XCTAssertEqual(e.text, "Paragraph one with \"quotes\" & café.\n\nParagraph two.")
        XCTAssertEqual(e.feelings, ["Calm", "Grateful"])
        XCTAssertEqual(e.place, "Old Town & Port")
        XCTAssertEqual(e.prompt, "What made you smile?")
        XCTAssertEqual(e.extras, ["Music: Running Up That Hill"])
        XCTAssertEqual(e.assets, [AppleJournalAsset(kind: .photo, path: "../Resources/P1.heic"),
                                  AppleJournalAsset(kind: .audio, path: "../Resources/A1.m4a")],
                       "the state-of-mind badge image is not a photo")
    }

    func testHeaderDatesInItalianAndFallbackToFileName() {
        let it = Self.entryHTML.replacingOccurrences(of: "Sunday, 3 November 2024", with: "domenica 3 novembre 2024")
        XCTAssertEqual(AppleJournalImport.parse(html: it, fileName: "x.html", calendar: cal).date.map { wall($0) }, "2024-11-03 12:00")
        let none = Self.entryHTML.replacingOccurrences(of: "Sunday, 3 November 2024", with: "")
        XCTAssertEqual(AppleJournalImport.parse(html: none, fileName: "2023-12-17.html", calendar: cal).date.map { wall($0) },
                       "2023-12-17 12:00")
        XCTAssertNil(AppleJournalImport.parse(html: none, fileName: "entry.html", calendar: cal).date)
    }

    func testImportFolderCopiesMediaAndIsIdempotent() async throws {
        let root = try makeTempDir(self)
        let export = root.appendingPathComponent("AppleJournalEntries", isDirectory: true)
        let entries = export.appendingPathComponent("Entries", isDirectory: true)
        let resources = export.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Self.entryHTML.write(to: entries.appendingPathComponent("2024-11-03_1.html"), atomically: true, encoding: .utf8)
        try "<html><body>index</body></html>".write(to: export.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try Data([9, 9]).write(to: resources.appendingPathComponent("P1.heic"))
        // A1.m4a is missing from the export: the entry still imports, without it.

        let journal = root.appendingPathComponent("Journal", isDirectory: true)
        let rec = ProtectionRecorder()
        let store = JournalStore(directory: journal, now: { at(2026, 12, 9) }, calendar: cal, protection: rec.protection)
        let report = try await store.importAppleJournal(from: export)
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.missingMedia, 1)
        let all = await store.all()
        XCTAssertEqual(all.count, 1)
        let e = all[0]
        XCTAssertEqual(e.title, "Sea & sun")
        XCTAssertEqual(e.location?.name, "Old Town & Port")
        XCTAssertEqual(e.tags, ["Apple Journal"])
        XCTAssertTrue(e.text.hasSuffix("Paragraph two.\n\nMusic: Running Up That Hill"), e.text)
        XCTAssertEqual(e.attachments.map(\.fileName), ["photo-1.heic"])
        let photo = await store.attachmentURL(e.attachments[0], of: e.id)
        XCTAssertEqual(try Data(contentsOf: photo!), Data([9, 9]))
        XCTAssertTrue(rec.contains(photo!))

        let again = try await store.importAppleJournal(from: export)
        XCTAssertEqual(again.imported, 0)
        XCTAssertEqual(again.alreadyThere, 1)
        let count = await store.all().count
        XCTAssertEqual(count, 1)
    }
}

final class JournalImportSafetyTests: XCTestCase {
    let cal = calendar()

    /// An export whose single page points at `srcs` (photos), next to a secret file outside the export.
    private func makeExport(_ srcs: [String]) throws -> (export: URL, journal: URL, outside: URL) {
        let root = try makeTempDir(self)
        let export = root.appendingPathComponent("AppleJournalEntries", isDirectory: true)
        let entries = export.appendingPathComponent("Entries", isDirectory: true)
        let resources = export.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data([1]).write(to: resources.appendingPathComponent("ok.jpg"))
        let outside = root.appendingPathComponent("secret.jpg")
        try Data([6, 6, 6]).write(to: outside)
        let items = srcs.enumerated().map { i, src in
            "<div id=\"P\(i)\" class=\"gridItem assetType_photo\"><img src=\"\(src)\" class=\"asset_image\"/></div>"
        }.joined()
        let html = "<div class=\"pageHeader\">Sunday, 3 November 2024</div><div class=\"assetGrid\">\(items)</div>"
            + "<div class='title'>T</div><div class='bodyText'></span></p><p>Body</p>"
        try html.write(to: entries.appendingPathComponent("2024-11-03.html"), atomically: true, encoding: .utf8)
        return (export, root.appendingPathComponent("Journal", isDirectory: true), outside)
    }

    func testPathsLeavingTheExportAreRefused() async throws {
        let x = try makeExport(["../Resources/ok.jpg", "../../secret.jpg", "../Resources/../../secret.jpg",
                                x0(), "file:///etc/passwd", "..%2F..%2Fsecret.jpg"])
        let store = JournalStore(directory: x.journal, now: { at(2026, 12, 9) }, calendar: cal,
                                 protection: ProtectionRecorder().protection)
        let report = try await store.importAppleJournal(from: x.export)
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.refusedMedia, 5)
        let e = await store.all()[0]
        XCTAssertEqual(e.attachments.map(\.fileName), ["photo-1.jpg"], "only the file inside the export is copied")
        let copied = await store.attachmentURL(e.attachments[0], of: e.id)
        XCTAssertEqual(try Data(contentsOf: copied!), Data([1]))
    }

    /// An absolute path to the secret file, in the platform's own spelling.
    private func x0() -> String { FileManager.default.temporaryDirectory.appendingPathComponent("secret.jpg").path }

    func testSymlinkEscapingTheExportIsRefused() async throws {
        let x = try makeExport(["../Resources/link.jpg"])
        let link = x.export.appendingPathComponent("Resources/link.jpg")
        do {
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: x.outside)
        } catch {
            throw XCTSkip("symbolic links not available here: \(error)")
        }
        let store = JournalStore(directory: x.journal, now: { at(2026, 12, 9) }, calendar: cal,
                                 protection: ProtectionRecorder().protection)
        let report = try await store.importAppleJournal(from: x.export)
        XCTAssertEqual(report.refusedMedia, 1)
        let all = await store.all()
        XCTAssertEqual(all.first?.attachments, [])
    }

    func testDirectoryLinkLoopsAreSkippedQuickly() throws {
        let root = try makeTempDir(self)
        let fm = FileManager.default
        let entries = root.appendingPathComponent("Entries", isDirectory: true)
        try fm.createDirectory(at: entries, withIntermediateDirectories: true)
        try "<p>x</p>".write(to: entries.appendingPathComponent("a.html"), atomically: true, encoding: .utf8)
        do {
            try fm.createSymbolicLink(at: entries.appendingPathComponent("up"), withDestinationURL: root)
            try fm.createSymbolicLink(at: entries.appendingPathComponent("here"), withDestinationURL: entries)
            try fm.createSymbolicLink(at: root.appendingPathComponent("again"), withDestinationURL: root)
        } catch {
            throw XCTSkip("symbolic links not available here: \(error)")
        }
        let start = Date()
        let found = JournalStore.files(in: root, extensions: ["html"])
        XCTAssertEqual(found.map(\.relative), ["Entries/a.html"], "links are never followed")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testWalkStopsAtTheCap() throws {
        let root = try makeTempDir(self)
        for i in 0..<5 {
            let dir = root.appendingPathComponent("d\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "x".write(to: dir.appendingPathComponent("p.html"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(JournalStore.files(in: root, extensions: ["html"], limit: 4).count, 2,
                       "the cap counts every entry looked at (folders too), not only matches")
        XCTAssertEqual(JournalStore.files(in: root, extensions: ["html"]).count, 5)
    }

    func testContainmentCheck() throws {
        let root = try makeTempDir(self)
        let page = root.appendingPathComponent("Entries", isDirectory: true)
        XCTAssertNotNil(AppleJournalImport.resolve("../Resources/a.jpg", from: page, within: root))
        XCTAssertNil(AppleJournalImport.resolve("../../a.jpg", from: page, within: root))
        XCTAssertNil(AppleJournalImport.resolve("/etc/passwd", from: page, within: root))
        XCTAssertNil(AppleJournalImport.resolve(#"C:\Windows\win.ini"#, from: page, within: root))
        XCTAssertNil(AppleJournalImport.resolve("https://example.com/a.jpg", from: page, within: root))
        XCTAssertNil(AppleJournalImport.resolve("", from: page, within: root))
        // A sibling folder whose name starts like the root is still outside it.
        let sibling = root.lastPathComponent
        XCTAssertNil(AppleJournalImport.resolve("../../\(sibling)x/a.jpg", from: page, within: root))
    }
}

final class JournalWeatherTests: XCTestCase {
    func testRequestAndParseOpenMeteo() async throws {
        let transport = MockTransport { _ in
            MockTransport.json(200, #"{"current":{"time":"2026-12-09T10:00","temperature_2m":17.4,"weather_code":61}}"#)
        }
        let w = try await JournalWeatherClient(transport: transport).current(latitude: 38.19, longitude: 15.55)
        XCTAssertEqual(w, JournalWeather(temperatureC: 17.4, code: 61))
        XCTAssertEqual(w.summary, "Rain")
        let url = transport.requests.first!.url.absoluteString
        XCTAssertTrue(url.hasPrefix("https://api.open-meteo.com/v1/forecast?"), url)
        XCTAssertTrue(url.contains("latitude=38.19") && url.contains("longitude=15.55"), url)
        XCTAssertTrue(url.contains("current=temperature_2m,weather_code"), url)
    }

    func testCodesMapToWords() {
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 0).summary, "Clear")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 2).summary, "Partly cloudy")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 3).summary, "Overcast")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 45).summary, "Fog")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 73).summary, "Snow")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 95).summary, "Thunderstorm")
        XCTAssertEqual(JournalWeather(temperatureC: 0, code: 999).summary, "Weather")
    }

    func testServerErrorThrows() async {
        let transport = MockTransport { _ in MockTransport.json(500, "{}") }
        do {
            _ = try await JournalWeatherClient(transport: transport).current(latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {}
    }
}
