import Foundation
import XCTest
@testable import NowfrogCore

/// Bulk id resolution: the library's folders and files listed once (all pages), so opening a photo asks Drive nothing.
final class GoogleDriveIndexTests: XCTestCase {
    let config = GoogleOAuthConfig(clientID: "1234-abcd.apps.googleusercontent.com")

    /// A fake Drive: root R (marker M), folders 2019 (Y, two pages) and Senza data (S), a stray file at the root.
    final class Drive: @unchecked Sendable {
        let lock = NSLock()
        var yearFiles: [(String, String)] = [("a.jpg", "A"), ("b.jpg", "B"), ("c.jpg", "C")]
        lazy var transport = MockTransport { [unowned self] req in self.answer(req) }

        static func page(_ items: [(String, String, String)], next: String?) -> HTTPResponse {
            let files = items.map { #"{"id":"\#($0.1)","name":"\#($0.0)","mimeType":"\#($0.2)"}"# }.joined(separator: ",")
            let token = next.map { #","nextPageToken":"\#($0)""# } ?? ""
            return MockTransport.json(200, #"{"files":[\#(files)]\#(token)}"#)
        }

        func answer(_ req: HTTPRequest) -> HTTPResponse {
            let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = items.first { $0.name == "q" }?.value ?? ""
            let token = items.first { $0.name == "pageToken" }?.value
            guard req.url.path == "/drive/v3/files" else {
                return req.url.path == "/drive/v3/files/B" ? HTTPResponse(status: 200, body: Data("JPEG".utf8)) : MockTransport.json(404, "{}")
            }
            if q.contains("name = '.nowfrog-photos'") { return MockTransport.json(200, #"{"files":[{"id":"M","parents":["R"]}]}"#) }
            let folder = "application/vnd.google-apps.folder"
            if q == "'R' in parents and trashed = false" {
                return Self.page([("2019", "Y", folder), ("Senza data", "S", folder), (".nowfrog-photos", "M", "text/plain")], next: nil)
            }
            if q == "'Y' in parents and trashed = false" {
                let files = lock.withLock { yearFiles }.map { ($0.0, $0.1, "image/jpeg") }
                // Two pages: the first two files, then the rest.
                if token == nil { return Self.page(Array(files.prefix(2)), next: "P2") }
                XCTAssertEqual(token, "P2")
                return Self.page(Array(files.dropFirst(2)), next: nil)
            }
            if q == "'S' in parents and trashed = false" {
                return Self.page([("IMG_1.png", "I1", "image/png"), ("dup.jpg", "D1", "image/jpeg"), ("dup.jpg", "D2", "image/jpeg")], next: nil)
            }
            // A per-name lookup (the fallback): nothing.
            return MockTransport.json(200, #"{"files":[]}"#)
        }
    }

    private func client(_ drive: Drive, ids: [String: String] = [:], now: @escaping @Sendable () -> Date = { Date() },
                        saved: SavedIDs? = nil) -> GoogleDriveClient {
        let tokens = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: Date().addingTimeInterval(3600), refreshToken: "R1"))
        var persist: (@Sendable ([String: String]) -> Void)?
        if let saved { persist = { saved.set($0) } }
        return GoogleDriveClient(config: config, transport: drive.transport, tokens: tokens, cachedIDs: ids,
                                 persist: persist, now: now)
    }

    final class SavedIDs: @unchecked Sendable {
        let lock = NSLock()
        var value: [String: String] = [:]
        var writes = 0
        func set(_ v: [String: String]) { lock.withLock { value = v; writes += 1 } }
    }

    func testIndexListsEveryPageAndFillsThePersistedMap() async throws {
        let drive = Drive()
        let saved = SavedIDs()
        let c = client(drive, saved: saved)
        let count = try await c.indexLibrary()
        XCTAssertEqual(count, 4, "a, b, c, IMG_1 (the duplicate name is left out)")
        let ids = await c.cachedIDs()
        XCTAssertEqual(ids[""], "R")
        XCTAssertEqual(ids["2019"], "Y")
        XCTAssertEqual(ids["2019/a.jpg"], "A")
        XCTAssertEqual(ids["2019/c.jpg"], "C", "the second page is read")
        XCTAssertEqual(ids["Senza data/IMG_1.png"], "I1")
        XCTAssertNil(ids["Senza data/dup.jpg"], "two files with one name: resolved one by one, never guessed")
        XCTAssertNil(ids[".nowfrog-photos"], "only folders are listed below the root")
        XCTAssertEqual(saved.lock.withLock { saved.value }, ids, "persisted")
        XCTAssertEqual(saved.lock.withLock { saved.writes }, 2, "the root, then the whole map once (not once per file)")

        let listings = drive.transport.requests.compactMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems }
        for items in listings where items.contains(where: { $0.name == "q" && $0.value?.hasSuffix("in parents and trashed = false") == true }) {
            XCTAssertEqual(items.first { $0.name == "pageSize" }?.value, "1000")
            XCTAssertEqual(items.first { $0.name == "fields" }?.value, "nextPageToken,files(id,name,mimeType)")
        }

        // Opening a photo now asks Drive nothing but the bytes.
        let before = drive.transport.requests.count
        let id = try await c.fileID(path: "2019/b.jpg")
        XCTAssertEqual(id, "B")
        XCTAssertEqual(drive.transport.requests.count, before)
        let data = try await c.download(path: "2019/b.jpg")
        XCTAssertEqual(data, Data("JPEG".utf8))
        XCTAssertEqual(drive.transport.requests.count, before + 1)
    }

    func testAMissRefreshesItsFolderOnceThenFallsBackToTheLookup() async throws {
        let drive = Drive()
        let clock = Clock()
        let c = client(drive, now: { clock.now })
        _ = try await c.indexLibrary()
        drive.lock.withLock { drive.yearFiles.append(("new.jpg", "N")) }
        clock.now = clock.now.addingTimeInterval(120)

        var before = drive.transport.requests.count
        let id = try await c.fileID(path: "2019/new.jpg")
        XCTAssertEqual(id, "N", "a new photo: its folder is listed again")
        let refresh = drive.transport.requests[before...].map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "q" }!.value! }
        XCTAssertEqual(refresh, ["'Y' in parents and trashed = false", "'Y' in parents and trashed = false"], "both pages, no per-name query")
        let ids = await c.cachedIDs()
        XCTAssertEqual(ids["2019/a.jpg"], "A", "the rest of the folder is kept")

        // Missing again right away: no second listing of the folder, the per-name lookup answers.
        before = drive.transport.requests.count
        do {
            _ = try await c.fileID(path: "2019/missing.jpg")
            XCTFail("not on Drive")
        } catch GoogleDriveError.notFound {}
        let queries = drive.transport.requests[before...].map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "q" }!.value! }
        XCTAssertEqual(queries, ["'Y' in parents and name = 'missing.jpg' and trashed = false"])

        // Later, a miss lists the folder again.
        clock.now = clock.now.addingTimeInterval(120)
        before = drive.transport.requests.count
        _ = try? await c.fileID(path: "2019/missing.jpg")
        XCTAssertTrue(drive.transport.requests[before...].contains { $0.url.query?.contains("pageSize=1000") == true })
    }

    func testIndexReplacesStaleIDs() async throws {
        let drive = Drive()
        let c = client(drive, ids: ["": "R", "2019": "Y", "2019/a.jpg": "OLD", "2019/gone.jpg": "G"])
        _ = try await c.indexLibrary()
        let ids = await c.cachedIDs()
        XCTAssertEqual(ids["2019/a.jpg"], "A")
        XCTAssertNil(ids["2019/gone.jpg"], "a file no longer on Drive is forgotten")
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 2_000_000)
        var now: Date {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}
