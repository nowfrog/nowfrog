import Foundation
import XCTest
@testable import NowfrogCore

final class GoogleDriveTests: XCTestCase {
    let config = GoogleOAuthConfig(clientID: "1234-abcd.apps.googleusercontent.com")

    func testRedirectAndAuthorizationURL() throws {
        XCTAssertEqual(config.redirectScheme, "com.googleusercontent.apps.1234-abcd")
        XCTAssertEqual(config.redirectURI, "com.googleusercontent.apps.1234-abcd:/oauth2redirect")
        let flat = Data(#"{"nowfrog":"https://w.example","google.iosClientId":" 1234-abcd.apps.googleusercontent.com "}"#.utf8)
        XCTAssertEqual(ServiceEndpoints.googleClientID(flat), "1234-abcd.apps.googleusercontent.com")
        let nested = Data(#"{"nowfrog":"https://w.example","google":{"iosClientId":"9-z.apps.googleusercontent.com"}}"#.utf8)
        XCTAssertEqual(ServiceEndpoints.googleClientID(nested), "9-z.apps.googleusercontent.com")
        XCTAssertEqual(try ServiceEndpoints.decode(nested).url(.nowfrog)?.absoluteString, "https://w.example", "a nested block does not break the addresses")
        XCTAssertNil(ServiceEndpoints.googleClientID(Data("{}".utf8)))
        XCTAssertNil(GoogleOAuthConfig.make("  "))
        XCTAssertNil(GoogleOAuthConfig.make(nil))
        XCTAssertEqual(GoogleOAuthConfig.make(" x.apps.googleusercontent.com ")?.clientID, "x.apps.googleusercontent.com")
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM") // RFC 7636 appendix B
        let url = GoogleOAuth.authorizationURL(config, pkce: pkce, state: "s1")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let q = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(q["client_id"], config.clientID)
        XCTAssertEqual(q["redirect_uri"], config.redirectURI)
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["scope"], "https://www.googleapis.com/auth/drive.readonly", "connecting asks only to read")
        XCTAssertEqual(q["include_granted_scopes"], "true")
        let deleting = GoogleOAuth.authorizationURL(config, pkce: pkce, state: "s2", forDeleting: true)
        let dq = Dictionary(uniqueKeysWithValues: URLComponents(url: deleting, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(dq["scope"], "https://www.googleapis.com/auth/drive", "the first delete asks for the trash scope on top")
        XCTAssertEqual(dq["include_granted_scopes"], "true")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], pkce.challenge)
        XCTAssertEqual(q["state"], "s1")
        XCTAssertEqual(GoogleOAuth.code(from: URL(string: "\(config.redirectURI)?state=s1&code=4/xyz")!, state: "s1"), "4/xyz")
        XCTAssertNil(GoogleOAuth.code(from: URL(string: "\(config.redirectURI)?state=evil&code=4/xyz")!, state: "s1"))
        XCTAssertTrue(PKCE.random().verifier.count >= 43)
    }

    func testTokenExchangeAndRefresh() async throws {
        let web = MockTransport { req in
            let body = String(data: req.body ?? Data(), encoding: .utf8) ?? ""
            if body.contains("grant_type=authorization_code") {
                return MockTransport.json(200, #"{"access_token":"A1","expires_in":3600,"refresh_token":"R1","token_type":"Bearer"}"#)
            }
            return MockTransport.json(200, #"{"access_token":"A2","expires_in":3600,"token_type":"Bearer"}"#)
        }
        let now = Date(timeIntervalSince1970: 1_000_000)
        let t = try await GoogleOAuth.exchange(code: "c", pkce: PKCE(verifier: String(repeating: "v", count: 43)), config: config, transport: web, now: now)
        XCTAssertEqual(t, GoogleTokens(accessToken: "A1", expiresAt: now.addingTimeInterval(3600), refreshToken: "R1"))
        XCTAssertEqual(web.requests[0].url.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertTrue(String(data: web.requests[0].body!, encoding: .utf8)!.contains("code_verifier=vvvv"))
        let r = try await GoogleOAuth.refresh(t, config: config, transport: web, now: now)
        XCTAssertEqual(r.accessToken, "A2")
        XCTAssertEqual(r.refreshToken, "R1", "a refresh keeps the refresh token")
    }

    /// A tiny fake Drive: root folder R (with the marker), year folder Y, one file F.
    final class FakeDrive: @unchecked Sendable {
        let lock = NSLock()
        var acceptedToken = "A1"
        var fileGone = false
        /// What a PATCH (trash) answers: nil = 200.
        var trashAnswer: HTTPResponse?
        var trashed: [String] = []
        /// Extra items named 'It\'s.jpg' in the 2019 folder (duplicates), and what 'Dir.jpg' is.
        var duplicate = false
        lazy var transport = MockTransport { [unowned self] req in self.answer(req) }

        func answer(_ req: HTTPRequest) -> HTTPResponse {
            if req.url.host == "oauth2.googleapis.com" {
                return MockTransport.json(200, #"{"access_token":"A2","expires_in":3600}"#)
            }
            let token = lock.withLock { acceptedToken }
            guard req.headers["Authorization"] == "Bearer \(token)" else { return MockTransport.json(401, "{}") }
            let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
            if req.url.path == "/drive/v3/files" {
                if q.contains("name = '.nowfrog-photos'") { return MockTransport.json(200, #"{"files":[{"id":"M","parents":["R"]}]}"#) }
                if q.contains("'R' in parents") && q.contains("name = '2019'") {
                    return MockTransport.json(200, #"{"files":[{"id":"Y","name":"2019","mimeType":"application/vnd.google-apps.folder","parents":["R"]}]}"#)
                }
                if q.contains("'R' in parents") && q.contains("name = 'Senza data'") {
                    // A "folder" that is really a file: never trusted.
                    return MockTransport.json(200, #"{"files":[{"id":"S","mimeType":"image/jpeg","parents":["R"]}]}"#)
                }
                if q.contains("'Y' in parents") && q.contains("name = 'Dir.jpg'") {
                    return MockTransport.json(200, #"{"files":[{"id":"D","mimeType":"application/vnd.google-apps.folder","parents":["Y"]}]}"#)
                }
                if q.contains("'Y' in parents") && q.contains("name = 'Elsewhere.jpg'") {
                    return MockTransport.json(200, #"{"files":[{"id":"E","mimeType":"image/jpeg","parents":["Q"]}]}"#)
                }
                if q.contains("'Y' in parents") && q.contains("name = 'It\\'s.jpg'") {
                    let (gone, dup) = lock.withLock { (fileGone, duplicate) }
                    if dup { return MockTransport.json(200, #"{"files":[{"id":"F","mimeType":"image/jpeg","parents":["Y"]},{"id":"F3","mimeType":"image/jpeg","parents":["Y"]}]}"#) }
                    return MockTransport.json(200, gone ? #"{"files":[{"id":"F2","mimeType":"image/jpeg","parents":["Y"]}]}"#
                                                        : #"{"files":[{"id":"F","mimeType":"image/jpeg","parents":["Y"]}]}"#)
                }
                return MockTransport.json(200, #"{"files":[]}"#)
            }
            if req.method == "PATCH" {
                let id = String(req.url.path.dropFirst("/drive/v3/files/".count))
                return lock.withLock {
                    if let a = trashAnswer { return a }
                    if id == "F" && fileGone { return MockTransport.json(404, "{}") }
                    trashed.append(id + " " + (String(data: req.body ?? Data(), encoding: .utf8) ?? ""))
                    return MockTransport.json(200, #"{"id":"\#(id)","trashed":true}"#)
                }
            }
            if req.url.path == "/drive/v3/files/F" {
                return lock.withLock { fileGone } ? MockTransport.json(404, "{}") : HTTPResponse(status: 200, body: Data("JPEG".utf8))
            }
            if req.url.path == "/drive/v3/files/F2" { return HTTPResponse(status: 200, body: Data("JPEG2".utf8)) }
            return MockTransport.json(404, "{}")
        }
    }

    func testFindsRootByMarkerResolvesPathsAndCaches() async throws {
        let drive = FakeDrive()
        let tokens = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1"))
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: tokens)
        let root = try await client.libraryRoot()
        XCTAssertEqual(root, "R")
        let data = try await client.download(path: "2019/It's.jpg")
        XCTAssertEqual(String(data: data, encoding: .utf8), "JPEG")
        let before = drive.transport.requests.count
        _ = try await client.download(path: "2019/It's.jpg")
        XCTAssertEqual(drive.transport.requests.count, before + 1, "folder and file ids are cached")
        let cached = await client.cachedIDs()
        XCTAssertEqual(cached["2019/It's.jpg"], "F")
        XCTAssertEqual(cached[""], "R")

        drive.lock.withLock { drive.fileGone = true }
        let moved = try await client.download(path: "2019/It's.jpg")
        XCTAssertEqual(String(data: moved, encoding: .utf8), "JPEG2", "a 404 re-resolves the path once")
        await XCTAssertThrowsAsync(try await client.download(path: "2020/none.jpg"))
    }

    func testRestoresAndDeletesOnlyWhatIsInTheTrash() async throws {
        let state = NSLock()
        nonisolated(unsafe) var files = ["F": true, "K": false]
        let transport = MockTransport { req in
            let id = String(req.url.path.dropFirst("/drive/v3/files/".count))
            return state.withLock {
                guard let trashed = files[id] else { return MockTransport.json(404, "{}") }
                switch req.method {
                case "PATCH":
                    XCTAssertEqual(String(data: req.body ?? Data(), encoding: .utf8), #"{"trashed":false}"#)
                    files[id] = false
                case "DELETE":
                    files[id] = nil
                    return HTTPResponse(status: 204)
                default: break
                }
                return MockTransport.json(200, #"{"id":"\#(id)","trashed":\#(req.method == "PATCH" ? false : trashed)}"#)
            }
        }
        let tokens = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1",
                                                     scope: "https://www.googleapis.com/auth/drive"))
        let client = GoogleDriveClient(config: config, transport: transport, tokens: tokens)
        try await client.untrash(fileID: "F")
        XCTAssertEqual(state.withLock { files["F"] }, false)
        await XCTAssertThrowsAsync(try await client.deleteForever(fileID: "K"))
        XCTAssertEqual(state.withLock { files["K"] }, false, "a file that is not in the trash is never deleted for good")
        state.withLock { files["F"] = true }
        try await client.deleteForever(fileID: "F")
        XCTAssertNil(state.withLock { files["F"] })
        try await client.deleteForever(fileID: "F")
        await XCTAssertThrowsAsync(try await client.untrash(fileID: "F"))
    }

    func testRefreshesOnceOn401() async throws {
        let drive = FakeDrive()
        drive.acceptedToken = "A2"
        let tokens = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1"))
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: tokens)
        let root = try await client.libraryRoot()
        XCTAssertEqual(root, "R")
        let saved = await tokens.load()
        XCTAssertEqual(saved?.accessToken, "A2")
    }

    func testNotConnected() async throws {
        let client = GoogleDriveClient(config: config, transport: FakeDrive().transport, tokens: MemoryGoogleTokens(nil))
        do {
            _ = try await client.libraryRoot()
            XCTFail("expected notConnected")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .notConnected)
        }
    }

    func testTokensRememberTheirScope() async throws {
        let web = MockTransport { req in
            let body = String(data: req.body ?? Data(), encoding: .utf8) ?? ""
            if body.contains("grant_type=authorization_code") {
                return MockTransport.json(200, #"{"access_token":"A1","expires_in":3600,"refresh_token":"R1","scope":"https://www.googleapis.com/auth/drive.readonly https://www.googleapis.com/auth/drive"}"#)
            }
            return MockTransport.json(200, #"{"access_token":"A2","expires_in":3600}"#)
        }
        let t = try await GoogleOAuth.exchange(code: "c", pkce: PKCE(verifier: String(repeating: "v", count: 43)), config: config, transport: web)
        XCTAssertEqual(t.scope, "https://www.googleapis.com/auth/drive.readonly https://www.googleapis.com/auth/drive")
        XCTAssertTrue(t.canTrash)
        let r = try await GoogleOAuth.refresh(t, config: config, transport: web)
        XCTAssertTrue(r.canTrash, "a refresh without scope keeps the granted one")
        // Tokens saved before the full Drive scope (no `scope` field, or the read-only one) cannot trash.
        let old = try JSONDecoder().decode(GoogleTokens.self, from: Data(#"{"accessToken":"A","expiresAt":0,"refreshToken":"R"}"#.utf8))
        XCTAssertNil(old.scope)
        XCTAssertFalse(old.canTrash)
        XCTAssertFalse(GoogleTokens(accessToken: "A", expiresAt: .distantFuture, refreshToken: nil,
                                    scope: "https://www.googleapis.com/auth/drive.readonly").canTrash)
        XCTAssertTrue(GoogleTokens(accessToken: "A", expiresAt: .distantFuture, refreshToken: nil,
                                   scope: "openid https://www.googleapis.com/auth/drive email").canTrash)
    }

    private func fullTokens() -> MemoryGoogleTokens {
        MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1",
                                        scope: GoogleOAuthConfig.scope + " " + GoogleOAuthConfig.deleteScope))
    }

    func testTrashResolvesFreshAndPatchesExactlyThatFile() async throws {
        let drive = FakeDrive()
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens(),
                                       cachedIDs: ["": "R", "2019": "OLDY", "2019/It's.jpg": "OLD"])
        let canTrash = await client.canTrash()
        XCTAssertTrue(canTrash)
        let id = try await client.resolveForTrash(path: "2019/It's.jpg")
        XCTAssertEqual(id, "F", "cached ids below the library folder are not trusted for a delete")
        try await client.trash(fileID: id)
        XCTAssertEqual(drive.trashed, [#"F {"trashed":true}"#])
        let patch = try XCTUnwrap(drive.transport.requests.last)
        XCTAssertEqual(patch.method, "PATCH")
        XCTAssertEqual(patch.headers["Content-Type"], "application/json")
        XCTAssertEqual(patch.url.path, "/drive/v3/files/F")
    }

    func testTrashOfAFileAlreadyGoneIsDoneAndNeverReResolves() async throws {
        let drive = FakeDrive()
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        let id = try await client.resolveForTrash(path: "2019/It's.jpg")
        drive.lock.withLock { drive.fileGone = true }
        let before = drive.transport.requests.count
        try await client.trash(fileID: id)
        XCTAssertEqual(drive.transport.requests.count, before + 1, "one PATCH, no lookup by name")
        XCTAssertTrue(drive.trashed.isEmpty, "F2 (a new file with the same name) is never touched")
        do {
            _ = try await client.resolveForTrash(path: "2020/none.jpg")
            XCTFail("expected notFound")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .notFound("2020/none.jpg"))
        }
    }

    func testTrashRefusesAnythingOutsideTheArchive() async throws {
        let drive = FakeDrive()
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        for bad in ["", "/2019/a.jpg", "2019/../x.jpg", "../2019/a.jpg", "2019", "2019/", "2019/a/b.jpg", "Foto/a.jpg",
                    "201/a.jpg", "2019/..", "2019/.", "Senza data", "./a.jpg", "2019//a.jpg"] {
            do {
                _ = try await client.resolveForTrash(path: bad)
                XCTFail("accepted \(bad)")
            } catch let e as GoogleDriveError {
                XCTAssertEqual(e, .notInArchive(bad), bad)
            }
        }
        XCTAssertTrue(drive.transport.requests.isEmpty, "bad paths never reach Drive")
        for (path, want) in [("2019/Dir.jpg", GoogleDriveError.notInArchive("2019/Dir.jpg")),
                             ("2019/Elsewhere.jpg", .notInArchive("2019/Elsewhere.jpg")),
                             ("Senza data/x.jpg", .notInArchive("Senza data/x.jpg"))] {
            do {
                _ = try await client.resolveForTrash(path: path)
                XCTFail("accepted \(path)")
            } catch let e as GoogleDriveError {
                XCTAssertEqual(e, want, path)
            }
        }
        drive.lock.withLock { drive.duplicate = true }
        do {
            _ = try await client.resolveForTrash(path: "2019/It's.jpg")
            XCTFail("expected ambiguous")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .ambiguous("2019/It's.jpg"))
        }
        do {
            try await client.trash(fileID: "R")
            XCTFail("the library folder itself is never trashed")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .notInArchive("R"))
        }
        XCTAssertTrue(drive.trashed.isEmpty)
    }

    func testTrashNeedsTheFullDriveScope() async throws {
        let drive = FakeDrive()
        let readOnly = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1",
                                                       scope: GoogleOAuthConfig.scope))
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: readOnly)
        let canTrash = await client.canTrash()
        XCTAssertFalse(canTrash)
        for attempt in 0..<2 {
            do {
                if attempt == 0 { _ = try await client.resolveForTrash(path: "2019/It's.jpg") } else { try await client.trash(fileID: "F") }
                XCTFail("expected needsReconnect")
            } catch let e as GoogleDriveError {
                XCTAssertEqual(e, .needsReconnect)
                XCTAssertEqual(e.errorDescription, "Reconnect Google Drive to delete photos")
            }
        }
        XCTAssertTrue(drive.transport.requests.isEmpty, "nothing is asked of Drive without the scope")
        let none = GoogleDriveClient(config: config, transport: drive.transport, tokens: MemoryGoogleTokens(nil))
        await XCTAssertThrowsAsync(try await none.trash(fileID: "F"))

        // A token whose scope looks right but that Drive refuses (narrowed in the Google account) asks to reconnect too.
        drive.trashAnswer = MockTransport.json(403, #"{"error":{"code":403,"errors":[{"reason":"insufficientPermissions"}],"status":"PERMISSION_DENIED","details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#)
        let full = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        do {
            try await full.trash(fileID: "F")
            XCTFail("expected needsReconnect")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .needsReconnect)
        }
        // Another 403 (a file shared with Andrea that he cannot trash) is a plain failure.
        drive.trashAnswer = MockTransport.json(403, #"{"error":{"code":403,"errors":[{"reason":"insufficientFilePermissions"}]}}"#)
        do {
            try await full.trash(fileID: "F")
            XCTFail("expected forbidden")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .http(403))
        }
    }

    func testQueryEscaping() {
        XCTAssertEqual(GoogleDriveClient.quoted("It's a \\ test"), #"'It\'s a \\ test'"#)
    }
}

func XCTAssertThrowsAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
}
