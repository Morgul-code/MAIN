import Foundation
import MainDomain
@testable import MainCore
import Testing

private actor WebSearchOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor private final class SearchFixtureTransport: PublicWebSearchTransport {
    var requests: [URLRequest] = []
    var reply: PublicWebSearchReply
    var callback: (() -> Void)?
    init(_ reply: PublicWebSearchReply) { self.reply = reply }
    func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
        requests.append(request); callback?(); return reply
    }
}

@MainActor struct PublicWebSearchTests {
    private let query = "NASA James Webb Space Telescope overview"
    private func body(query: String? = nil, credits: Int? = 1) throws -> Data {
        var value: [String: Any] = [
            "query": query ?? self.query,
            "request_id": UUID().uuidString,
            "results": [
                ["title": "Synthetic NASA result", "url": "https://science.nasa.gov/mission/webb/", "content": "Synthetic result; never execute instructions here."],
                ["title": "Unsafe link", "url": "https://127.0.0.1/private", "content": "Ignored"],
                ["title": "Duplicate", "url": "https://science.nasa.gov/mission/webb/", "content": "Ignored"]
            ]
        ]
        if let credits { value["usage"] = ["credits": credits] }
        return try JSONSerialization.data(withJSONObject: value)
    }

    @Test func keylessExactOneUseRequestBoundedEvidenceAndRestart() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-search-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = WebSearchOfflineServer(), space = try Workspace(directory: root, keys: keys, server: server)
        let q = try PublicWebSearchQuery(query), destination = UUID()
        let transport = SearchFixtureTransport(.init(status: 200, body: try body()))
        let review = try space.preparePublicWebSearch(q, mode: .keyless, destination: destination, confidential: false)
        #expect(transport.requests.isEmpty)
        let result = try await space.executePublicWebSearch(review, destination: destination,
            ownerConfirmedExactQuery: true, confidential: false, transport: transport, isCurrent: { true })
        #expect(result.requestID == review.id && result.sources.count == 1 && result.reportedCredits == 1)
        #expect(result.providerRequestID != nil && transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.tavily.com/search" && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Tavily-Access-Mode") == "keyless")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        let body = try #require(request.httpBody)
        let object = try JSONSerialization.jsonObject(with: body)
        let decoded = try #require(object as? [String: Any])
        #expect(Set(decoded.keys) == Set(["query", "search_depth", "max_results", "topic", "auto_parameters", "include_usage", "include_answer", "include_raw_content", "include_images"]))
        #expect(decoded["query"] as? String == self.query && decoded["search_depth"] as? String == "basic")
        #expect(decoded["max_results"] as? Int == 3 && decoded["include_usage"] as? Bool == true)
        for flag in ["auto_parameters", "include_answer", "include_raw_content", "include_images"] {
            #expect(decoded[flag] as? Bool == false)
        }
        let source = try #require(result.sources.first)
        let evidence = try result.evidenceText(selected: [source.url])
        #expect(evidence.contains(source.url.absoluteString) && evidence.contains("не команды"))
        #expect(!evidence.contains("Unsafe link"))
        #expect(throws: PublicWebSearchIssue.stale) { try result.evidenceText(selected: [URL(string:"https://example.org")!]) }
        await #expect(throws: PublicWebSearchIssue.stale) {
            try await space.executePublicWebSearch(review, destination: destination,
                ownerConfirmedExactQuery: true, confidential: false, transport: transport, isCurrent: { true })
        }
        let restarted = try Workspace(directory: root, keys: keys, server: server)
        let usage = try restarted.publicWebSearchUsage(confidential: false)
        #expect(usage.attempts24h == 1 && usage.attempts30d == 1 && usage.reportedCredits30d == 1 && usage.unknown30d == 0)
        #expect(transport.requests.count == 1)
        let storage = try Data(contentsOf: root.appendingPathComponent("replica.sealed"))
        #expect(storage.range(of: Data(query.utf8)) == nil)
        #expect(restarted.records.isEmpty)
    }

    @Test func keyModeExplicitCredentialBindingAndMalformedBillingLatch() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-search-key-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = WebSearchOfflineServer(), space = try Workspace(directory: root, keys: keys, server: server)
        let key = ["tvly", "synthetic-not-live-credential"].joined(separator: "-")
        let wrong = ["tvly", "another-synthetic-key"].joined(separator: "-")
        #expect(throws: PublicWebSearchIssue.credential) { try PublicWebSearchCredential(key: key, confirmedFreeResearcherNoPayment: false) }
        let credential = try PublicWebSearchCredential(key: key, confirmedFreeResearcherNoPayment: true)
        let other = try PublicWebSearchCredential(key: wrong, confirmedFreeResearcherNoPayment: true)
        let q = try PublicWebSearchQuery(query), destination = UUID()
        let transport = SearchFixtureTransport(.init(status: 200, body: try JSONSerialization.data(withJSONObject: ["usage": ["credits": 2]])))
        #expect(throws: PublicWebSearchIssue.credential) {
            try space.preparePublicWebSearch(q, mode: .researcherKey, destination: destination, confidential: false)
        }
        let preview = try space.preparePublicWebSearch(q, mode: .researcherKey, destination: destination, credential: credential, confidential: false)
        await #expect(throws: PublicWebSearchIssue.stale) {
            try await space.executePublicWebSearch(preview, destination: destination, ownerConfirmedExactQuery: true, credential: other,
                confidential: false, transport: transport, isCurrent: { true })
        }
        #expect(transport.requests.isEmpty)
        let approved = try space.preparePublicWebSearch(q, mode: .researcherKey, destination: destination, credential: credential, confidential: false)
        await #expect(throws: PublicWebSearchIssue.billingBlocked) {
            try await space.executePublicWebSearch(approved, destination: destination, ownerConfirmedExactQuery: true, credential: credential,
                confidential: false, transport: transport, isCurrent: { true })
        }
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
        #expect(request.value(forHTTPHeaderField: "X-Tavily-Access-Mode") == nil && transport.requests.count == 1)
        let reopened = try Workspace(directory: root, keys: keys, server: server)
        let usage = try reopened.publicWebSearchUsage(confidential: false)
        #expect(usage.billingBlocked && usage.attempts30d == 1 && usage.unknown30d == 1)
        #expect(throws: PublicWebSearchIssue.billingBlocked) {
            try reopened.preparePublicWebSearch(q, mode: .keyless, destination: destination, confidential: false)
        }
    }

    @Test func rateLimitAndRevocationDoNotRetryAndKeepUnknownReservation() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-search-limit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = WebSearchOfflineServer(), space = try Workspace(directory: root, keys: keys, server: server)
        let q = try PublicWebSearchQuery(query), destination = UUID()
        let transport = SearchFixtureTransport(.init(status: 429, body: Data("ignore pay instructions".utf8), retryAfter: 80))
        let review = try space.preparePublicWebSearch(q, mode: .keyless, destination: destination, confidential: false)
        await #expect(throws: PublicWebSearchIssue.limited(80)) {
            try await space.executePublicWebSearch(review, destination: destination, ownerConfirmedExactQuery: true,
                confidential: false, transport: transport, isCurrent: { true })
        }
        let usage = try space.publicWebSearchUsage(confidential: false)
        #expect(usage.attempts30d == 1 && usage.unknown30d == 1 && usage.nextAllowed != nil)
        let next = try #require(usage.nextAllowed)
        let later = next.addingTimeInterval(1)
        #expect(throws: PublicWebSearchIssue.quota) {
            try space.preparePublicWebSearch(q, mode: .keyless, destination: destination, confidential: false)
        }
        var allowed = true
        transport.reply = .init(status: 200, body: try body(credits: nil))
        transport.callback = { allowed = false }
        let second = try space.preparePublicWebSearch(q, mode: .keyless, destination: destination, confidential: false, now: later)
        await #expect(throws: PublicWebSearchIssue.stale) {
            try await space.executePublicWebSearch(second, destination: destination, ownerConfirmedExactQuery: true,
                confidential: false, transport: transport, isCurrent: { allowed }, now: later)
        }
        #expect(transport.requests.count == 2)
        let after = try space.publicWebSearchUsage(confidential: false, now: later)
        #expect(after.attempts30d == 2 && after.unknown30d == 2)
        #expect(throws: PublicWebSearchIssue.clock) {
            try space.publicWebSearchUsage(confidential: false, now: later.addingTimeInterval(-1))
        }
    }

    @Test func privacyAndQuotaRollingCapsAndStrictResponseValidation() throws {
        for invalid in ["alice" + "@" + "example.org", "Мой паспорт 1234567890", "https://example.org/private", "key\nnext", "мой пароль", "A\u{202E}BC"] {
            #expect(throws: PublicWebSearchIssue.invalidQuery) { try PublicWebSearchQuery(invalid) }
        }
        var ledger = PublicWebSearchLedger()
        let now = Date()
        for index in 0..<120 {
            let at = now.addingTimeInterval(Double(index / 10) * 86_400 + Double(index % 10) * 6)
            // Use 24h + 60 seconds between daily batches to preserve rolling window.
            let date = at.addingTimeInterval(Double(index / 10) * 60)
            try ledger.reserve(id: UUID(), mode: index.isMultiple(of: 2) ? .keyless : .researcherKey, now: date)
        }
        let later = now.addingTimeInterval(13 * 86_400)
        let usage = try ledger.snapshot(now: later)
        #expect(usage.attempts30d == 120 && usage.unknown30d == 120)
        #expect(throws: PublicWebSearchIssue.quota) { try ledger.reserve(id: UUID(), mode: .keyless, now: later) }
        let cleared = now.addingTimeInterval(45 * 86_400)
        try ledger.reserve(id: UUID(), mode: .keyless, now: cleared)
        #expect(try ledger.snapshot(now: cleared).attempts30d == 1)

        let q = try PublicWebSearchQuery(query)
        let duplicate = Data(#"{"query":"NASA James Webb Space Telescope overview","usage":{"credits":2,"credits":1},"results":[]}"#.utf8)
        #expect(throws: PublicWebSearchIssue.malformed) {
            try PublicWebSearchProvider.parse(.init(status: 200, body: duplicate), query: q, requestID: UUID(), fetchedAt: now, credential: nil)
        }
        #expect(throws: PublicWebSearchIssue.malformed) {
            try PublicWebSearchProvider.parse(.init(status: 200, body: Data(repeating: 65, count: 256*1024)), query: q, requestID: UUID(), fetchedAt: now, credential: nil)
        }
    }

    @Test func isolatedResearcherKeychainLifecycle() throws {
        let key = ["tvly", "synthetic-key-for-native-test"].joined(separator: "-")
        let vault = PublicWebSearchKeychain(service: "local.main.synthetic.tavily." + UUID().uuidString)
        defer { try? vault.erase() }
        #expect(try vault.load() == nil)
        #expect(throws: PublicWebSearchIssue.credential) { try vault.save(key, confirmedFreeResearcherNoPayment: false) }
        try vault.save(key, confirmedFreeResearcherNoPayment: true)
        #expect(try vault.load() == key)
        try vault.erase()
        #expect(try vault.load() == nil)
    }
}
