import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
private let fixtureAt = "@"

@testable import MainCore

@MainActor private final class DraftMock: GmailTransport {
    enum Outcome { case response(GmailReply), dropped }
    var requests: [(URLRequest, Int)] = []
    var queue: [Outcome] = []
    func json(_ data: [String: Any], status: Int = 200) throws {
        queue.append(.response(.init(status: status, body: try JSONSerialization.data(withJSONObject: data))))
    }
    func fetch(_ request: URLRequest, maxBytes: Int) async throws -> GmailReply {
        requests.append((request, maxBytes))
        guard !queue.isEmpty else { throw GmailDraftIssue.invalidContent }
        switch queue.removeFirst() {
        case .response(let response): return response
        case .dropped: throw URLError(.timedOut)
        }
    }
}

@MainActor private final class FailingDraftLock: GmailDraftPendingLock {
    var value: UUID?
    var failRead = false
    var failBegin = false
    var failClear = false
    func pending() throws -> UUID? { if failRead { throw GmailDraftIssue.storage }; return value }
    func begin(_ id: UUID) throws {
        if failBegin { throw GmailDraftIssue.storage }
        guard value == nil else { throw GmailDraftIssue.uncertain }; value = id
    }
    func clear(_ id: UUID) throws {
        if failClear { throw GmailDraftIssue.storage }
        guard value == id else { throw GmailDraftIssue.uncertain }; value = nil
    }
}

