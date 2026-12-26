import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class GmailMock: GmailTransport {
    var recorded: [(URLRequest, Int)] = []
    var pending: [GmailReply] = []
    func enqueue(_ value: [String: Any], status: Int = 200) throws {
        pending.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: value)))
    }
    func fetch(_ request: URLRequest, maxBytes: Int) async throws -> GmailReply {
        recorded.append((request, maxBytes))
        guard !pending.isEmpty else { throw GmailIssue.invalid }
        return pending.removeFirst()
    }
}

@MainActor struct GmailReaderTests {
    private func config() throws -> GmailDesktopConfig {
        try .init(clientID: "12345-fixture.apps.googleusercontent.com", clientSecret: "synthetic-client-secret")
    }
    private func attempt() throws -> GmailAttempt {
        .init(config: try config(), port: 31234, state: "fixture-state", verifier: "fixture-verifier", challenge: "fixture-challenge")
    }
    private func credential() throws -> GmailCredential {
        .init(config: try config(), refreshToken: "fixture-refresh")
    }
    private func parameters(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
    }
    private func token(_ mock: GmailMock, scope: String? = GmailAttempt.scope, refresh: String? = "fixture-refresh") throws {
        var row: [String: Any] = ["access_token": ["fixture", "access"].joined(separator: "-"), "expires_in": 3600, "token_type": "Bearer"]
        if let scope { row["scope"] = scope }
        if let refresh { row["refresh_token"] = refresh }
        try mock.enqueue(row)
    }
    private func headers(_ id: String) -> [String: Any] {
        ["id": id, "labelIds": ["INBOX", "UNREAD"],
         "payload": ["headers": [["name":"From", "value":"Synthetic sender"],
                                  ["name":"Subject","value":"Synthetic subject"],
                                  ["name":"Date","value":"Synthetic date"]]]]
    }

