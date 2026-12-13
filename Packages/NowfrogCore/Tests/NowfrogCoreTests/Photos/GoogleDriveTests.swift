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
        XCTAssertEqual(q["scope"], "https://www.googleapis.com/auth/drive")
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
                if q.contains("'R' in parents") && q.contains("name = '2019'") { return MockTransport.json(200, #"{"files":[{"id":"Y","name":"2019"}]}"#) }
                if q.contains("'Y' in parents") && q.contains("name = 'It\\'s.jpg'") {
                    return MockTransport.json(200, lock.withLock { fileGone } ? #"{"files":[{"id":"F2"}]}"# : #"{"files":[{"id":"F"}]}"#)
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
                return MockTransport.json(200, #"{"access_token":"A1","expires_in":3600,"refresh_token":"R1","scope":"https://www.googleapis.com/auth/drive"}"#)
            }
            return MockTransport.json(200, #"{"access_token":"A2","expires_in":3600}"#)
        }
        let t = try await GoogleOAuth.exchange(code: "c", pkce: PKCE(verifier: String(repeating: "v", count: 43)), config: config, transport: web)
        XCTAssertEqual(t.scope, "https://www.googleapis.com/auth/drive")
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
                                        scope: GoogleOAuthConfig.scope))
    }

    func testTrashPatchesTheResolvedFile() async throws {
        let drive = FakeDrive()
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        let canTrash = await client.canTrash()
        XCTAssertTrue(canTrash)
        try await client.trash(path: "2019/It's.jpg")
        XCTAssertEqual(drive.trashed, [#"F {"trashed":true}"#])
        let patch = try XCTUnwrap(drive.transport.requests.last)
        XCTAssertEqual(patch.method, "PATCH")
        XCTAssertEqual(patch.headers["Content-Type"], "application/json")
        let cached = await client.cachedIDs()
        XCTAssertNil(cached["2019/It's.jpg"], "a trashed file's id is forgotten")
        XCTAssertEqual(cached["2019"], "Y", "its folder stays cached")
    }

    func testTrashReResolvesOnceOn404() async throws {
        let drive = FakeDrive()
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        _ = try await client.fileID(path: "2019/It's.jpg")
        drive.lock.withLock { drive.fileGone = true }
        try await client.trash(path: "2019/It's.jpg")
        XCTAssertEqual(drive.trashed, [#"F2 {"trashed":true}"#])
        do {
            try await client.trash(path: "2020/none.jpg")
            XCTFail("expected notFound")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .notFound("2020/none.jpg"))
        }
    }

    func testTrashNeedsTheFullDriveScope() async throws {
        let drive = FakeDrive()
        let readOnly = MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1"))
        let client = GoogleDriveClient(config: config, transport: drive.transport, tokens: readOnly)
        let canTrash = await client.canTrash()
        XCTAssertFalse(canTrash)
        do {
            try await client.trash(path: "2019/It's.jpg")
            XCTFail("expected needsReconnect")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .needsReconnect)
            XCTAssertEqual(e.errorDescription, "Reconnect Google Drive to delete photos")
        }
        XCTAssertTrue(drive.trashed.isEmpty)
        XCTAssertTrue(drive.transport.requests.isEmpty, "nothing is asked of Drive without the scope")

        // A token whose scope looks right but that Drive refuses (revoked in the Google account) asks to reconnect too.
        drive.trashAnswer = MockTransport.json(403, #"{"error":{"code":403,"errors":[{"reason":"insufficientPermissions"}],"status":"PERMISSION_DENIED","details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#)
        let full = GoogleDriveClient(config: config, transport: drive.transport, tokens: fullTokens())
        do {
            try await full.trash(path: "2019/It's.jpg")
            XCTFail("expected needsReconnect")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .needsReconnect)
        }
        // Another 403 (a file shared with Andrea that he cannot trash) is a plain failure.
        drive.trashAnswer = MockTransport.json(403, #"{"error":{"code":403,"errors":[{"reason":"insufficientFilePermissions"}]}}"#)
        do {
            try await full.trash(path: "2019/It's.jpg")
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
