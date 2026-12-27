import Foundation
import CoreFoundation
import Observation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package struct OpenRouterModel: Identifiable, Equatable, Sendable {
    package let id: String
    package let name: String
    package let contextLength: Int
    package let supportsTools: Bool
    package let supportsChat: Bool
    package var displayName: String {
        name + " · " + id + (supportsChat ? "" : supportsTools ? " · только инструменты" : " · не для текстового чата")
    }
}

/// Encrypted Workspace preference, never authentication or a live free
/// catalog guarantee. The proof is domain-separated and profile-scoped.
struct OpenRouterModelPreference: Codable, Equatable, Sendable {
    let modelID: String
    let proof: Data
    var valid: Bool { proof.count == 32 && OpenRouterProvider.freeModelIDShape(modelID) }
}

package struct OpenRouterUsage: Equatable, Sendable {
    package fileprivate(set) var requests = 0
    package fileprivate(set) var completed = 0
    package fileprivate(set) var failed = 0
    package fileprivate(set) var promptTokens = 0
    package fileprivate(set) var completionTokens = 0
    package fileprivate(set) var totalTokens = 0
    package fileprivate(set) var unknownUsageRequests = 0
    package fileprivate(set) var unknownCostRequests = 0
    package fileprivate(set) var reportedCostUSD: Decimal = 0
    // Count only completed accounting records; an in-flight call has not
    // yet been classified either as known or unknown.
    package var knownCostRequests: Int { max(0, completed + failed - unknownCostRequests) }
}

/// A sanitized, read-only snapshot of OpenRouter's current KEY metadata.
/// No account identifiers, API key label, raw response or headers are retained.
/// The monetary fields are USD, not account credit balance, token limits or MAIN budgets.
package struct OpenRouterKeyQuota: Equatable, Sendable {
    package struct DailyRequests: Equatable, Sendable {
        package let used: Int
        package let limit: Int
        package let remaining: Int
    }
    package enum Reset: String, Sendable {
        case daily, weekly, monthly, lifetime
    }
    package struct EffectiveBudget: Equatable, Sendable {
        package let limitUSD: Decimal?
        package let spendUSD: Decimal?
        package let remainingUSD: Decimal?
        package let reset: Reset?
        package let resetsAt: Date?
    }
    package let checkedAt: Date
    package let isFreeTier: Bool?
    package let dailyRequests: DailyRequests?
    package let limitUSD: Decimal?
    package let remainingUSD: Decimal?
    /// true only when the server explicitly reports null; nil means unknown.
    package let unlimitedKey: Bool?
    package let limitReset: Reset?
    package let usageUSD: Decimal?
    package let usageDailyUSD: Decimal?
    package let usageWeeklyUSD: Decimal?
    package let usageMonthlyUSD: Decimal?
    package let effectiveBudget: EffectiveBudget?
    package let requestsAtCheck: Int

    private static func number(_ raw: Any?, negative: Bool = false) -> Decimal? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.stringValue.utf8.count <= 64,
              let decimal = Decimal(string: value.stringValue, locale: Locale(identifier: "en_US_POSIX")),
              !decimal.isNaN, (negative ? decimal >= -1_000_000_000 : decimal >= 0),
              decimal <= 1_000_000_000 else { return nil }
        return decimal
    }
    private static func integer(_ raw: Any?) -> Int? {
        guard let value = number(raw), value <= Decimal(Int32.max) else { return nil }
        let integer = NSDecimalNumber(decimal: value).intValue
        return Decimal(integer) == value ? integer : nil
    }
    private static func bool(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
    private static func reset(_ raw: Any?) -> Reset? {
        if raw is NSNull { return .lifetime }
        guard let value = raw as? String else { return nil }
        switch value {
        case "daily": return .daily
        case "weekly": return .weekly
        case "monthly": return .monthly
        default: return nil
        }
    }
    private static func timestamp(_ raw: Any?) -> Date? {
        guard let text = raw as? String, text.utf8.count <= 40 else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = parser.date(from: text)
        parser.formatOptions = [.withInternetDateTime]
        guard let date = parsed ?? parser.date(from: text), (0...7_258_118_400).contains(date.timeIntervalSince1970) else { return nil }
        return date
    }

    init(_ raw: [String: Any], at checkedAt: Date, requests: Int) {
        self.checkedAt = checkedAt
        requestsAtCheck = requests
        isFreeTier = Self.bool(raw["is_free_tier"])
        limitUSD = Self.number(raw["limit"])
        remainingUSD = Self.number(raw["limit_remaining"])
        unlimitedKey = raw["limit"] is NSNull ? true : limitUSD.map { _ in false }
        limitReset = Self.reset(raw["limit_reset"])
        usageUSD = Self.number(raw["usage"])
        usageDailyUSD = Self.number(raw["usage_daily"])
        usageWeeklyUSD = Self.number(raw["usage_weekly"])
        usageMonthlyUSD = Self.number(raw["usage_monthly"])
        if let counts = raw["free_model_daily_requests"] as? [String: Any],
           let used = Self.integer(counts["used"]), let limit = Self.integer(counts["limit"]),
           let remaining = Self.integer(counts["remaining"]), remaining <= limit {
            // Provider may report used > limit after concurrent requests.
            dailyRequests = DailyRequests(used: used, limit: limit, remaining: remaining)
        } else { dailyRequests = nil }
        if let budget = raw["effective_budget"] as? [String: Any] {
            effectiveBudget = EffectiveBudget(limitUSD: Self.number(budget["limit_usd"]),
                spendUSD: Self.number(budget["spend_usd"]), remainingUSD: Self.number(budget["remaining_usd"], negative: true),
                reset: Self.reset(budget["reset_interval"]), resetsAt: Self.timestamp(budget["resets_at"]))
        } else { effectiveBudget = nil }
    }
}