@MainActor struct GmailDraftWriterTests {
    private let mailbox = "fixture\(fixtureAt)example.test"
    private func config() throws -> GmailDesktopConfig {
        try .init(clientID: "22345-compose-fixture.apps.googleusercontent.com", clientSecret: "synthetic-compose-secret")
    }
    private func OAuth(_ scope: GmailOAuthScope = .compose) throws -> GmailAttempt {
        .init(config: try config(), port: 31235, state: "fixture-state", verifier: "fixture-verifier", challenge: "fixture-challenge", permission: scope)
    }
    private func token(_ mock: DraftMock, scope: String? = GmailOAuthScope.compose.rawValue, refresh: String? = "fixture-compose-refresh") throws {
        var response: [String: Any] = ["access_token": "mock-access", "expires_in": 3600, "token_type": "Bearer"]
        if let scope { response["scope"] = scope }
        if let refresh { response["refresh_token"] = refresh }
        try mock.json(response)
    }
    private func authorize(_ mock: DraftMock, writer: GmailDraftWriter) async throws -> GmailComposeCredential {
        try token(mock)
        try mock.json(["emailAddress": mailbox])
        return try await writer.authorize(OAuth(), code: "fixture-compose-code")
    }
    private func response(_ mock: DraftMock, id: String = "draft_a", message: String = "msg_a", thread: String = "thread_new") throws {
        try mock.json(["id": id, "message": ["id": message, "threadId": thread]])
    }
    private func content() throws -> GmailDraftContent {
        try .init(to: "first\(fixtureAt)example.test, second\(fixtureAt)example.test", cc: "copy\(fixtureAt)example.test", bcc: "hidden\(fixtureAt)example.test",
                  subject: "Синтетическая тема", body: "Первая строка\nВторая строка")
    }
    private func decode(_ encoded: String) throws -> Data {
        let plain = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return try #require(Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4)))
    }
    private func payload(_ request: URLRequest) throws -> ([String: Any], String) {
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let message = try #require(json["message"] as? [String: Any])
        return (json, String(decoding: try decode(try #require(message["raw"] as? String)), as: UTF8.self))
    }

    @Test func composeOAuthSeparateExactScopeAndReadOnlyCannotEnterIt() async throws {
        let mock = DraftMock(), writer = GmailDraftWriter(http: mock)
        let compose = try OAuth()
        let params = Dictionary(uniqueKeysWithValues: (URLComponents(url: compose.authorization(), resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(params["scope"] == GmailOAuthScope.compose.rawValue && params["include_granted_scopes"] == "false")
        #expect(compose.authorization().host == "accounts.google.com" && params["code_challenge_method"] == "S256")
        await #expect(throws: GmailDraftIssue.scope) { try await writer.authorize(OAuth(.readOnly), code: "fixture") }
        let reader = GmailReader(http: mock)
        await #expect(throws: GmailIssue.authentication) { try await reader.authorize(compose, code: "fixture") }
        #expect(mock.requests.isEmpty)
        for scope in [nil, GmailAttempt.scope, GmailOAuthScope.compose.rawValue + " " + GmailAttempt.scope] as [String?] {
            try token(mock, scope: scope)
            await #expect(throws: GmailDraftIssue.scope) { try await writer.authorize(compose, code: "fixture") }
        }
        #expect(mock.requests.allSatisfy { $0.0.url == GmailAttempt.token })
        let credential = try await authorize(mock, writer: writer)
        #expect(credential.mailbox == mailbox && credential.scope == GmailOAuthScope.compose.rawValue)
        #expect(mock.requests.last?.0.url?.path == "/gmail/v1/users/me/profile")
    }

    @Test func exactPreviewCreatesOneMimeDraftAndUpdateChecksCurrentVersion() async throws {
        let mock = DraftMock(), writer = GmailDraftWriter(http: mock)
        let credential = try await authorize(mock, writer: writer)
        let draft = try content(), preview = try writer.prepare(draft, credential: credential)
        #expect(mock.requests.count == 2 && preview.mailbox == mailbox && !preview.updating && preview.content == draft)
        try response(mock)
        let receipt = try await writer.save(preview, credential: credential) { _ in Issue.record("unexpected rotation") }
        #expect(receipt.id == "draft_a" && receipt.messageID == "msg_a" && mock.requests.count == 3)
        let create = try #require(mock.requests.last?.0)
        #expect(create.httpMethod == "POST" && create.url?.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/drafts")
        let (json, mime) = try payload(create)
        #expect(json["id"] == nil && mime.contains("From: fixture\(fixtureAt)example.test") && mime.contains("To: first\(fixtureAt)example.test,\r\n second\(fixtureAt)example.test"))
        #expect(mime.contains("Cc: copy\(fixtureAt)example.test") && mime.contains("Bcc: hidden\(fixtureAt)example.test"))
        #expect(mime.contains("Subject: " + GmailDraftWire.encodedSubject(draft.subject)))
        let body = try #require(mime.components(separatedBy: "\r\n\r\n").last)
        #expect(String(decoding: try #require(Data(base64Encoded: body, options: .ignoreUnknownCharacters)), as: UTF8.self) == "Первая строка\r\nВторая строка")
        await #expect(throws: GmailDraftIssue.denied) { try await writer.save(preview, credential: credential) { _ in } }
        #expect(mock.requests.count == 3)
        let edited = try GmailDraftContent(to: "first\(fixtureAt)example.test", subject: "Изменённый черновик", body: "Следующая версия")
        let update = try writer.prepare(edited, credential: credential, updating: receipt)
        #expect(update.updating && mock.requests.count == 3)
        try response(mock) // current draft GET
        try response(mock, message: "msg_b") // update response
        let revised = try await writer.save(update, credential: credential) { _ in }
        #expect(revised.id == receipt.id && revised.messageID == "msg_b" && mock.requests.count == 5)
        #expect(mock.requests[3].0.httpMethod == "GET" && mock.requests[4].0.httpMethod == "PUT")
        #expect(mock.requests[4].0.url?.path == "/gmail/v1/users/me/drafts/draft_a")
        let (updatedJSON, _) = try payload(mock.requests[4].0)
        #expect(updatedJSON["id"] as? String == "draft_a")
        let stalePreview = try writer.prepare(edited, credential: credential, updating: revised)
        try response(mock, message: "different_version")
        await #expect(throws: GmailDraftIssue.conflict) { try await writer.save(stalePreview, credential: credential) { _ in } }
        #expect(mock.requests.count == 6 && mock.requests.last?.0.httpMethod == "GET")
    }

    @Test func invalidRecipientsAndHeaderControlsNeverReachTransportAndWrongCredentialCannotConfirm() async throws {
        for recipient in ["a\(fixtureAt)example.test\nBcc: hidden\(fixtureAt)example.test", "a\(fixtureAt)example.test; b\(fixtureAt)example.test", "Display <a\(fixtureAt)example.test>", "broken", "a\(fixtureAt)example.test,", "a..b\(fixtureAt)example.test"] {
            #expect(throws: GmailDraftIssue.invalidContent) { try GmailDraftContent(to: recipient, subject: "Test", body: "Test") }
        }
        #expect(throws: GmailDraftIssue.invalidContent) { try GmailDraftContent(to: "a\(fixtureAt)example.test", subject: "Test\r\nBcc: hidden\(fixtureAt)example.test", body: "Test") }
        #expect(throws: GmailDraftIssue.invalidContent) { try GmailDraftContent(to: "a\(fixtureAt)example.test", cc: "A\(fixtureAt)example.test", subject: "Test", body: "Test") }
        let mock = DraftMock(), writer = GmailDraftWriter(http: mock), credential = try await authorize(mock, writer: writer)
        let preview = try writer.prepare(content(), credential: credential)
        let foreign = GmailComposeCredential(config: try config(), refreshToken: "fixture-other-refresh", mailbox: mailbox)
        await #expect(throws: GmailDraftIssue.denied) { try await writer.save(preview, credential: foreign) { _ in } }
        #expect(mock.requests.count == 2)
        writer.cancelPreview()
        await #expect(throws: GmailDraftIssue.denied) { try await writer.save(preview, credential: credential) { _ in } }
    }

    @Test func nativeTransportAllowlistCannotSendOrDeleteOrWriteWithReadonly() throws {
        let body = Data("{}".utf8), token = "fixture-access"
        let draft = GmailDraftWire.request(path: "drafts", token: token, method: "POST", body: body)
        #expect(GmailDraftWire.permits(draft, permission: .compose, maxBytes: 65_536))
        #expect(!GmailDraftWire.permits(draft, permission: .readOnly, maxBytes: 65_536))
        for (path, method) in [("drafts/send", "POST"), ("messages/send", "POST"), ("drafts/draft_a", "DELETE"), ("drafts/send", "PUT"), ("messages", "GET")] {
            let request = GmailDraftWire.request(path: path, token: token, method: method, body: method == "GET" ? nil : body)
            #expect(!GmailDraftWire.permits(request, permission: .compose, maxBytes: 65_536), "\(path) \(method)")
        }
        var foreign = draft; foreign.url = URL(string: "https://example.test/gmail/v1/users/me/drafts")!
        #expect(!GmailDraftWire.permits(foreign, permission: .compose, maxBytes: 65_536))
        let profile = GmailDraftWire.request(path: "profile", token: token, query: [.init(name: "fields", value: "emailAddress")])
        #expect(GmailDraftWire.permits(profile, permission: .readOnly, maxBytes: 16_384))
    }

    @Test func uncertainWriteStopsFurtherWritesUntilManualCheck() async throws {
        let mock = DraftMock(), writer = GmailDraftWriter(http: mock), credential = try await authorize(mock, writer: writer)
        let preview = try writer.prepare(content(), credential: credential)
        mock.queue.append(.dropped)
        await #expect(throws: GmailDraftIssue.uncertain) { try await writer.save(preview, credential: credential) { _ in } }
        #expect(writer.uncertainty && mock.requests.count == 3)
        #expect(throws: GmailDraftIssue.uncertain) { try writer.prepare(content(), credential: credential) }
        writer.reset()
        #expect(writer.uncertainty)
        try writer.acknowledgeManualCheck()
        #expect(!writer.uncertainty)
        let retry = try writer.prepare(content(), credential: credential)
        #expect(mock.requests.count == 3)
        try token(mock, scope: nil, refresh: nil); try mock.json(["emailAddress": mailbox]); try mock.json(["id":"draft_x"], status: 200)
        await #expect(throws: GmailDraftIssue.uncertain) { try await writer.save(retry, credential: credential) { _ in } }
        #expect(writer.uncertainty && mock.requests.count == 6)
    }

    @Test func durablePendingMarkerSurvivesWriterReplacementAndBlocksAcrossSessions() async throws {
        let lock = GmailDraftMemoryLock(), mock = DraftMock()
        let writer = GmailDraftWriter(http: mock, lock: lock)
        let credential = try await authorize(mock, writer: writer)
        let preview = try writer.prepare(content(), credential: credential)
        #expect(try lock.pending() == nil)
        mock.queue.append(.dropped)
        await #expect(throws: GmailDraftIssue.uncertain) { try await writer.save(preview, credential: credential) { _ in } }
        let pending = try lock.pending()
        let marker = try #require(pending)
        let restored = GmailDraftWriter(http: mock, lock: lock)
        #expect(restored.uncertainty)
        #expect(throws: GmailDraftIssue.uncertain) { try restored.prepare(content(), credential: credential) }
        #expect(throws: GmailDraftIssue.uncertain) { try lock.begin(UUID()) }
        #expect(throws: GmailDraftIssue.uncertain) { try lock.clear(UUID()) }
        #expect(try lock.pending() == marker)
        try restored.acknowledgeManualCheck()
        #expect(try lock.pending() == nil)
        #expect(mock.requests.count == 3)
        let retry = try restored.prepare(content(), credential: credential)
        try token(mock, scope: nil, refresh: nil); try mock.json(["emailAddress": mailbox]); try response(mock)
        _ = try await restored.save(retry, credential: credential) { _ in }
        #expect(try lock.pending() == nil && !restored.uncertainty)
    }

    @Test func storageFailureBlocksDispatchAndVerifiedClearFailureRetainsMarker() async throws {
        let lock = FailingDraftLock(), mock = DraftMock()
        let writer = GmailDraftWriter(http: mock, lock: lock)
        let credential = try await authorize(mock, writer: writer)
        lock.failRead = true
        #expect(writer.uncertainty)
        #expect(throws: GmailDraftIssue.uncertain) { try writer.prepare(content(), credential: credential) }
        lock.failRead = false; lock.failBegin = true
        let rejected = try writer.prepare(content(), credential: credential)
        await #expect(throws: GmailDraftIssue.storage) { try await writer.save(rejected, credential: credential) { _ in } }
        #expect(mock.requests.count == 2 && lock.value == nil)
        lock.failBegin = false; lock.failClear = true
        let approved = try writer.prepare(content(), credential: credential)
        try response(mock)
        await #expect(throws: GmailDraftIssue.uncertain) { try await writer.save(approved, credential: credential) { _ in } }
        #expect(mock.requests.count == 3 && lock.value != nil)
        #expect(throws: GmailDraftIssue.storage) { try writer.acknowledgeManualCheck() }
        #expect(writer.uncertainty)
        lock.failClear = false
        try writer.acknowledgeManualCheck()
        #expect(!writer.uncertainty)
    }

    @Test func savedCredentialVerifiesMailboxAndRotationBeforeWrite() async throws {
        let mock = DraftMock(), writer = GmailDraftWriter(http: mock)
        let credential = GmailComposeCredential(config: try config(), refreshToken: "fixture-saved-refresh", mailbox: mailbox)
        let initial = try writer.prepare(content(), credential: credential)
        try token(mock, scope: nil, refresh: nil); try mock.json(["emailAddress": "other\(fixtureAt)example.test"])
        await #expect(throws: GmailDraftIssue.wrongMailbox) { try await writer.save(initial, credential: credential) { _ in } }
        #expect(mock.requests.count == 2 && !writer.uncertainty)
        let next = try writer.prepare(content(), credential: credential)
        try token(mock, scope: nil, refresh: "fixture-rotated-refresh"); try mock.json(["emailAddress": mailbox]); try response(mock)
        var rotated = false
        _ = try await writer.save(next, credential: credential) { value in
            #expect(mock.requests.count == 4 && value.refreshToken == "fixture-rotated-refresh")
            rotated = true
        }
        #expect(rotated && mock.requests.count == 5 && mock.requests.last?.0.httpMethod == "POST")
    }

    @Test func replyOnlyVerifiedSelectedMailboxAndThreadHeaders() async throws {
        let mock = DraftMock(), reader = GmailReader(http: mock)
        let readCredential = GmailCredential(config: try config(), refreshToken: "fixture-read-refresh")
        try token(mock, scope: GmailAttempt.scope, refresh: nil)
        try mock.json(["messages": [["id":"in_a"]]])
        try mock.json(["id":"in_a", "payload": ["headers":[["name":"From","value":"Sender <sender\(fixtureAt)example.test>"]]]])
        _ = try await reader.inbox(readCredential) { _ in }
        await #expect(throws: GmailDraftIssue.invalidReply) { try await reader.replyTarget("in_other", credential: readCredential) { _ in } }
        try mock.json(["emailAddress": mailbox])
        try mock.json(["id":"in_a", "threadId":"thread_in", "payload": ["headers":[
            ["name":"From","value":"Sender <sender\(fixtureAt)example.test>"], ["name":"Reply-To","value":"reply\(fixtureAt)example.test"],
            ["name":"Subject","value":"Синтетическая тема"], ["name":"Message-ID","value":"<parent\(fixtureAt)example.test>"],
            ["name":"References","value":"<first\(fixtureAt)example.test>"]]]])
        let target = try await reader.replyTarget("in_a", credential: readCredential) { _ in }
        #expect(target.recipient == "reply\(fixtureAt)example.test" && target.mailbox == mailbox && target.subject == "Re: Синтетическая тема")
        #expect(mock.requests.count == 5 && mock.requests[3].0.url?.path == "/gmail/v1/users/me/profile")
        let composeMock = DraftMock(), writer = GmailDraftWriter(http: composeMock), credential = try await authorize(composeMock, writer: writer)
        let content = try GmailDraftContent(to: target.recipient, subject: target.subject, body: "Мой ответ", reply: target)
        let preview = try writer.prepare(content, credential: credential)
        try response(composeMock, thread: "thread_in")
        _ = try await writer.save(preview, credential: credential) { _ in }
        let (json, mime) = try payload(try #require(composeMock.requests.last?.0))
        #expect((json["message"] as? [String: String])?["threadId"] == "thread_in")
        #expect(mime.contains("To: reply\(fixtureAt)example.test") && mime.contains("In-Reply-To: <parent\(fixtureAt)example.test>"))
        #expect(mime.contains("References: <first\(fixtureAt)example.test>\r\n <parent\(fixtureAt)example.test>"))
        #expect(throws: GmailDraftIssue.invalidReply) { try GmailDraftContent(to: "unrelated\(fixtureAt)example.test", subject: target.subject, body: "Test", reply: target) }
        let foreign = GmailComposeCredential(config: try config(), refreshToken: "fixture-foreign", mailbox: "other\(fixtureAt)example.test")
        #expect(throws: GmailDraftIssue.wrongMailbox) { try writer.prepare(content, credential: foreign) }
    }
}
