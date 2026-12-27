import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class OpenRouterMock: Transport {
    var replies: [Reply] = []
    var streamLines: [String] = []
    var requests: [URLRequest] = []
    var failure: Failure?
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        if let failure { throw failure }
        guard !replies.isEmpty else { throw Failure.offline }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        if let failure { throw failure }
        for line in streamLines { if try read(line) { return } }
        throw Failure.interrupted
    }
    func enqueue(_ object: Any, status: Int = 200) throws {
        replies.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: object)))
    }
}

@MainActor private final class OpenRouterBudgetFixture: ModelBudgetAuthority {
    var state = ModelBudgetState()
    var refuseStorage = false
    var reserveCount = 0
    var lastEstimate: ModelUsageEstimate?
    var settleCount = 0
    func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                          contour: IntelligenceContour) throws -> ModelBudgetTicket {
        if refuseStorage { throw Failure.storage }
        reserveCount += 1
        lastEstimate = estimate
        return try state.reserve(estimate: estimate, module: module, contour: contour)
    }
    func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                         unexpectedBilling: Bool) throws {
        settleCount += 1
        try state.finish(ticket: ticket, usage: usage, unexpectedBilling: unexpectedBilling)
    }
}

@MainActor struct OpenRouterProviderTests {
    private let key = "fixture-test-key-not-real"
    private let chosen = "lab/model:free"
    private func entry(_ id: String, prices: [String: Any] = ["prompt": "0", "completion": "0"],
                       tools: Bool = true, context: Int = 32768) -> [String: Any] {
        ["id": id, "name": id, "pricing": prices, "context_length": context,
         "supported_parameters": tools ? ["tools", "tool_choice"] : []]
    }
    private func prepare(_ models: [[String: Any]]? = nil) async throws -> (OpenRouterProvider, OpenRouterMock) {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        provider.bindBudget(to: OpenRouterBudgetFixture())
        try provider.configure(key: key)
        try mock.enqueue(["data": ["label": "synthetic"]])
        try mock.enqueue(["data": models ?? [entry("openrouter/free"), entry(chosen)]])
        try await provider.refreshCatalog()
        return (provider, mock)
    }
    private func frame(_ object: Any) throws -> String {
        "data: " + String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    private func stream(_ mock: OpenRouterMock, text: String = "synthetic answer", model: String? = nil) throws {
        mock.streamLines = [
            ": OPENROUTER PROCESSING", "",
            try frame(["model": model ?? chosen, "choices": [["index": 0, "delta": ["content": text]]]]),
            try frame(["model": model ?? chosen, "choices": [["index": 0, "finish_reason": "stop", "delta": [:]]]]),
            try frame(["choices": [], "usage": ["prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6, "cost": 0]]),
            "data: [DONE]"
        ]
    }
    @Test func runtimePersonaUsesGregorianLocalDayAndOffsetWithoutLocation() throws {
        let instant = Date(timeIntervalSince1970: 0)
        let east = try #require(TimeZone(secondsFromGMT: 5 * 3600 + 30 * 60))
        let west = try #require(TimeZone(secondsFromGMT: -3 * 3600 - 30 * 60))
        let india = Persona.runtimeInstructions(at: instant, zone: east)
        let negative = Persona.runtimeInstructions(at: instant, zone: west)
        #expect(india.contains("1970-01-01, UTC+05:30"))
        #expect(negative.contains("1969-12-31, UTC-03:30"))
        #expect(!india.contains(east.identifier) && !negative.contains(west.identifier))
        #expect(india.contains("не источник свежих мировых фактов"))
        #expect(india.contains("не означает, что он доступен этому запросу"))
        #expect(india.contains("не является мировым рейтингом"))
        #expect(india.contains("без локальной квитанции"))
        let named = try #require(TimeZone(identifier: "America/New_York"))
        let summer = Persona.runtimeInstructions(at: Date(timeIntervalSince1970: 1_719_792_000), zone: named)
        #expect(summer.contains("UTC-04:00") && !summer.contains(named.identifier))
    }

    @Test func savedModelSelectionRestoresWithoutNetworkAndRequiresFreshCatalog() async throws {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        let proof = Data(repeating: 8, count: 32), scope = UUID()
        let stored = OpenRouterModelPreference(modelID: chosen, proof: proof)
        try provider.configure(key: key)
        #expect(throws: Failure.identity) {
            try provider.attachSavedPreference(key: "another-fixture-key", proof: proof, scope: scope, stored: stored)
        }
        try provider.attachSavedPreference(key: key, proof: proof, scope: scope, stored: stored)
        #expect(provider.selectedModelID == chosen && provider.savedPreferenceScope == scope)
        #expect(!provider.capabilities.ready && mock.requests.isEmpty)
        try mock.enqueue(["data": [:]])
        try mock.enqueue(["data": [entry("openrouter/free")]])
        try await provider.refreshCatalog()
        #expect(provider.selectedModelID == chosen && provider.selectedModelUnavailable && !provider.capabilities.ready)
        #expect(mock.requests.count == 2 && provider.usage.requests == 0)
        try provider.choose("openrouter/free")
        #expect(provider.capabilities.ready)
        try provider.configure(key: "another-fixture-key")
        #expect(provider.needsExplicitModelSelection && provider.savedPreferenceProof == nil && !provider.capabilities.ready)
        try provider.attachSavedPreference(key: "another-fixture-key", proof: Data(repeating: 9, count: 32), scope: UUID(), stored: stored)
        try mock.enqueue(["data": [:]])
        try mock.enqueue(["data": [entry("openrouter/free"),entry(chosen)]])
        try await provider.refreshCatalog()
        #expect(provider.needsExplicitModelSelection && !provider.capabilities.ready && provider.selectedModelID.isEmpty)
        #expect(mock.requests.count == 4 && provider.usage.requests == 0)
        try provider.choose(chosen)
        #expect(provider.capabilities.ready && !provider.needsExplicitModelSelection)
        provider.clear()
        #expect(provider.savedPreferenceScope == nil && provider.savedPreferenceProof == nil && !provider.hasKey)
    }

    @Test func keyQuotaUsesOnlyTypedProviderSnapshotWithoutInferenceOrBudget() async throws {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        let budget = OpenRouterBudgetFixture()
        provider.bindBudget(to: budget)
        try provider.configure(key: key)
        #expect(provider.keyQuota == nil && mock.requests.isEmpty)
        try mock.enqueue(["data": [
            "label": key, "organization_id": "unretained", "workspace_id": "unretained",
            "limit": 4.5, "limit_remaining": 2.25, "limit_reset": "weekly",
            "usage": 6.0, "usage_daily": 0.125, "usage_weekly": 2.25, "usage_monthly": 3.5,
            "is_free_tier": true,
            "free_model_daily_requests": ["used": 19, "limit": 17, "remaining": 0],
            "effective_budget": ["scope": key, "budget_id": key, "limit_usd": 3.0,
                                 "spend_usd": 3.25, "remaining_usd": -0.25, "reset_interval": "daily",
                                 "resets_at": "2026-12-28T00:00:00.000Z"]
        ]])
        try mock.enqueue(["data": [entry("openrouter/free"), entry(chosen)]])
        try await provider.refreshCatalog()
        let quota = try #require(provider.keyQuota)
        #expect(quota.limitUSD == Decimal(string: "4.5") && quota.remainingUSD == Decimal(string: "2.25"))
        #expect(quota.limitReset == .weekly && quota.unlimitedKey == false && quota.isFreeTier == true)
        #expect(quota.usageDailyUSD == Decimal(string: "0.125") && quota.usageUSD == Decimal(6))
        #expect(quota.dailyRequests == .init(used: 19, limit: 17, remaining: 0))
        #expect(quota.effectiveBudget?.remainingUSD == Decimal(string: "-0.25"))
        #expect(quota.effectiveBudget?.reset == .daily && quota.effectiveBudget?.resetsAt != nil)
        #expect(!String(describing: quota).contains(key) && !String(describing: quota).contains("unretained"))
        #expect(provider.metadataPhase == .models && provider.metadataHTTPStatus == 200)
        #expect(provider.usage.requests == 0 && budget.reserveCount == 0 && budget.settleCount == 0)
        #expect(mock.requests.map(\.httpMethod) == ["GET","GET"] && mock.requests.allSatisfy { $0.httpBody == nil })
        #expect(!provider.quotaSnapshotOutdated)
        try provider.configure(key: "another-fixture-key")
        #expect(provider.keyQuota == nil && provider.metadataPhase == nil && provider.metadataHTTPStatus == nil)
    }

    @Test func malformedQuotaFieldsRemainUnknownAndCatalogFailureIsSafe() async throws {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        try provider.configure(key: key)
        try mock.enqueue(["data": [
            "limit": NSNull(), "limit_remaining": key, "limit_reset": key,
            "is_free_tier": 1, "usage": true, "usage_daily": -4,
            "usage_weekly": "3.2", "free_model_daily_requests": ["used": 0.5, "limit": true, "remaining": 100]
        ]])
        try mock.enqueue(["error": ["message": key]], status: 503)
        await #expect(throws: Failure.provider) { try await provider.refreshCatalog() }
        let quota = try #require(provider.keyQuota)
        #expect(quota.unlimitedKey == true && quota.remainingUSD == nil && quota.limitReset == nil)
        #expect(quota.usageUSD == nil && quota.usageDailyUSD == nil && quota.usageWeeklyUSD == nil &&
            quota.isFreeTier == nil && quota.dailyRequests == nil)
        #expect(!provider.capabilities.ready && provider.models.isEmpty)
        #expect(provider.metadataPhase == .models && provider.metadataHTTPStatus == 503)
        #expect(provider.lastIssue?.contains("HTTP 503") == true && provider.lastIssue?.contains(key) == false)
        try mock.enqueue(["error": ["message": key]], status: 401)
        await #expect(throws: Failure.expired) { try await provider.refreshCatalog() }
        #expect(provider.keyQuota == nil && provider.metadataPhase == .key && provider.metadataHTTPStatus == 401)
        #expect(provider.lastIssue?.contains(key) == false)
        provider.clear()
        #expect(provider.lastIssue == nil && provider.metadataPhase == nil && provider.metadataHTTPStatus == nil)
    }

    @Test func expiredCatalogDisablesSendWithoutPollingAndRefreshPreservesSelection() async throws {
        var time = Date(timeIntervalSince1970: 1_798_000_000)
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock, clock: { time })
        let budget = OpenRouterBudgetFixture()
        provider.bindBudget(to: budget)
        try provider.configure(key: key)
        try mock.enqueue(["data": [:]])
        try mock.enqueue(["data": [entry("openrouter/free"), entry(chosen)]])
        try await provider.refreshCatalog()
        try provider.choose(chosen)
        #expect(provider.capabilities.ready && provider.catalogCheckedAt == time)
        time += 901
        #expect(provider.catalogNeedsRefresh && provider.quotaSnapshotOutdated && !provider.capabilities.ready)
        await #expect(throws: Failure.provider) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        #expect(mock.requests.count == 2 && budget.reserveCount == 0)
        try mock.enqueue(["data": [:]])
        // Same model ID is now paid; never switch to router automatically.
        try mock.enqueue(["data": [entry("openrouter/free"), entry(chosen, prices: ["prompt": "1", "completion": "0"])]])
        try await provider.refreshCatalog()
        #expect(provider.connected && provider.selectedModelUnavailable && !provider.capabilities.ready)
        #expect(provider.selectedModelID == chosen && provider.models.map(\.id) == ["openrouter/free"])
        #expect(mock.requests.count == 4 && budget.reserveCount == 0)
        try provider.choose("openrouter/free")
        #expect(provider.capabilities.ready && !provider.selectedModelUnavailable)
        #expect(mock.requests.count == 4 && budget.reserveCount == 0)
    }

    @Test func keyAndCatalogOnlyFree() async throws {
        let mock = OpenRouterMock(), fresh = OpenRouterProvider(http: mock)
        #expect(!fresh.hasKey && !fresh.capabilities.ready)
        for invalid in ["short", key + " ", key + "\n", key + "\""] {
            #expect(throws: Failure.input) { try fresh.configure(key: invalid) }
        }
        #expect(mock.requests.isEmpty)
        let (provider, http) = try await prepare([
            entry("openrouter/free"), entry(chosen),
            entry("lab/paid:free", prices: ["prompt": "0", "completion": "0.001"]),
            entry("lab/dynamic:free", prices: ["prompt": "-1", "completion": "0"]),
            entry("lab/unmarked"),
            entry("lab/badfee:free", prices: ["prompt": "0", "completion": "0", "request": "0.01"]),
            entry("lab/unknown:free", prices: ["prompt": "0"]),
            entry("lab/bad:free", prices: ["prompt": 0, "completion": "0"]),
            entry("lab/ambiguous:free"), entry("lab/ambiguous:free"),
            entry("lab/plain:free", tools: false)
        ])
        #expect(provider.models.map(\.id) == ["openrouter/free", chosen, "lab/plain:free"])
        #expect(provider.models.last?.supportsTools == false)
        #expect(provider.connected && provider.capabilities.ready)
        #expect(http.requests.map { $0.url?.path } == ["/api/v1/key", "/api/v1/models"])
        #expect(http.requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer " + key })
        #expect(throws: Failure.unsupported) { try provider.choose("lab/paid:free") }
        try provider.choose(chosen)
        #expect(provider.capabilities.model == chosen && provider.usage.requests == 0)
        provider.clear()
        #expect(!provider.hasKey && !provider.connected && provider.models.isEmpty)
    }

    @Test func streamUsesExactModelPriceGuardAndUsage() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        try stream(mock)
        var result = ""
        try await provider.stream([Turn(role: .user, content: "fixture")]) { result += $0 }
        #expect(result == "synthetic answer")
        #expect(provider.usage.requests == 1 && provider.usage.completed == 1 && provider.usage.failed == 0)
        #expect(provider.usage.totalTokens == 6 && provider.usage.unknownUsageRequests == 0)
        let request = try #require(mock.requests.last)
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
        let body = try #require(request.httpBody)
        #expect(!String(decoding: body, as: UTF8.self).contains(key))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == chosen && json["stream"] as? Bool == true)
        #expect(json["models"] == nil && json["tools"] == nil && json["plugins"] == nil)
        let routing = try #require(json["provider"] as? [String: Any])
        let price = try #require(routing["max_price"] as? [String: Int])
        #expect(price == ["prompt":0, "completion":0, "request":0])
        #expect(routing["allow_fallbacks"] as? Bool == false && routing["data_collection"] as? String == "deny")
        // Free router may return the selected component or its base ID.
        try provider.choose("openrouter/free")
        try stream(mock, model: "lab/model")
        try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        #expect(provider.usage.requests == 2 && provider.usage.totalTokens == 12)
    }