    @Test func browserURLIsOfficialAndReadOnlyPKCE() throws {
        let attempt = try attempt()
        let url = attempt.authorization()
        #expect(url.host == "accounts.google.com")
        #expect(url.scheme == "https")
        let p = parameters(url)
        #expect(p["scope"] == GmailAttempt.scope)
        #expect(p["state"] == attempt.state)
        #expect(p["code_challenge"] == attempt.challenge)
        #expect(p["code_challenge_method"] == "S256")
        #expect(p["access_type"] == "offline")
        #expect(p["include_granted_scopes"] == "false")
        #expect(p["redirect_uri"] == "http://127.0.0.1:31234")
        #expect(!url.absoluteString.contains(attempt.config.clientSecret))
        #expect(!url.absoluteString.contains(attempt.verifier))
        #expect(throws: GmailIssue.configuration) {
            _ = try GmailDesktopConfig(clientID: "fake.example.org", clientSecret: "synthetic-client-secret")
        }
    }

    @Test func rejectsInvalidCallbackAndAcceptsOnlyMatchingState() throws {
        let a = try attempt()
        #expect(try a.callback(URL(string: a.redirect + "?code=fixture-code&state=fixture-state")!) == "fixture-code")
        #expect(try a.callback(URL(string: a.redirect + "/?code=fixture-code&state=fixture-state")!) == "fixture-code")
        for bad in [
            a.redirect + "/malformed?code=a&state=fixture-state",
            a.redirect + "?code=fixture-code",
            a.redirect + "?code=fixture-code&state=another",
            a.redirect + "?code=a&code=b&state=fixture-state",
            a.redirect + "?code=a&state=another&state=fixture-state",
            a.redirect + "?code=a&state=fixture-state#fragment",
            a.redirect + "?code=a&state=fixture-state&iss=https://example.org",
            "http://evil.example:31234/gmail/callback?code=a&state=fixture-state"
        ] {
            #expect(throws: GmailIssue.callback) { try a.callback(URL(string: bad)!) }
        }
        #expect(throws: GmailIssue.cancelledSignIn) {
            try a.callback(URL(string: a.redirect + "?error=access_denied&state=fixture-state")!)
        }
    }

    @Test func exchangePostsOnlyToOfficialTokenAndRejectsBroaderGrant() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), a = try attempt()
        try token(mock)
        let received = try await reader.authorize(a, code: "fixture-code")
        #expect(received == (try credential()))
        let req = try #require(mock.recorded.first?.0)
        #expect(req.url == GmailAttempt.token)
        #expect(req.httpMethod == "POST")
        let body = String(decoding: try #require(req.httpBody), as: UTF8.self)
        #expect(body.contains("code_verifier=fixture-verifier"))
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("client_secret=synthetic-client-secret"))
        try token(mock, scope: GmailAttempt.scope + " https://mail.google.com/")
        await #expect(throws: GmailIssue.scope) { try await reader.authorize(a, code: "fixture-code") }
        try token(mock, scope: nil)
        await #expect(throws: GmailIssue.scope) { try await reader.authorize(a, code: "fixture-code") }
        try token(mock, refresh: nil)
        await #expect(throws: GmailIssue.authentication) { try await reader.authorize(a, code: "fixture-code") }
    }

    @Test func boundedInboxFetchesHeadersOnlyAndNoUnselectedPreview() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock, scope: nil, refresh: nil)
        try mock.enqueue(["messages": [["id":"msg_a"],["id":"msg_b"]], "nextPageToken":"another"])
        try mock.enqueue(headers("msg_a"))
        try mock.enqueue(headers("msg_b"))
        let inbox = try await reader.inbox(c) { _ in Issue.record("Unexpected rotation") }
        #expect(inbox.messages.count == 2 && inbox.hasMore)
        #expect(inbox.messages[0].subject == "Synthetic subject")
        #expect(inbox.messages.filter { $0.unread }.count == inbox.messages.count)
        #expect(mock.recorded.count == 4)
        #expect(mock.recorded[0].0.url == GmailAttempt.token)
        let list = try #require(mock.recorded[1].0.url)
        let p = parameters(list)
        #expect(p["maxResults"] == "10" && p["labelIds"] == "INBOX" && p["includeSpamTrash"] == "false")
        for (request, limit) in mock.recorded.dropFirst(2) {
            #expect(request.url?.host == "gmail.googleapis.com")
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access")
            #expect(request.url?.absoluteString.contains("format=metadata") == true)
            #expect(limit == 131_072)
        }
        await #expect(throws: GmailIssue.invalid) {
            try await reader.preview("unlisted", credential: c) { _ in Issue.record("Unexpected rotation") }
        }
        #expect(mock.recorded.count == 4)
    }

    @Test func selectedPlainTextNeverFollowsHTMLOrAttachmentAndStaysReadOnly() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock)
        try mock.enqueue(["messages": [["id":"msg_a"]]])
        try mock.enqueue(headers("msg_a"))
        _ = try await reader.inbox(c) { _ in }
        let plain = Data("Синтетическое письмо\nТолько текст".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let file = Data("attachment secret".utf8).base64EncodedString()
        let html = Data("<img src=\"https://example.org/track\">".utf8).base64EncodedString()
        try mock.enqueue(["id":"msg_a", "snippet":"Fixture snippet", "payload":[
            "mimeType":"multipart/mixed", "parts":[
                ["mimeType":"text/plain", "body":["data":plain]],
                ["mimeType":"text/html", "body":["data":html]],
                ["mimeType":"text/plain", "filename":"attached.txt", "body":["data":file]],
                ["mimeType":"text/plain", "body":["attachmentId":"not-fetched"]]
            ]
        ]])
        let preview = try await reader.preview("msg_a", credential: c) { _ in }
        #expect(preview.text == "Синтетическое письмо\nТолько текст")
        #expect(!preview.isExcerpt && !preview.truncated)
        #expect(!preview.text.contains("attachment"))
        #expect(mock.recorded.count == 4)
        #expect(mock.recorded.last?.0.url?.absoluteString.contains("format=full") == true)
        #expect(mock.recorded.last?.1 == 1_000_000)
        #expect(mock.recorded.dropFirst().allSatisfy { $0.0.httpMethod == "GET" })
        reader.reset()
        await #expect(throws: GmailIssue.invalid) { try await reader.preview("msg_a", credential: c) { _ in } }
    }

    @Test func HTMLOnlyReturnsSnippetAndLargeResponseRejected() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock)
        try mock.enqueue(["messages":[["id":"msg_a"]]])
        try mock.enqueue(headers("msg_a"))
        _ = try await reader.inbox(c) { _ in }
        try mock.enqueue(["id":"msg_a","snippet":"Краткий текст","payload":["mimeType":"text/html", "body":["data":"YWJj"]]])
        let item = try await reader.preview("msg_a", credential: c) { _ in }
        #expect(item.isExcerpt && item.text == "Краткий текст")
        mock.pending.append(.init(status: 200, body: Data(repeating: 0, count: 1_000_001)))
        await #expect(throws: GmailIssue.limit) { try await reader.preview("msg_a", credential: c) { _ in } }
    }

    @Test func HTMLOnlyReadsInertParagraphsWithoutExternalRequests() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock)
        try mock.enqueue(["messages":[["id":"msg_a"]]])
        try mock.enqueue(headers("msg_a"))
        _ = try await reader.inbox(c) { _ in }
        let html = """
        <html><head><style>.tracking{display:none}</style></head>
        <body><h2>План &amp; задачи</h2><p>Первый абзац.</p>
        <ul><li>Второй шаг</li><li>Третий шаг</li></ul>
        <script>trackingSecret</script><img src="https://example.org/pixel">
        <a href="https://example.org/tracking" onclick="trackingSecret">Открыть</a>
        </body></html>
        """
        try mock.enqueue(["id":"msg_a","snippet":"Краткий текст","payload":["mimeType":"text/html","body":["data":Data(html.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")]]])
        let item = try await reader.preview("msg_a", credential: c) { _ in }
        #expect(!item.isExcerpt && item.text.contains("План & задачи"))
        #expect(item.text.contains("Первый абзац.") && item.text.contains("• Второй шаг") && item.text.contains("• Третий шаг"))
        #expect(item.text.contains("Открыть") && !item.text.contains("tracking") && !item.text.contains("https://"))
        #expect(mock.recorded.count == 4 && mock.recorded.dropFirst().allSatisfy { $0.0.httpMethod == "GET" })
        #expect(GmailDisplay.htmlText("<p>Незакрытый<script>private") == nil)
        #expect(GmailDisplay.htmlText("<p>&lt;test&gt; &#x1F600; &amp;") == "<test> 😀 &")
    }

    @Test func displayShortensHeadersWithoutChangingStoredValues() throws {
        let address = ["team", "example.test"].joined(separator: "@")
        #expect(GmailDisplay.senderName("Команда <" + address + ">") == "Команда")
        #expect(GmailDisplay.senderName("<" + address + ">") == address)
        #expect(GmailDisplay.senderName(address) == address)
        let zone = try #require(TimeZone(secondsFromGMT: 3 * 3600))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2026-12-26T14:00:00Z"))
        #expect(GmailDisplay.shortDate("Sat, 26 Dec 2026 10:00:00 +0000", now: now, zone: zone) == "13:00")
        #expect(GmailDisplay.shortDate("unknown", now: now, zone: zone) == "unknown")
    }

    @Test func refreshRotationBeforeReadAndNoRetryOnDenied() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock, refresh: "rotated-fixture")
        try mock.enqueue(["error":"denied"], status: 403)
        var current: GmailCredential?
        await #expect(throws: GmailIssue.denied) { try await reader.inbox(c) { current = $0 } }
        #expect(current?.refreshToken == "rotated-fixture")
        #expect(mock.recorded.count == 2)
        await #expect(throws: GmailIssue.invalid) {
            try await reader.preview("msg_a", credential: c) { _ in }
        }
        #expect(mock.recorded.count == 2)
    }

    @Test func refusesDuplicateOrOversizedInboxIDsWithoutFetchingMessages() async throws {
        let mock = GmailMock(), reader = GmailReader(http: mock), c = try credential()
        try token(mock)
        try mock.enqueue(["messages": [["id":"msg"],["id":"msg"]]])
        await #expect(throws: GmailIssue.invalid) { try await reader.inbox(c) { _ in } }
        #expect(mock.recorded.count == 2)
        try mock.enqueue(["messages": [["id":"../../other"]]])
        await #expect(throws: GmailIssue.invalid) { try await reader.inbox(c) { _ in } }
        #expect(mock.recorded.count == 3)
        try mock.enqueue(["messages": (0..<11).map { ["id":"msg\($0)"] }])
        await #expect(throws: GmailIssue.invalid) { try await reader.inbox(c) { _ in } }
        #expect(mock.recorded.count == 4)
    }
}
