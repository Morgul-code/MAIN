import Foundation
import CoreFoundation
import Observation

package enum ModelUsageProvider: String, Codable, Hashable, CaseIterable, Sendable {
    case ollama, gemini, chatGPTPlan
}
package enum ModelUsageCompletion: String, Sendable {
    case completed, failed, cancelled
}

/// Explicit values from provider metadata only. An absent, invalid or
/// contradictory value is unknown, never guessed from response text.
package struct ModelUsageSample: Equatable, Sendable {
    package let inputTokens: Int64?
    package let outputTokens: Int64?
    package let totalTokens: Int64?
    package let reasoningTokens: Int64?
    package init(inputTokens: Int64? = nil, outputTokens: Int64? = nil,
                 totalTokens: Int64? = nil, reasoningTokens: Int64? = nil) {
        self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.totalTokens = totalTokens; self.reasoningTokens = reasoningTokens
    }

    private static func object(_ data: Data) -> [String: Any]? {
        guard data.count <= 2_000_000 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func count(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d >= 0, d <= 100_000_000, d.rounded(.towardZero) == d else { return nil }
        return Int64(d)
    }

    package static func ollama(_ data: Data) -> Self {
        guard let row = object(data) else { return .init() }
        let input = count(row["prompt_eval_count"]), output = count(row["eval_count"])
        // Ollama reports the exact prompt and generated token counts; their
        // sum is exact for this API, not an estimate. Other providers may
        // include additional categories, so don't invent their totals.
        let total: Int64? = if let input, let output { input + output } else { nil }
        return .init(inputTokens: input, outputTokens: output, totalTokens: total)
    }

    package static func gemini(_ data: Data) -> Self {
        guard let u = object(data)?["usageMetadata"] as? [String: Any] else { return .init() }
        let i = count(u["promptTokenCount"]), o = count(u["candidatesTokenCount"])
        let reasoning = count(u["thoughtsTokenCount"])
        var total = count(u["totalTokenCount"])
        if let totalValue = total, totalValue < (i ?? 0) + (o ?? 0) + (reasoning ?? 0) { total = nil }
        return .init(inputTokens: i, outputTokens: o, totalTokens: total, reasoningTokens: reasoning)
    }

    package static func chatGPTPlan(_ data: Data) -> Self {
        guard let response = object(data)?["response"] as? [String: Any],
              let u = response["usage"] as? [String: Any] else { return .init() }
        let i = count(u["input_tokens"]), o = count(u["output_tokens"])
        let details = u["output_tokens_details"] as? [String: Any]
        let reportedReasoning = count(details?["reasoning_tokens"])
        let reasoning = if let reportedReasoning, let o, reportedReasoning > o { nil as Int64? } else { reportedReasoning }
        var total = count(u["total_tokens"])
        if let totalValue = total, totalValue < (i ?? 0) + (o ?? 0) { total = nil }
        return .init(inputTokens: i, outputTokens: o, totalTokens: total, reasoningTokens: reasoning)
    }
}

package struct ObservedUsageTotals: Codable, Equatable, Sendable {
    package fileprivate(set) var attempted: Int64 = 0
    package fileprivate(set) var completed: Int64 = 0
    package fileprivate(set) var failed: Int64 = 0
    package fileprivate(set) var cancelled: Int64 = 0
    package fileprivate(set) var pending: Int64 = 0
    package fileprivate(set) var inputTokens: Int64 = 0
    package fileprivate(set) var outputTokens: Int64 = 0
    package fileprivate(set) var totalTokens: Int64 = 0
    package fileprivate(set) var reasoningTokens: Int64 = 0
    package fileprivate(set) var unknownInput: Int64 = 0
    package fileprivate(set) var unknownOutput: Int64 = 0
    package fileprivate(set) var unknownTotal: Int64 = 0
    package fileprivate(set) var unknownReasoning: Int64 = 0
    package fileprivate(set) var unknownCost: Int64 = 0
    package fileprivate(set) var saturated = false

    fileprivate mutating func add(_ field: WritableKeyPath<Self, Int64>, _ value: Int64 = 1) {
        let (next, overflow) = self[keyPath: field].addingReportingOverflow(value)
        if overflow { saturated = true; self[keyPath: field] = .max }
        else { self[keyPath: field] = next }
    }

    fileprivate mutating func capture(_ value: Int64?, known: WritableKeyPath<Self, Int64>,
                                     unknown: WritableKeyPath<Self, Int64>) {
        if let value, (0...200_000_000).contains(value) { add(known, value) } else { add(unknown) }
    }
}

/// Daily aggregate only. No account, model, ticket, prompt or precise
/// request timestamps are persisted. Month totals derive from UTC daily rows.
package enum DurableProviderUsageIssue: Error { case invalid, full }

package struct DurableProviderUsage: Codable, Equatable, Sendable {
    private struct Key: Codable, Hashable, Sendable {
        let day: Int
        let provider: ModelUsageProvider
        let contour: IntelligenceContour
        let module: ModelUsageModule
    }
    private var days: [Key: ObservedUsageTotals] = [:]
    private var latestDay: Int?
    package static let retentionDays = 93
    private static let maximumRows = retentionDays * ModelUsageProvider.allCases.count * 2 * ModelUsageModule.allCases.count

    package init() {}
    private static func day(_ date: Date) -> Int? {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, seconds >= 0, seconds <= 7_258_118_400 else { return nil }
        return Int(seconds / 86_400)
    }

    package mutating func record(provider: ModelUsageProvider, contour: IntelligenceContour,
        module: ModelUsageModule, completion: ModelUsageCompletion, sample: ModelUsageSample,
        started: Date, settled: Date = Date()) throws {
        guard let day = Self.day(started), let today = Self.day(settled), day <= today,
              today - day < Self.retentionDays, latestDay.map({ today >= $0 }) ?? true else {
            throw DurableProviderUsageIssue.invalid
        }
        let oldest = today - Self.retentionDays + 1
        days = days.filter { $0.key.day >= oldest }
        let key = Key(day: day, provider: provider, contour: contour, module: module)
        guard days[key] != nil || days.count < Self.maximumRows else { throw DurableProviderUsageIssue.full }
        var totals = days[key] ?? .init()
        totals.add(\.attempted)
        totals.settle(provider: provider, completion: completion, sample: sample)
        days[key] = totals
        latestDay = today
    }

    package func summaries(at now: Date = Date(), monthly: Bool = false) -> [DurableProviderUsageRow] {
        guard let day = Self.day(now) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = monthly ? calendar.dateInterval(of: .month, for: now).flatMap { Self.day($0.start) } ?? day : day
        var totals: [Key: ObservedUsageTotals] = [:]
        for (key, value) in days where key.day >= first && key.day <= day {
            let group = Key(day: first, provider: key.provider, contour: key.contour, module: key.module)
            var total = totals[group] ?? .init()
            total.merge(value)
            totals[group] = total
        }
        return totals.map { .init(provider: $0.key.provider, contour: $0.key.contour,
            module: $0.key.module, totals: $0.value) }.sorted { $0.id < $1.id }
    }

    package func validate() throws {
        guard days.count <= Self.maximumRows,
              latestDay.map({ (0...84_006).contains($0) }) ?? days.isEmpty,
              days.allSatisfy({ key, totals in
                  guard let latestDay, key.day >= 0, key.day <= latestDay, latestDay - key.day < Self.retentionDays else { return false }
                  return totals.validAggregate &&
                      totals.unknownCost == (key.provider == .ollama ? 0 : totals.attempted)
              }) else { throw DurableProviderUsageIssue.invalid }
    }
}

package struct DurableProviderUsageRow: Equatable, Identifiable, Sendable {
    package let provider: ModelUsageProvider
    package let contour: IntelligenceContour
    package let module: ModelUsageModule
    package let totals: ObservedUsageTotals
    package var id: String { provider.rawValue + "." + contour.rawValue + "." + module.rawValue }
}

private extension ObservedUsageTotals {
    static var fields: [WritableKeyPath<Self, Int64>] {
        [\.attempted, \.completed, \.failed, \.cancelled, \.pending, \.inputTokens, \.outputTokens,
         \.totalTokens, \.reasoningTokens, \.unknownInput, \.unknownOutput, \.unknownTotal,
         \.unknownReasoning, \.unknownCost]
    }
    var validAggregate: Bool {
        guard Self.fields.allSatisfy({ self[keyPath: $0] >= 0 }), pending == 0,
              [completed, failed, cancelled, unknownInput, unknownOutput, unknownTotal,
               unknownReasoning, unknownCost].allSatisfy({ $0 <= attempted }) else { return false }
        let count = [completed, failed, cancelled].reduce(Int64.zero) { total, value in
            let (next, overflow) = total.addingReportingOverflow(value)
            return overflow ? .max : next
        }
        return count == attempted
    }
    mutating func merge(_ other: Self) {
        for field in Self.fields { add(field, other[keyPath: field]) }
        saturated = saturated || other.saturated
    }
    mutating func settle(provider: ModelUsageProvider, completion: ModelUsageCompletion,
                         sample: ModelUsageSample) {
        switch completion {
        case .completed: add(\.completed)
        case .failed: add(\.failed)
        case .cancelled: add(\.cancelled)
        }
        capture(sample.inputTokens, known: \.inputTokens, unknown: \.unknownInput)
        capture(sample.outputTokens, known: \.outputTokens, unknown: \.unknownOutput)
        capture(sample.totalTokens, known: \.totalTokens, unknown: \.unknownTotal)
        capture(sample.reasoningTokens, known: \.reasoningTokens, unknown: \.unknownReasoning)
        if provider != .ollama { add(\.unknownCost) }
    }
}

package struct ObservedUsageRow: Equatable, Identifiable, Sendable {
    package let contour: IntelligenceContour
    package let module: ModelUsageModule
    package let totals: ObservedUsageTotals
    package var id: String { contour.rawValue + "." + module.rawValue }
}

/// Passive session counters, plus optional owner-scoped settlement sink. No text, user/account identifiers, model
/// IDs, URLs, credentials, timestamps or request bodies are retained. The
/// provider never relies on this for dispatch authorization or retries.
/// The separate OpenRouter encrypted ledger remains the enforcing budget.
@Observable @MainActor package final class ModelUsageTelemetry {
    private struct Scope: Hashable { let contour: IntelligenceContour; let module: ModelUsageModule }
    package let provider: ModelUsageProvider
    private var contour: IntelligenceContour = .personal
    private var rows: [Scope: ObservedUsageTotals] = [:]
    package typealias SettlementSink = @MainActor (ModelUsageProvider, IntelligenceContour, ModelUsageModule,
        ModelUsageCompletion, ModelUsageSample, Date) -> Bool
    private struct Pending {
        let scope: Scope
        let started: Date
        let sink: SettlementSink?
    }
    @ObservationIgnored private var pending: [UUID: Pending] = [:]
    @ObservationIgnored private var sinkFactory: (@MainActor () -> SettlementSink?)?
    package private(set) var persistenceDropped = false

    package func bindPersistence(_ factory: (@MainActor () -> SettlementSink?)?) {
        sinkFactory = factory
    }
    package private(set) var dropped = false

    package init(provider: ModelUsageProvider) { self.provider = provider }
    package func setContour(_ contour: IntelligenceContour) { self.contour = contour }

    /// The caller invokes this exactly before the existing generation request,
    /// after every permission check. Metadata/connection checks aren't counted.
    package func begin(_ module: ModelUsageModule) -> UUID? {
        // Telemetry exhaustion must not alter provider behavior.
        guard pending.count < 1024 else { dropped = true; return nil }
        let scope = Scope(contour: contour, module: contour == .engineering ? .engineering : module)
        let ticket = UUID()
        pending[ticket] = .init(scope: scope, started: Date(), sink: sinkFactory?())
        var totals = rows[scope] ?? .init()
        totals.add(\.attempted); totals.add(\.pending)
        rows[scope] = totals
        return ticket
    }

    /// Exactly once; tickets removed by reset or prior finish cannot mutate
    /// another profile's current observation.
    package func finish(_ ticket: UUID?, completion: ModelUsageCompletion, sample: ModelUsageSample) {
        guard let ticket, let call = pending.removeValue(forKey: ticket), var totals = rows[call.scope] else { return }
        if totals.pending > 0 { totals.pending -= 1 }
        totals.settle(provider: provider, completion: completion, sample: sample)
        rows[call.scope] = totals
        if let sink = call.sink,
           !sink(provider, call.scope.contour, call.scope.module, completion, sample, call.started) {
            persistenceDropped = true
        }
    }

    package var summaries: [ObservedUsageRow] {
        rows.map { .init(contour: $0.key.contour, module: $0.key.module, totals: $0.value) }
            .sorted { $0.id < $1.id }
    }
    package func reset() { rows.removeAll(); pending.removeAll(); dropped = false; persistenceDropped = false }
}