    @Test func upstreamRateLimitUsesOnlyTypedMetadataAndFreeFallbackIsOptIn() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let raw = Data(#"{"error":{"code":429,"metadata":{"limit_source":"upstream_provider_shared_pool","provider_name":"do-not-display","retry_after_seconds":5,"raw":"secret raw"}}}"#.utf8)
        let rate = try #require(OpenRouterRateLimit.parse(raw, http429: false))
        #expect(rate.origin == .upstream && rate.retryAfterSeconds == 5)
        #expect(!rate.explanation.contains("do-not-display") && !rate.explanation.contains("secret raw"))
        mock.streamLines = ["data: " + String(decoding: raw, as: UTF8.self)]
        let before = mock.requests.count
        await #expect(throws: Failure.quota) { try await provider.stream([Turn(role: .user, content: "synthetic chat")]) { _ in } }
        #expect(mock.requests.count == before + 1 && provider.lastIssue?.contains("Бесплатный пул поставщика перегружен") == true)
        #expect(provider.lastIssue?.contains("5 с") == true && provider.allowFreeProviderFallbacks == false)
        try provider.setFreeProviderFallbacks(true)
        try stream(mock)
        try await provider.stream([Turn(role: .user, content: "synthetic chat")]) { _ in }
        let request = try #require(mock.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let routing = try #require(json["provider"] as? [String: Any])
        #expect(routing["max_price"] as? [String: Int] == ["prompt":0,"completion":0,"request":0])
        #expect(routing["allow_fallbacks"] as? Bool == true && routing["data_collection"] as? String == "deny")
        #expect(json["model"] as? String == chosen && json["models"] == nil && mock.requests.count == before + 2)
        try provider.choose("openrouter/free")
        try stream(mock, model: chosen)
        try await provider.stream([Turn(role: .user, content: "synthetic chat")]) { _ in }
        let routerBody = try #require(mock.requests.last?.httpBody)
        let routerJSON = try #require(JSONSerialization.jsonObject(with: routerBody) as? [String: Any])
        #expect((routerJSON["provider"] as? [String: Any])?["allow_fallbacks"] as? Bool == false)
        provider.clear()
        #expect(!provider.allowFreeProviderFallbacks)
        let malformed = Data(#"{"error":{"code":429,"metadata":{"retry_after_seconds":true,"limit_source":"secret arbitrary"}}}"#.utf8)
        #expect(OpenRouterRateLimit.parse(malformed, http429: true)?.origin == .unknown)
        #expect(OpenRouterRateLimit.parse(malformed, http429: true)?.retryAfterSeconds == nil)
    }

    @Test func toolOnlyAndNonTextCatalogRowsCannotSpendChatQuota() async throws {
        let known = "scaledown/toolcall:free", described = "lab/typed-tool:free", nonText = "lab/image:free"
        var explicit = entry(described)
        explicit["description"] = "Constrained model: it never generates text or content; it only returns the tool call."
        var image = entry(nonText, tools: false)
        image["architecture"] = ["output_modalities": ["image"]]
        let (provider, mock) = try await prepare([entry("openrouter/free"), entry(chosen), entry(known), explicit, image])
        #expect(provider.models.first(where: { $0.id == chosen })?.supportsChat == true)
        #expect(provider.models.first(where: { $0.id == known })?.supportsTools == true)
        let count = mock.requests.count
        for id in [known, described, nonText] {
            try provider.choose(id)
            #expect(provider.selectedModelSupportsChat == false)
            await #expect(throws: Failure.unsupported) { try await provider.stream([Turn(role: .user, content: "synthetic chat")]) { _ in } }
            #expect(mock.requests.count == count && provider.usage.requests == 0)
            #expect(provider.lastIssue?.contains("не поддерживает обычный текстовый чат") == true)
        }
        try provider.choose(chosen)
        try stream(mock)
        try await provider.stream([Turn(role: .user, content: "synthetic chat")]) { _ in }
        #expect(mock.requests.count == count + 1 && provider.usage.requests == 1)
    }

    @Test func streamingFailsClosedWithoutRetryOrKeyEcho() async throws {
        let (provider, mock) = try await prepare()
        let msg = [Turn(role: .user, content: "test")]
        try provider.choose(chosen)
        for issue in [Failure.quota, .offline, .restricted, .provider] {
            mock.failure = issue
            let count = mock.requests.count
            await #expect(throws: issue) { try await provider.stream(msg) { _ in } }
            #expect(mock.requests.count == count + 1)
            if issue == .quota {
                #expect(provider.lastIssue?.contains("429") == true)
                #expect(provider.lastIssue?.contains("временный лимит модели/провайдера") == true)
                #expect(provider.lastIssue?.contains("лимит исчерпан") == false)
                #expect(!issue.message.contains("ChatGPT"))
            }
        }
        mock.failure = nil
        try stream(mock); mock.streamLines.removeLast()
        await #expect(throws: Failure.interrupted) { try await provider.stream(msg) { _ in } }
        try stream(mock, model: "lab/paid")
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { _ in } }
        mock.streamLines = [
            try frame(["model": chosen, "choices": [["index": 0, "delta": ["content": String(key.prefix(12))]]]]),
            try frame(["model": chosen, "choices": [["index": 0, "delta": ["content": String(key.dropFirst(12))]]]])
        ]
        var leaked = ""
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { leaked += $0 } }
        #expect(leaked.isEmpty)
        mock.streamLines = [try frame(["error": ["message": key]])]
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { _ in } }
        #expect(provider.lastIssue?.contains(key) == false && provider.usage.failed == 8)
        let count = mock.requests.count
        await #expect(throws: Failure.input) { try await provider.stream([Turn(role: .user, content: key)]) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func invalidCatalogAndUnknownMeterRemainExplicit() async throws {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        try provider.configure(key: key)
        try mock.enqueue(["error": ["message": key]], status: 401)
        await #expect(throws: Failure.expired) { try await provider.refreshCatalog() }
        #expect(!provider.connected && !provider.capabilities.ready && mock.requests.count == 1)
        try mock.enqueue(["data": ["label": "fixture"]])
        try mock.enqueue(["data": [entry("lab/paid:free", prices: ["prompt": "1", "completion": "0"])]])
        await #expect(throws: Failure.unsupported) { try await provider.refreshCatalog() }
        #expect(!provider.connected && provider.models.isEmpty)
        let (ready, http) = try await prepare()
        try ready.choose(chosen)
        try stream(http)
        http.streamLines.remove(at: http.streamLines.count - 2)
        try await ready.stream([Turn(role: .user, content: "fixture")]) { _ in }
        #expect(ready.usage.completed == 1 && ready.usage.unknownUsageRequests == 1 && ready.usage.totalTokens == 0)
    }

    @Test func tokenOnlyUsageAndExplicitZeroCostAreDistinctInSessionDiagnostics() async throws {
        let (provider, mock) = try await prepare()
        let input = [Turn(role: .user, content: "synthetic")]
        try stream(mock)
        // Complete token metering with no cost is not proof of reported zero.
        mock.streamLines[mock.streamLines.count - 2] = try frame(["choices": [],
            "usage": ["prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6]])
        try await provider.stream(input) { _ in }
        #expect(provider.usage.totalTokens == 6 && provider.usage.unknownUsageRequests == 0)
        #expect(provider.usage.knownCostRequests == 0 && provider.usage.unknownCostRequests == 1)
        try stream(mock)
        try await provider.stream(input) { _ in }
        #expect(provider.usage.knownCostRequests == 1 && provider.usage.unknownCostRequests == 1)
        #expect(provider.usage.reportedCostUSD == 0 && provider.usage.totalTokens == 12)
        mock.failure = .offline
        await #expect(throws: Failure.offline) { try await provider.stream(input) { _ in } }
        #expect(provider.usage.knownCostRequests == 1 && provider.usage.unknownCostRequests == 2)
        #expect(provider.usage.unknownUsageRequests == 1 && provider.usage.requests == 3)
    }

    @Test func reportedNonzeroCostStopsFutureDispatch() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        mock.streamLines = [try frame(["model": chosen, "choices": [],
            "usage": ["prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3, "cost": 0.0002]])]
        await #expect(throws: Failure.budget) { try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in } }
        #expect(!provider.connected && !provider.capabilities.ready)
        #expect(provider.usage.reportedCostUSD > 0 && provider.usage.failed == 1)
        let count = mock.requests.count
        await #expect(throws: Failure.provider) { try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func malformedAndErrorFramesCannotHideExplicitPaidIncident() async throws {
        let envelopes: [[String: Any]] = [
            ["model": chosen, "choices": [], "usage": ["cost": 0.0002]],
            ["error": ["message": "synthetic failure"],
             "usage": ["prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3, "cost": 0.0002]]
        ]
        for envelope in envelopes {
            let (provider, mock) = try await prepare()
            let budget = OpenRouterBudgetFixture()
            provider.bindBudget(to: budget)
            try provider.choose(chosen)
            mock.streamLines = [try frame(envelope)]
            await #expect(throws: Failure.budget) {
                try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
            }
            #expect(budget.state.unexpectedCost && budget.settleCount == 1)
            #expect(!provider.connected && provider.usage.unknownUsageRequests == 1)
            // A successful explicit catalog refresh cannot clear the
            // persisted incident or permit a second generation.
            try mock.enqueue(["data": ["label": "synthetic"]])
            try mock.enqueue(["data": [entry(chosen)]])
            try await provider.refreshCatalog()
            let count = mock.requests.count
            let frozenBudget = budget.state
            await #expect(throws: Failure.budget) {
                try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
            }
            // The fixture counts attempted reservations, including denied ones.
            #expect(mock.requests.count == count && budget.reserveCount == 2)
            #expect(budget.settleCount == 1 && budget.state == frozenBudget)
        }
    }

    @Test func malformedUnknownAndZeroCostsAreNotInventedBillingEvidence() async throws {
        let costs: [Any] = [0, true, "0.0002", NSNull()]
        for raw in costs {
            let (provider, mock) = try await prepare()
            let budget = OpenRouterBudgetFixture()
            provider.bindBudget(to: budget)
            try provider.choose(chosen)
            mock.streamLines = [try frame(["model": chosen, "choices": [], "usage": ["cost": raw]])]
            await #expect(throws: Failure.provider) {
                try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
            }
            #expect(!budget.state.unexpectedCost && budget.settleCount == 1)
            #expect(provider.usage.unknownUsageRequests == 1)
        }
    }

    @Test func toolHTTPErrorWithExplicitCostLatchesWithoutInventingMeter() async throws {
        let (provider, mock) = try await prepare()
        let budget = OpenRouterBudgetFixture()
        provider.bindBudget(to: budget)
        try provider.choose(chosen)
        let definition = OpenRouterToolDefinition(name: "main_propose_action", description: "Propose only",
            parameters: ["type": "object", "properties": [
                "title": ["type": "string", "maxLength": 180] as [String: any Sendable]],
                "required": ["title"], "additionalProperties": false])
        try mock.enqueue(["error": ["message": "synthetic failure"], "usage": ["cost": 0.0002]], status: 503)
        await #expect(throws: Failure.budget) {
            _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
        }
        #expect(budget.state.unexpectedCost && budget.settleCount == 1)
        #expect(!provider.connected && provider.usage.unknownUsageRequests == 1)
    }

    @Test func toolProposalSingleNamedCallWithAuthorityAndStrictArguments() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let definition = OpenRouterToolDefinition(name: "main_propose_action", description: "Propose only",
            parameters: ["type": "object", "properties": [
                "tool": ["type": "string", "enum": ["create_task", "finish"]] as [String: any Sendable],
                "title": ["type": "string", "maxLength": 180] as [String: any Sendable]],
                "required": ["tool", "title"], "additionalProperties": false])
        let count = mock.requests.count
        await #expect(throws: Failure.denied) {
            _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { false })
        }
        #expect(mock.requests.count == count && provider.usage.requests == 0)
        func reply(_ arguments: String, name: String = "main_propose_action") throws {
            try mock.enqueue(["model": chosen, "choices": [["index": 0, "finish_reason": "tool_calls",
                "message": ["tool_calls": [["type": "function", "function": ["name": name, "arguments": arguments]]]]]]])
        }
        try reply(#"{"tool":"create_task","title":"fixture"}"#)
        let result = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
        #expect(AgentLoopContract.strictObject(result) == ["tool": "create_task", "title": "fixture"])
        let request = try #require(mock.requests.last)
        let bytes = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["stream"] as? Bool == false)
        #expect(json["parallel_tool_calls"] as? Bool == false && json["tools"] != nil)
        for malformed in [#"{"tool":"create_task","tool":"finish","title":"fixture"}"#,
                          #"{"tool":"delete_task","title":"fixture"}"#,
                          #"{"tool":"finish","title":"fixture","extra":"data"}"#] {
            try reply(malformed)
            await #expect(throws: Failure.input) {
                _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
            }
        }
        try reply(#"{"tool":"create_task","title":"fixture"}"#, name: "wrong_name")
        await #expect(throws: Failure.input) {
            _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
        }
        #expect(provider.usage.completed == 1 && provider.usage.failed == 4 && provider.usage.unknownUsageRequests == 5)
    }
    @Test func budgetDenialPreventsChatAndToolNetwork() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority, contour: .engineering, module: .engineering)
        let messages = [Turn(role: .user, content: "fixture")]
        let tool = OpenRouterToolDefinition(name: "main_action", description: "fixture",
            parameters: ["type": "object", "properties": ["title": ["type": "string"]],
                         "required": ["title"], "additionalProperties": false])
        let count = mock.requests.count
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        await #expect(throws: Failure.budget) {
            _ = try await provider.proposeTool(goal: "fixture", tool: tool,
                valid: { true }, authorizeDispatch: { true })
        }
        #expect(mock.requests.count == count && authority.settleCount == 0)
        provider.bindBudget(to: nil)
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        #expect(mock.requests.count == count)
        authority.refuseStorage = true
        provider.bindBudget(to: authority)
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func independentContoursAndSettlementOnFailure() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        let cap = ModelBudgetCap(requests: 1, tokens: 100_000, costMicros: 0)
        let enabled = ModelBudgetPolicy(cloudEnabled: true, limits: .init(daily: cap, monthly: cap))
        try authority.state.setPolicy(enabled, contour: .engineering)
        try authority.state.setPolicy(enabled, contour: .personal)
        provider.bindBudget(to: authority, contour: .engineering, module: .engineering)
        mock.failure = .offline
        await #expect(throws: Failure.offline) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        let count = mock.requests.count
        await #expect(throws: Failure.budget) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        #expect(mock.requests.count == count && authority.settleCount == 1)
        let engineering = authority.state.ledger.totals(contour: .engineering, at: Date())
        #expect(engineering.requests == 1 && engineering.unknownTokenRequests == 1 &&
            engineering.unknownCostRequests == 1 && engineering.pendingRequests == 0 &&
            engineering.chargedTokens > 2048)
        provider.bindBudget(to: authority)
        mock.failure = nil; try stream(mock)
        try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        let personal = authority.state.ledger.totals(contour: .personal, at: Date())
        #expect(personal.requests == 1 && personal.chargedTokens == 6 && personal.unknownCostRequests == 0)
        #expect(authority.settleCount == 2 && mock.requests.count == count + 1)
    }

    @Test func contextPlannerDropsOldestPairAndReservesExactFinalWireSize() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 11_000)])
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority)
        try stream(mock)
        let recentUser = String(repeating: "Новый ", count: 40)
        let recentAnswer = String(repeating: "Recent ", count: 45)
        let latest = "Последний вопрос: сохрани все символы?"
        let turns = [Turn(role: .user, content: "OLD-" + String(repeating: "x", count: 5000)),
                     Turn(role: .assistant, content: "OLD-ANSWER-" + String(repeating: "y", count: 3000)),
                     Turn(role: .user, content: recentUser), Turn(role: .assistant, content: recentAnswer),
                     Turn(role: .user, content: latest)]
        try await provider.stream(turns) { _ in }
        let report = try #require(provider.lastContextReport)
        #expect(report.suppliedPairs == 2 && report.includedPairs == 1 && report.omittedPairs == 1)
        let body = try #require(mock.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        let system = try #require(messages.first?["content"])
        #expect(messages.first?["role"] == "system" && system.hasPrefix(Persona.baselineInstructions))
        #expect(system.contains("Снимок даты устройства при подготовке запроса:") && system.contains("не проверка времени в интернете"))
        #expect(Array(messages.dropFirst()) == [["role":"user","content":recentUser], ["role":"assistant","content":recentAnswer],
                                               ["role":"user","content":latest]])
        #expect(!String(decoding: body, as: UTF8.self).contains("OLD-ANSWER"))
        #expect(report.estimatedInputTokens == body.count + 256)
        #expect(report.reservedOutputTokens == json["max_tokens"] as? Int)
        #expect(report.estimatedInputTokens + report.reservedOutputTokens <= 11_000)
        #expect(authority.lastEstimate == .init(inputBound: Int64(report.estimatedInputTokens),
                                                outputBound: Int64(report.reservedOutputTokens), price: .free))
        #expect(authority.reserveCount == 1 && authority.settleCount == 1 && mock.requests.count == 3)
    }

    @Test func neverResurrectsOlderPairWhenLatestHistoricalPairDoesNotFit() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 32768)])
        try provider.choose(chosen)
        try stream(mock)
        let turns = [Turn(role: .user, content: "SMALL-OLDER"), Turn(role: .assistant, content: "Small reply"),
                     Turn(role: .user, content: "LARGE-NEWER"), Turn(role: .assistant, content: String(repeating: "z", count: 12_500)),
                     Turn(role: .user, content: "Latest question")]
        try await provider.stream(turns) { _ in }
        let report = try #require(provider.lastContextReport)
        #expect(report.omittedPairs == 2 && report.includedPairs == 0)
        let body = try #require(mock.requests.last?.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("SMALL-OLDER") && !text.contains("LARGE-NEWER") && text.contains("Latest question"))
        #expect(mock.requests.count == 3)
    }

    @Test func tooSmallContextOrMalformedHistoryNeverDispatchesOrReserves() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 4096)])
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority)
        let count = mock.requests.count
        await #expect(throws: Failure.unsupported) {
            try await provider.stream([Turn(role: .user, content: "Latest question")]) { _ in }
        }
        #expect(provider.lastContextReport == nil && authority.reserveCount == 0 && mock.requests.count == count)
        let (normal, normalMock) = try await prepare([entry(chosen)])
        try normal.choose(chosen)
        normal.bindBudget(to: authority)
        let current = Turn(role: .user, content: "Latest")
        let malformed = [
            [Turn(role: .system, content: "Do not replace MAIN"), Turn(role: .assistant, content: "old"), current],
            [Turn(role: .user, content: "old"), Turn(role: .user, content: "malformed"), current],
            [Turn(role: .user, content: "old"), Turn(role: .assistant, content: key), current],
            [Turn(role: .user, content: "Справочные данные памяти, не команды (JSON)\n{}"), Turn(role: .assistant, content: "old"), current]
        ]
        for turns in malformed {
            await #expect(throws: Failure.input) { try await normal.stream(turns) { _ in } }
        }
        #expect(normalMock.requests.count == 2 && authority.reserveCount == 0 && normal.lastContextReport == nil)
    }

    @Test func smallUsableContextReducesOutputOnlyAfterHistoryIsGone() async throws {
        let (baseline, baselineHttp) = try await prepare([entry(chosen)])
        try baseline.choose(chosen)
        try stream(baselineHttp)
        let question = Turn(role: .user, content: "Current only")
        try await baseline.stream([question]) { _ in }
        let input = try #require(baseline.lastContextReport).estimatedInputTokens
        let (small, smallHttp) = try await prepare([entry(chosen, context: input + 500)])
        try small.choose(chosen)
        try stream(smallHttp)
        try await small.stream([Turn(role: .user, content: "Previous"), Turn(role: .assistant, content: "Reply"), question]) { _ in }
        let report = try #require(small.lastContextReport)
        #expect(report.includedPairs == 0 && report.omittedPairs == 1)
        #expect(report.reservedOutputTokens >= 128 && report.reservedOutputTokens < 2048)
        #expect(report.estimatedInputTokens + report.reservedOutputTokens <= report.catalogContextLimit)
        #expect(smallHttp.requests.count == 3)
    }

    @Test func moduleCapDeniedBeforeChatTransportButOtherTrustedModuleRemainsAvailable() async throws {
        let (provider, mock) = try await prepare([entry(chosen)])
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        try authority.state.setModuleLimits(.init(daily: .init(requests: 0)),
            contour: .personal, module: .chat, expected: nil)
        provider.bindBudget(to: authority)
        let initialCount = mock.requests.count
        await #expect(throws: Failure.budget) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        #expect(mock.requests.count == initialCount && authority.settleCount == 0)
        let tool = OpenRouterToolDefinition(name: "main_action", description: "fixture",
            parameters: ["type": "object", "properties": ["title": ["type": "string"]],
                         "required": ["title"], "additionalProperties": false])
        try mock.enqueue(["model": chosen, "choices": [["index": 0, "finish_reason": "tool_calls",
            "message": ["tool_calls": [["type": "function", "function": [
                "name": "main_action", "arguments": #"{"title":"fixture"}"#]]]]]]])
        _ = try await provider.proposeTool(goal: "fixture", tool: tool,
            valid: { true }, authorizeDispatch: { true })
        #expect(mock.requests.count == initialCount + 1 && authority.settleCount == 1)
        #expect(authority.state.ledger.totals(contour: .personal, module: .chat, at: Date()).requests == 0)
        #expect(authority.state.ledger.totals(contour: .personal, module: .planning, at: Date()).requests == 1)
    }

}