package enum OpenRouterMetadataPhase: String, Sendable {
    case key, models
}

package struct OpenRouterToolDefinition: Sendable {
    package let name: String
    package let description: String
    package let parameters: [String: any Sendable]
    package init(name: String, description: String, parameters: [String: any Sendable]) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// Free-only OpenRouter transport. The caller owns consent, history selection,
/// local fallback, and authority to execute any reviewed proposal.
@Observable @MainActor package final class OpenRouterProvider: AIProvider {
    package static let freeRouter = "openrouter/free"
    private static let endpoint = "https://openrouter.ai/api/v1"
    private static let catalogLifetime: TimeInterval = 15 * 60
    private let http: any Transport
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var key: String?
    @ObservationIgnored private(set) var savedPreferenceScope: UUID?
    @ObservationIgnored private(set) var savedPreferenceProof: Data?
    private var catalogDate: Date?
    @ObservationIgnored private var budgetAuthority: (any ModelBudgetAuthority)?
    @ObservationIgnored private var budgetContour: IntelligenceContour = .personal
    @ObservationIgnored private var budgetModule: ModelUsageModule = .chat
    @ObservationIgnored private var accountingUnavailable = false
    @ObservationIgnored private var billingIncident = false
    package private(set) var sessionID: UUID?
    package private(set) var busy = false
    package private(set) var connected = false
    package private(set) var allowFreeProviderFallbacks = false
    package private(set) var models: [OpenRouterModel] = []
    package private(set) var selectedModelID = "openrouter/free"
    package private(set) var usage = OpenRouterUsage()
    package private(set) var lastIssue: String?
    package private(set) var keyQuota: OpenRouterKeyQuota?
    package private(set) var metadataPhase: OpenRouterMetadataPhase?
    package private(set) var metadataHTTPStatus: Int?
    package var catalogCheckedAt: Date? { catalogDate }
    private var contextReport: OpenRouterContextReport?
    private var contextReportSession: UUID?
    private var contextReportModel: String?
    package var lastContextReport: OpenRouterContextReport? {
        guard contextReportSession == sessionID, sessionID != nil,
              contextReportModel == selectedModelID else { return nil }
        return contextReport
    }

    package convenience init() { self.init(http: HTTP()) }
    init(http: any Transport, clock: @escaping @MainActor () -> Date = { .now }) {
        self.http = http; self.clock = clock
    }

    /// The caller explicitly binds every generation lane to the current
    /// profile. A configured API key alone never authorizes model requests.
    package func bindBudget(to authority: (any ModelBudgetAuthority)?,
                            contour: IntelligenceContour = .personal,
                            module: ModelUsageModule = .chat) {
        budgetAuthority = authority
        budgetContour = contour
        budgetModule = module
    }

    private struct ReservedCall {
        let authority: any ModelBudgetAuthority
        let ticket: ModelBudgetTicket
    }

    private func reserve(_ estimate: ModelUsageEstimate, tool: Bool) throws -> ReservedCall {
        guard !accountingUnavailable, let authority = budgetAuthority else {
            lastIssue = "OpenRouter: защищённый журнал расходов недоступен. Запрос не отправлен."
            throw Failure.budget
        }
        let module = tool && budgetContour == .personal ? .planning : budgetModule
        do {
            let ticket = try authority.reserveModelCall(estimate: estimate, module: module, contour: budgetContour)
            return ReservedCall(authority: authority, ticket: ticket)
        } catch {
            lastIssue = "OpenRouter: бюджет текущего контура исчерпан, отключён или недоступен. Запрос не отправлен."
            throw Failure.budget
        }
    }

    private func settle(_ call: ReservedCall, meter: WireUsage?) {
        var micros: Int64?
        if let cost = meter?.cost, cost >= 0 {
            let scaled = cost * 1_000_000
            var value = scaled, rounded = Decimal()
            if scaled.isNaN || scaled >= Decimal(Int64.max) {
                micros = .max
            } else {
                NSDecimalRound(&rounded, &value, 0, .up)
                micros = NSDecimalNumber(decimal: rounded).int64Value
            }
        }
        let actual = ModelUsageActual(inputTokens: meter.map { Int64($0.promptTokens) },
                                      outputTokens: meter.map { Int64($0.completionTokens) },
                                      costMicros: micros)
        do {
            try call.authority.finishModelCall(ticket: call.ticket, usage: actual,
                                               unexpectedBilling: billingIncident)
        } catch {
            accountingUnavailable = true
            connected = false
            catalogDate = nil
            lastIssue = "OpenRouter: учёт не удалось сохранить. Запросы остановлены; резерв остаётся в журнале."
        }
        billingIncident = false
    }

    /// The exact serialized outbound payload bounds the visible bytes,
    /// with a margin for chat-template overhead. It is an estimate, not
    /// a guaranteed provider tokenizer count. Limit max output to fit the
    /// fresh catalog's context length and reserve before network dispatch.
    private func boundedRequest(_ payload: [String: Any], key: String) throws -> (URLRequest, ModelUsageEstimate) {
        guard let model = models.first(where: { $0.id == selectedModelID }) else { throw Failure.unsupported }
        let bytes = try JSONSerialization.data(withJSONObject: payload).count
        let input = bytes + 256
        let output = min(2048, model.contextLength - input)
        guard output > 0 else { throw Failure.unsupported }
        var body = payload
        body["max_tokens"] = output
        let req = try request(path: "/chat/completions", key: key, body: body)
        return (req, .init(inputBound: Int64(input), outputBound: Int64(output), price: .free))
    }

    private func ordinaryRequest(_ messages: [Turn], key: String) throws -> (URLRequest, ModelUsageEstimate) {
        contextReport = nil
        contextReportSession = sessionID
        contextReportModel = selectedModelID
        guard messages.count <= OpenRouterContextPlanner.maximumPairs * 2 + 1,
              let model = models.first(where: { $0.id == selectedModelID }),
              messages.allSatisfy({ Self.safeText($0.content, key: key) }) else { throw Failure.input }
        let plan: OpenRouterContextPlanner.Plan
        do {
            plan = try OpenRouterContextPlanner.plan(messages, contextLimit: model.contextLength) {
                try self.payload($0, key: key, streaming: true)
            }
        } catch {
            if (error as? Failure) == .unsupported {
                lastIssue = "OpenRouter: текущее сообщение и инструкции MAIN не помещаются в проверенный контекст. Запрос не отправлен."
            }
            throw error
        }
        let req = try request(path: "/chat/completions", key: key, body: plan.payload)
        guard let bytes = req.httpBody?.count else { throw Failure.input }
        let input = bytes + OpenRouterContextPlanner.templateMargin
        guard input <= model.contextLength, plan.output <= model.contextLength - input
        else { throw Failure.unsupported }
        contextReport = .init(suppliedPairs: plan.suppliedPairs, includedPairs: plan.includedPairs,
            estimatedInputTokens: input, reservedOutputTokens: plan.output,
            catalogContextLimit: model.contextLength)
        // The persisted reservation uses the exact FINAL serialized body,
        // not discarded history, an earlier payload, or a token guess from the model.
        return (req, .init(inputBound: Int64(input), outputBound: Int64(plan.output), price: .free))
    }

    package var isolatedSessionID: UUID? { sessionID }
    package var isolatedArchiveAudience: String? {
        #if canImport(CryptoKit)
        guard let key else { return nil }
        return "openrouter-" + SHA256.hash(data: Data(("MAIN.openrouter.archive.v1\0" + key).utf8))
            .map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }
    package var hasKey: Bool { sessionID != nil }
    private var catalogFresh: Bool {
        guard let catalogDate else { return false }
        let age = clock().timeIntervalSince(catalogDate)
        return age >= 0 && age < Self.catalogLifetime
    }
    package var catalogNeedsRefresh: Bool { connected && !catalogFresh }
    package var selectedModelUnavailable: Bool { connected && catalogFresh && !models.contains { $0.id == selectedModelID } }
    package var needsExplicitModelSelection: Bool { hasKey && selectedModelID.isEmpty }
    package var quotaSnapshotOutdated: Bool {
        guard let quota = keyQuota else { return true }
        let age = clock().timeIntervalSince(quota.checkedAt)
        return age < 0 || age >= Self.catalogLifetime || quota.requestsAtCheck != usage.requests
    }
    package var capabilities: Capabilities {
        let problem: Failure?
        if !hasKey { problem = .expired }
        else if accountingUnavailable { problem = .budget }
        else if !connected || !catalogFresh { problem = .provider }
        else if !models.contains(where: { $0.id == selectedModelID }) { problem = .unsupported }
        else { problem = nil }
        return Capabilities(mode: .openrouter, model: selectedModelID, problem: problem)
    }

    package static func isValidKey(_ key: String) -> Bool {
        (10...512).contains(key.utf8.count) && key.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }

    package func configure(key: String) throws {
        guard !busy else { throw Failure.busy }
        guard Self.isValidKey(key) else { throw Failure.input }
        let previousKey = self.key
        let previousSelection = selectedModelID
        self.key = key
        savedPreferenceScope = nil; savedPreferenceProof = nil
        sessionID = UUID()
        allowFreeProviderFallbacks = false
        connected = false
        catalogDate = nil
        models = []
        selectedModelID = previousKey == nil ? Self.freeRouter : previousKey == key ? previousSelection : ""
        usage = .init()
        keyQuota = nil; metadataPhase = nil; metadataHTTPStatus = nil
        lastIssue = nil
    }
    package func clear() {
        key = nil
        savedPreferenceScope = nil; savedPreferenceProof = nil
        sessionID = nil
        allowFreeProviderFallbacks = false
        connected = false
        catalogDate = nil
        models = []
        selectedModelID = Self.freeRouter
        usage = .init()
        keyQuota = nil; metadataPhase = nil; metadataHTTPStatus = nil
        lastIssue = nil
    }
    /// Only after the caller has actually read/saved the credential in the
    /// profile vault. Attaches a proof to this exact configured key/session.
    /// The catalog remains empty and no network request is performed.
    func attachSavedPreference(key: String, proof: Data, scope: UUID,
                               stored: OpenRouterModelPreference?) throws {
        guard !busy, hasKey, self.key == key, !connected, models.isEmpty,
              usage.requests == 0, proof.count == 32 else { throw Failure.identity }
        savedPreferenceScope = scope
        savedPreferenceProof = proof
        if let stored {
            if stored.valid, stored.proof == proof, Self.safeText(stored.modelID, key: key) {
                selectedModelID = stored.modelID
            } else {
                selectedModelID = ""
                lastIssue = "OpenRouter: сохранённая модель относится к другому ключу или не подтверждена. Выберите бесплатную модель."
            }
        }
    }

    /// Safe failure if encrypted preference was unavailable. Owner must
    /// explicitly select a verified free route, rather than silently route.
    package func requireExplicitModelSelection() {
        guard hasKey, !busy, !connected, models.isEmpty else { return }
        savedPreferenceScope = nil; savedPreferenceProof = nil
        selectedModelID = ""
        lastIssue = "OpenRouter: не удалось восстановить выбор. Выберите бесплатную модель."
    }

    nonisolated static func freeModelIDShape(_ id: String) -> Bool {
        (1...250).contains(id.utf8.count) && id.contains("/") &&
            (id == "openrouter/free" || id.hasSuffix(":free")) &&
            id.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || [45, 46, 95, 47, 58].contains($0)
            }
    }

    /// Only explicit session preference, no automatic client retries or paid
    /// fallback list. OpenRouter can consider another zero-price endpoint of
    /// the exact selected model, subject to all existing routing filters.
    package func setFreeProviderFallbacks(_ enabled: Bool) throws {
        guard !busy, connected, catalogFresh, hasKey else { throw Failure.denied }
        allowFreeProviderFallbacks = enabled
    }

    package func choose(_ id: String) throws {
        guard !busy else { throw Failure.busy }
        guard connected, catalogFresh, models.contains(where: { $0.id == id }) else { throw Failure.unsupported }
        selectedModelID = id
        lastIssue = nil
    }

    private static func validID(_ id: String) -> Bool {
        (1...250).contains(id.utf8.count) && id.contains("/") && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95, 47, 58].contains($0)
        }
    }
    private static func freePrice(_ raw: Any?) -> Bool {
        guard let value = raw as? String, value.utf8.count <= 64 else { return false }
        // Never coerce unknown prices, negative dynamic-routing prices,
        // numbers, tier objects, nulls or partially parsed decimal strings.
        return value.range(of: #"^0(?:\.0+)?(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil
    }
    private static func safeText(_ value: String, key: String) -> Bool {
        !value.contains(key) && value.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) || ["\n", "\t", "\r"].contains(String($0))
        }
    }
    private static func catalog(_ raw: Data, key: String) throws -> [OpenRouterModel] {
        let object = try json(raw)
        guard let records = object["data"] as? [[String: Any]], !records.isEmpty, records.count <= 10_000 else { throw Failure.provider }
        var counts: [String: Int] = [:]
        for record in records {
            if let id = record["id"] as? String { counts[id, default: 0] += 1 }
        }
        let result: [OpenRouterModel] = records.compactMap { record in
            guard let id = record["id"] as? String, validID(id), counts[id] == 1,
                  id == freeRouter || id.hasSuffix(":free"), safeText(id, key: key),
                  let prices = record["pricing"] as? [String: Any],
                  freePrice(prices["prompt"]), freePrice(prices["completion"]),
                  prices.values.allSatisfy({ freePrice($0) }),
                  let name = record["name"] as? String, !name.isEmpty, name.utf8.count <= 512,
                  safeText(name, key: key),
                  let context = record["context_length"] as? Int, context > 0 else { return nil }
            let parameters = record["supported_parameters"] as? [String] ?? []
            let supportsTools = parameters.contains("tools") && parameters.contains("tool_choice")
            // Catalog modalities alone may say text for a constrained tool
            // decoder. Classify explicit negative capability evidence; do not
            // infer that tool support itself makes a model unsuitable for chat.
            let description = (record["description"] as? String).flatMap { $0.utf8.count <= 16_384 ? $0.lowercased() : nil } ?? ""
            let explicitToolOnly = supportsTools && description.contains("never generates text or content") && description.contains("only returns the tool call")
            // The documented ScaleDown Toolcall family is tool-only even if
            // the provider omits its description. This is a capability guard,
            // not a hardcoded model catalog or live availability assumption.
            let knownToolOnly = id.range(of: #"^scaledown/toolcall(?:-fast)?(?:-[0-9]{8})?:free$"#, options: .regularExpression) != nil
            let architecture = record["architecture"] as? [String: Any]
            let modalities = architecture?["output_modalities"] as? [String]
            let nonText = modalities.map { !$0.isEmpty && !$0.contains("text") } ?? false
            return OpenRouterModel(id: id, name: name, contextLength: context,
                supportsTools: supportsTools, supportsChat: !explicitToolOnly && !knownToolOnly && !nonText)
        }
        return result.sorted { a, b in
            if a.id == freeRouter { return b.id != freeRouter }
            if b.id == freeRouter { return false }
            return a.id < b.id
        }
    }

    private static func json(_ data: Data) throws -> [String: Any] {
        guard data.count <= 8_000_000, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil else { throw Failure.provider }
        return object
    }

    private static func checked(_ reply: Reply) throws -> Data {
        switch reply.status {
        case 200: return reply.body
        case 401: throw Failure.expired
        case 402: throw Failure.budget
        case 403: throw Failure.restricted
        case 429: throw OpenRouterRateLimit.parse(reply.body, http429: true) ?? OpenRouterRateLimit(origin: .unknown, retryAfterSeconds: nil)
        case 404: throw Failure.unsupported
        default: throw Failure.provider
        }
    }

    private func request(path: String, key: String, body: [String: Any]? = nil) throws -> URLRequest {
        // Constant call sites; no configurable host, credential URLs, redirects, provider overrides or paid fallback list.
        let url = URL(string: Self.endpoint + path)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            let encoded = try JSONSerialization.data(withJSONObject: body)
            guard encoded.count <= 96_000, !String(decoding: encoded, as: UTF8.self).contains(key) else { throw Failure.input }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = encoded
        }
        return request
    }
    private func current(_ session: UUID) throws {
        try Task.checkCancellation()
        guard sessionID == session else { throw Failure.cancelled }
    }
    private func diagnostic(_ error: Error) -> Failure {
        if let rate = error as? OpenRouterRateLimit {
            lastIssue = rate.explanation
            return .quota
        }
        let safe = Failure.safe(error)
        switch safe {
        case .expired: lastIssue = "OpenRouter: API-ключ отклонён. Проверьте ключ."
        case .quota:
            // HTTP 429 does not prove that the account's daily free-model
            // counter is exhausted; a provider/model/short-period limit
            // can produce the same status. Do not claim a fresh quota.
            lastIssue = "OpenRouter: запрос ограничен (429). Это может быть квота аккаунта или временный лимит модели/провайдера. Обновите квоту в настройках; если запросы остались, выберите другую бесплатную модель. Автоматического повтора нет."
        case .offline: lastIssue = "OpenRouter: защищённое соединение недоступно."
        case .budget: lastIssue = "OpenRouter: бесплатный маршрут не подтверждён; запросы остановлены."
        case .restricted: lastIssue = "OpenRouter: доступ ограничен аккаунтом, регионом или условиями."
        default: lastIssue = "OpenRouter: " + safe.message
        }
        return safe
    }
    package func refreshCatalog() async throws {
        guard !busy else { throw Failure.busy }
        guard let key, let session = sessionID else { throw Failure.expired }
        busy = true
        connected = false
        catalogDate = nil
        models = []
        keyQuota = nil
        metadataPhase = .key
        metadataHTTPStatus = nil
        lastIssue = nil
        defer { busy = false }
        do {
            let check = try await http.fetch(request(path: "/key", key: key))
            try current(session)
            metadataHTTPStatus = check.status
            guard let raw = (try Self.json(Self.checked(check)))["data"] as? [String: Any] else { throw Failure.provider }
            keyQuota = OpenRouterKeyQuota(raw, at: clock(), requests: usage.requests)
            metadataPhase = .models
            metadataHTTPStatus = nil
            let reply = try await http.fetch(request(path: "/models", key: key))
            try current(session)
            metadataHTTPStatus = reply.status
            models = try Self.catalog(Self.checked(reply), key: key)
            guard !models.isEmpty else { throw Failure.unsupported }
            catalogDate = clock()
            connected = true
            // Preserve explicit selection even when the provider removes it
            // or changes pricing. Owner must select another verified model.
            lastIssue = needsExplicitModelSelection ? "OpenRouter: выберите бесплатную модель вручную." :
                selectedModelUnavailable ? "OpenRouter: выбранная модель больше не подтверждена как бесплатная. Выберите другую вручную." : nil
        } catch {
            if sessionID == session {
                models = []
                let failure = diagnostic(error)
                let path = metadataPhase == .key ? "ключ" : "каталог"
                let status = metadataHTTPStatus.map { " · HTTP " + String($0) } ?? ""
                lastIssue = (lastIssue ?? failure.message) + " (проверка: " + path + status + ")."
                throw failure
            }
            throw Failure.cancelled
        }
    }

    private struct WireUsage: Decodable, Equatable {
        let promptTokens: Int
        let completionTokens: Int
        let totalTokens: Int
        let cost: Decimal?
        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens", completionTokens = "completion_tokens", totalTokens = "total_tokens", cost
        }
        var valid: Bool {
            (0...10_000_000).contains(promptTokens) && (0...10_000_000).contains(completionTokens) &&
            (0...20_000_000).contains(totalTokens) && totalTokens == promptTokens + completionTokens
        }
    }
    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let toolCalls: [ToolCall]?
                enum CodingKeys: String, CodingKey { case content, toolCalls = "tool_calls" }
            }
            struct Message: Decodable {
                let content: String?
                let toolCalls: [ToolCall]?
                enum CodingKeys: String, CodingKey { case content, toolCalls = "tool_calls" }
            }
            let index: Int
            let delta: Delta?
            let message: Message?
            let finishReason: String?
            enum CodingKeys: String, CodingKey { case index, delta, message, finishReason = "finish_reason" }
        }
        struct ToolCall: Decodable {
            struct Function: Decodable { let name: String?; let arguments: String? }
            let type: String?
            let function: Function?
        }
        struct RemoteError: Decodable {
            // Only presence matters; arbitrary provider text is never shown or logged.
            init(from decoder: any Decoder) throws { }
        }
        let model: String?
        let choices: [Choice]?
        let usage: WireUsage?
        let error: RemoteError?
    }

    private func decode(_ data: Data) throws -> Chunk {
        guard data.count <= 2_000_000 else { throw Failure.provider }
        let value: Chunk
        do {
            value = try JSONDecoder().decode(Chunk.self, from: data)
        } catch {
            // A malformed usage envelope can still contain explicit billing
            // evidence. Do not lose the profile-wide paid incident latch
            // because token totals or another response field were invalid.
            try rejectExplicitCost(data)
            throw error
        }
        if value.error != nil {
            try rejectExplicitCost(data)
            if let rate = OpenRouterRateLimit.parse(data, http429: false) { throw rate }
            throw Failure.provider
        }
        return value
    }

    /// Check only a bounded, structured numeric usage.cost on an otherwise
    /// rejected response. Never interpret strings/booleans as money or log
    /// a provider envelope. The normal capture() path remains authoritative
    /// for complete metering; rejected metering stays unknown.
    private func rejectExplicitCost(_ data: Data) throws {
        guard data.count <= 2_000_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any],
              let number = usage["cost"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.compare(NSNumber(value: 0)) != .orderedSame else { return }
        billingIncident = true
        connected = false
        catalogDate = nil
        throw Failure.budget
    }
    private func checkModel(_ reported: String?, selected: String, known: Set<String>) throws {
        guard let reported else { return } // OpenRouter may omit it on usage-only chunks.
        if reported == selected { return }
        guard selected == Self.freeRouter,
              known.contains(reported) || known.contains(reported + ":free") else { throw Failure.provider }
    }
    private func capture(_ value: WireUsage?, in meter: inout WireUsage?) throws {
        guard let value else { return }
        if let cost = value.cost, cost != 0 {
            billingIncident = true
        }
        guard value.valid, meter == nil || meter == value else {
            if billingIncident { connected = false; catalogDate = nil; throw Failure.budget }
            throw Failure.provider
        }
        meter = value
        // Unexpected provider-reported cost disables the route; never repeat automatically.
        if let cost = value.cost, cost != 0 {
            billingIncident = true
            connected = false
            catalogDate = nil
            throw Failure.budget
        }
    }
    private func record(_ meter: WireUsage?, done: Bool, session: UUID) {
        guard session == sessionID else { return }
        if done { usage.completed += 1 } else { usage.failed += 1 }
        if let meter {
            usage.promptTokens += meter.promptTokens
            usage.completionTokens += meter.completionTokens
            usage.totalTokens += meter.totalTokens
        } else { usage.unknownUsageRequests += 1 }
        if let cost = meter?.cost { usage.reportedCostUSD += cost }
        else { usage.unknownCostRequests += 1 }
    }
    private func payload(_ messages: [Turn], key: String, streaming: Bool) throws -> [String: Any] {
        guard !messages.isEmpty, messages.last?.role == .user, messages.count <= 32,
              messages.allSatisfy({ $0.attachments.isEmpty && Self.safeText($0.content, key: key) }),
              messages.reduce(0, { $0 + $1.content.utf8.count }) <= 32_000 else { throw Failure.input }
        // MAIN's identity is provider-independent. The ordinary chat caller
        // decides which user-approved context is supplied. No memory lookup here.
        var wire = [["role": "system", "content": Persona.instructions]]
        wire += messages.map { ["role": $0.role.rawValue, "content": $0.content] }
        return ["model": selectedModelID, "messages": wire, "max_tokens": 2048,
                "stream": streaming, "provider": [
                    "max_price": ["prompt": 0, "completion": 0, "request": 0],
                    "require_parameters": true, "data_collection": "deny", "allow_fallbacks": allowFreeProviderFallbacks && selectedModelID != Self.freeRouter
                ]]
    }

    package var selectedModelSupportsChat: Bool? { models.first(where: { $0.id == selectedModelID })?.supportsChat }
    package static let unsupportedChatMessage = "Выбранная модель не поддерживает обычный текстовый чат. Выберите разговорную бесплатную модель; инструментальная модель доступна только соответствующему запросу. Ничего не отправлено."
    package func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        guard !busy else { throw Failure.busy }
        guard capabilities.ready, let key, let session = sessionID else { throw capabilities.problem ?? Failure.denied }
        guard selectedModelSupportsChat == true else {
            lastIssue = "OpenRouter: " + Self.unsupportedChatMessage
            throw Failure.unsupported
        }
        let selected = selectedModelID, known = Set(models.map(\.id))
        let (req, estimate) = try ordinaryRequest(messages, key: key)
        try current(session)
        let reservation = try reserve(estimate, tool: false)
        billingIncident = false
        busy = true
        usage.requests += 1
        var meter: WireUsage?
        var done = false
        defer { settle(reservation, meter: meter); busy = false; record(meter, done: done, session: session) }
        do {
            var answer = "", emitted = 0, finish: String?, ended = false, chunks = 0, hasModel = false
            try await http.lines(req) { line in
                try self.current(session)
                chunks += 1
                guard chunks <= 24_000 else { throw Failure.interrupted }
                if line.isEmpty || line.hasPrefix(":") { return false }
                guard line.hasPrefix("data:") else { throw Failure.provider }
                let data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if data == "[DONE]" {
                    guard finish == "stop", hasModel, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.interrupted }
                    ended = true
                    return true
                }
                let chunk = try self.decode(Data(data.utf8))
                try self.capture(chunk.usage, in: &meter)
                try self.checkModel(chunk.model, selected: selected, known: known)
                if chunk.model != nil { hasModel = true }
                guard let choices = chunk.choices, choices.count <= 1 else { throw Failure.provider }
                if choices.isEmpty { guard chunk.usage != nil else { throw Failure.provider }; return false }
                let choice = choices[0]
                guard choice.index == 0, choice.message == nil, choice.delta?.toolCalls?.isEmpty != false else { throw Failure.provider }
                if let reason = choice.finishReason {
                    guard reason == "stop", finish == nil || finish == reason else { throw Failure.interrupted }
                    finish = reason
                }
                if let content = choice.delta?.content, !content.isEmpty {
                    guard !ended, answer.utf8.count + content.utf8.count <= 96_000 else { throw Failure.interrupted }
                    answer += content
                    guard Self.safeText(answer, key: key) else { throw Failure.provider }
                    // Delay at most one key-length of output so a split key echo
                    // cannot leak even when it spans individual SSE chunks.
                    let available = max(0, answer.count - key.count + 1)
                    if available > emitted {
                        let start = answer.index(answer.startIndex, offsetBy: emitted)
                        let end = answer.index(answer.startIndex, offsetBy: available)
                        emit(String(answer[start..<end])); emitted = available
                    }
                }
                return false
            }
            try current(session)
            guard ended else { throw Failure.interrupted }
            let start = answer.index(answer.startIndex, offsetBy: emitted)
            if start != answer.endIndex { emit(String(answer[start...])) }
            done = true
            lastIssue = nil
        } catch {
            if sessionID == session { throw diagnostic(error) }
            throw Failure.cancelled
        }
    }

    /// Structured tool proposal only: no dispatch, follow-up, tool result
    /// upload, or automatic loop. Caller must bind to a reviewed owner goal
    /// and canonicalize against the local authority/argument contract.
    package func proposeTool(goal: String, tool: OpenRouterToolDefinition,
                             valid: @escaping @MainActor () -> Bool,
                             authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard !busy else { throw Failure.busy }
        guard capabilities.ready, let key, let session = sessionID else { throw capabilities.problem ?? Failure.denied }
        guard models.first(where: { $0.id == selectedModelID })?.supportsTools == true,
              (1...64).contains(tool.name.utf8.count),
              tool.name.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              tool.description.utf8.count <= 4_000, goal.utf8.count <= 4_000,
              !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Self.safeText(tool.description, key: key), Self.safeText(goal, key: key),
              let properties = tool.parameters["properties"] as? [String: any Sendable],
              let required = tool.parameters["required"] as? [String],
              (1...3).contains(properties.count), Set(required) == Set(properties.keys),
              tool.parameters["type"] as? String == "object",
              tool.parameters["additionalProperties"] as? Bool == false,
              properties.values.allSatisfy({ ($0 as? [String: any Sendable])?["type"] as? String == "string" })
        else { throw Failure.unsupported }
        var body = try payload([Turn(role: .user, content: goal)], key: key, streaming: false)
        body["tools"] = [["type": "function", "function": [
            "name": tool.name, "description": tool.description, "parameters": tool.parameters]]]
        body["tool_choice"] = ["type": "function", "function": ["name": tool.name]]
        body["parallel_tool_calls"] = false
        let (req, estimate) = try boundedRequest(body, key: key)
        let selected = selectedModelID, known = Set(models.map(\.id))
        try current(session)
        guard valid(), authorizeDispatch(), valid() else { throw Failure.denied }
        let reservation = try reserve(estimate, tool: true)
        billingIncident = false
        busy = true
        usage.requests += 1
        var meter: WireUsage?
        var done = false
        defer { settle(reservation, meter: meter); busy = false; record(meter, done: done, session: session) }
        do {
            let reply = try await http.fetch(req)
            try current(session)
            guard valid() else { throw Failure.cancelled }
            let body: Data
            do { body = try Self.checked(reply) }
            catch {
                try rejectExplicitCost(reply.body)
                throw error
            }
            let chunk = try decode(body)
            try capture(chunk.usage, in: &meter)
            guard chunk.model != nil else { throw Failure.provider }
            try checkModel(chunk.model, selected: selected, known: known)
            guard let choices = chunk.choices, choices.count == 1, choices[0].index == 0,
                  choices[0].finishReason == "tool_calls", let message = choices[0].message,
                  message.content == nil || message.content == "", let calls = message.toolCalls, calls.count == 1,
                  calls[0].type == "function", calls[0].function?.name == tool.name,
                  let raw = calls[0].function?.arguments, raw.utf8.count <= 2_048,
                  Self.safeText(raw, key: key), let fields = AgentLoopContract.strictObject(raw),
                  Set(fields.keys) == Set(required) else { throw Failure.input }
            for (field, value) in fields {
                guard Self.safeText(value, key: key), let spec = properties[field] as? [String: any Sendable] else { throw Failure.input }
                if let allowed = spec["enum"] as? [String], !allowed.contains(value) { throw Failure.input }
                if let limit = spec["maxLength"] as? Int, value.count > limit { throw Failure.input }
            }
            done = true
            lastIssue = nil
            return String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        } catch {
            if sessionID == session { throw diagnostic(error) }
            throw Failure.cancelled
        }
    }
}
