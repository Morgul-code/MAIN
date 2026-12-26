import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class FakeDrive: DriveTransport {
    var replies: [DriveReply]
    var requests: [URLRequest] = []
    init(_ replies: [DriveReply]) { self.replies = replies }
    func fetch(_ request: URLRequest, maxBytes: Int) async throws -> DriveReply {
        requests.append(request)
        guard !replies.isEmpty else { throw DriveIssue.unavailable }
        return replies.removeFirst()
    }
}
@Suite @MainActor struct DriveReaderTests {
    private func config() throws -> DriveDesktopConfig { try .init(clientID: "abcde.apps.googleusercontent.com", clientSecret: "fakeSecret123") }
    private func attempt() throws -> DriveAttempt { .init(config: try config(), port: 43210, state: "fake-state", verifier: "fake-verifier", challenge: "fake-challenge") }
    private func credential() throws -> DriveCredential { .init(config: try config(), refreshToken: "fake-refresh", permissionID: "1111", email: ("fixture" + "@" + "example.test")) }
    private func reply(_ object: [String: Any], status: Int = 200) throws -> DriveReply { .init(status: status, body: try JSONSerialization.data(withJSONObject: object)) }
    private func token(scope: String? = DriveAttempt.scope, refresh: String? = "fake-refresh") throws -> DriveReply {
        var object: [String: Any] = ["access_token": "fake-access", "expires_in": 3600, "token_type": "Bearer"]
        if let scope { object["scope"] = scope }; if let refresh { object["refresh_token"] = refresh }
        return try reply(object)
    }
    private func identity(_ id: String = "1111") throws -> DriveReply { try reply(["user": ["permissionId": id, "emailAddress": ("fixture" + "@" + "example.test")]]) }
    private func page(id: String = "fixture-file", name: String = "Example", next: String? = nil, partial: Bool = false) throws -> DriveReply {
        var row: [String: Any] = ["files": [["id": id, "name": name, "mimeType": "text/plain", "modifiedTime": "2026-01-02T03:04:05.000Z", "size": "123"]], "incompleteSearch": partial]
        if let next { row["nextPageToken"] = next }
        return try reply(row)
    }
    private func q(_ r: URLRequest) -> [String: String] { Dictionary(uniqueKeysWithValues: (URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) }

    @Test func oauthOnlyMetadataAndVerifiedCallback() throws {
        let a = try attempt()
        let fields = q(URLRequest(url: a.authorization()))
        #expect(fields["scope"] == "https://www.googleapis.com/auth/drive.metadata.readonly")
        #expect(fields["include_granted_scopes"] == "false")
        #expect(fields["code_challenge_method"] == "S256")
        #expect(try a.callback(URL(string: "http://127.0.0.1:43210/?state=fake-state&code=fake-code")!) == "fake-code")
        for url in ["http://localhost:43210/?state=fake-state&code=fake-code", "http://127.0.0.1:43210/?state=wrong&code=a", "http://127.0.0.1:43210/?state=fake-state&code=a&code=b"] {
            #expect(throws: DriveIssue.callback) { try a.callback(URL(string: url)!) }
        }
        let exchange = a.exchange("fake-code")
        #expect(exchange.url == DriveAttempt.token && exchange.httpMethod == "POST")
        #expect(String(data: exchange.httpBody!, encoding: .utf8)?.contains("code_verifier=fake-verifier") == true)
    }
    @Test func authorizesIdentityBeforeListingAndEscapesQuery() async throws {
        let fake = FakeDrive([try token(), try identity(), try page()])
        let reader = DriveReader(http: fake)
        let c = try await reader.authorize(attempt(), code: "fake-code")
        #expect(c.permissionID == "1111" && c.email == ("fixture" + "@" + "example.test"))
        #expect(fake.requests.map { $0.url!.path } == ["/token", "/drive/v3/about"])
        let result = try await reader.list(c, search: "X' or trashed=true\\", update: { _ in Issue.record("Unexpected rotation") })
        #expect(result.files.first?.name == "Example" && result.files.first?.size == 123 && result.files.first?.modified != nil)
        let req = try #require(fake.requests.last)
        #expect(req.httpMethod == "GET" && req.url?.host == "www.googleapis.com" && req.url?.path == "/drive/v3/files")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer fake-access")
        let fields = q(req)
        #expect(fields["q"] == "trashed = false and name contains 'X\\' or trashed=true\\\\'")
        #expect(fields["fields"] == "nextPageToken,incompleteSearch,files(id,name,mimeType,modifiedTime,size)")
        #expect(fields["pageSize"] == "30" && fields["corpora"] == "user")
        #expect(fields["alt"] == nil && fields["supportsAllDrives"] == "false")
    }
    @Test func rejectsBroadScopeAndWrongAccountBeforeFiles() async throws {
        let f = FakeDrive([try token(scope: DriveAttempt.scope + " https://www.googleapis.com/auth/drive")])
        let reader = DriveReader(http: f)
        await #expect(throws: DriveIssue.scope) { try await reader.authorize(attempt(), code: "fake") }
        #expect(f.requests.count == 1)
        let wrong = FakeDrive([try token(scope: nil, refresh: "rotated"), try identity("different")])
        let r = DriveReader(http: wrong)
        await #expect(throws: DriveIssue.account) { try await r.list(credential(), search: "", update: { _ in Issue.record("Wrong account must never rotate") }) }
        #expect(wrong.requests.count == 2 && wrong.requests.last?.url?.path == "/drive/v3/about")
    }
    @Test func scopedRotationAndBoundedPagination() async throws {
        let fake = FakeDrive([try token(scope: nil, refresh: "rotated"), try identity(), try page(next: "one"),
                              try page(next: "two", partial: true), try page(id: "other", name: "A\u{202e}B", next: "three")])
        let reader = DriveReader(http: fake)
        var rotated: DriveCredential?
        let result = try await reader.list(credential(), search: "", update: { rotated = $0 })
        #expect(rotated?.refreshToken == "rotated" && rotated?.permissionID == "1111")
        #expect(fake.requests.count == 5 && result.pages == 3 && result.hasMore && result.incompleteSearch)
        #expect(result.files.count == 2 && result.files.last?.name == "AB")
        #expect(q(fake.requests[3])["pageToken"] == "one")
        #expect(q(fake.requests[4])["pageToken"] == "two")
    }
    @Test func cancellationLimitsRepeatAndRevoke() async throws {
        let repeated = FakeDrive([try token(), try identity(), try page(next: "one"), try page(next: "one")])
        let r = DriveReader(http: repeated)
        await #expect(throws: DriveIssue.invalid) { try await r.list(credential(), search: "", update: { _ in }) }
        #expect(repeated.requests.count == 4)
        await #expect(throws: DriveIssue.invalid) { try await r.list(credential(), search: String(repeating: "a", count: 257), update: { _ in }) }
        #expect(repeated.requests.count == 4)
        let revoked = FakeDrive([.init(status: 200, body: Data())])
        let read = DriveReader(http: revoked)
        try await read.revoke(credential())
        #expect(revoked.requests.count == 1 && revoked.requests[0].url == DriveAttempt.revoke && revoked.requests[0].httpMethod == "POST")
        #expect(String(data: revoked.requests[0].httpBody!, encoding: .utf8) == "token=fake-refresh")
        let failure = FakeDrive([.init(status: 429, body: Data())])
        await #expect(throws: DriveIssue.limit) { try await DriveReader(http: failure).revoke(credential()) }
        #expect(failure.requests.count == 1)
    }
}
