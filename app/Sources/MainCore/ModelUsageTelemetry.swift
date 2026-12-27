import Foundation
import CoreFoundation
import Observation

package enum ModelUsageProvider: String, Sendable {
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

package struct ObservedUsageTotals: Equatable, Sendable {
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
        if let value, value >= 0 { add(known, value) } else { add(unknown) }
    }
}

package struct ObservedUsageRow: Equatable, Identifiable, Sendable {
    package let contour: IntelligenceContour
    package let module: ModelUsageModule
    package let totals: ObservedUsageTotals
    package var id: String { contour.rawValue + "." + module.rawValue }
}

/// Passive session-only counters. No text, user/account identifiers, model
/// IDs, URLs, credentials, timestamps or request bodies are retained. The
/// provider never relies on this for dispatch authorization or retries.
/// The separate OpenRouter encrypted ledger remains the enforcing budget.
@Observable @MainActor package final class ModelUsageTelemetry {
    private struct Scope: Hashable { let contour: IntelligenceContour; let module: ModelUsageModule }
    package let provider: ModelUsageProvider
    private var contour: IntelligenceContour = .personal
    private var rows: [Scope: ObservedUsageTotals] = [:]
    @ObservationIgnored private var pending: [UUID: Scope] = [:]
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
        pending[ticket] = scope
        var totals = rows[scope] ?? .init()
        totals.add(\.attempted); totals.add(\.pending)
        rows[scope] = totals
        return ticket
    }

    /// Exactly once; tickets removed by reset or prior finish cannot mutate
    /// another profile's current observation.
    package func finish(_ ticket: UUID?, completion: ModelUsageCompletion, sample: ModelUsageSample) {
        guard let ticket, let scope = pending.removeValue(forKey: ticket), var totals = rows[scope] else { return }
        if totals.pending > 0 { totals.pending -= 1 }
        switch completion {
        case .completed: totals.add(\.completed)
        case .failed: totals.add(\.failed)
        case .cancelled: totals.add(\.cancelled)
        }
        totals.capture(sample.inputTokens, known: \.inputTokens, unknown: \.unknownInput)
        totals.capture(sample.outputTokens, known: \.outputTokens, unknown: \.unknownOutput)
        totals.capture(sample.totalTokens, known: \.totalTokens, unknown: \.unknownTotal)
        totals.capture(sample.reasoningTokens, known: \.reasoningTokens, unknown: \.unknownReasoning)
        // No API charge for installed local Ollama. Electricity/time not
        // estimated here. A cloud free-tier acknowledgement or subscription
        // is not a provider-reported monetary charge, thus unknown.
        if provider != .ollama { totals.add(\.unknownCost) }
        rows[scope] = totals
    }

    package var summaries: [ObservedUsageRow] {
        rows.map { .init(contour: $0.key.contour, module: $0.key.module, totals: $0.value) }
            .sorted { $0.id < $1.id }
    }
    package func reset() { rows.removeAll(); pending.removeAll(); dropped = false }
}
