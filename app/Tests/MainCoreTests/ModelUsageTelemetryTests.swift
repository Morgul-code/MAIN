import Foundation
import Testing
@testable import MainCore

@MainActor struct ModelUsageTelemetryTests {
    @Test func exactParserRejectsBooleansStringsNegativeFractionalAndContradictoryTotals() {
        let local = ModelUsageSample.ollama(Data(#"{"prompt_eval_count":24,"eval_count":7}"#.utf8))
        #expect(local == .init(inputTokens: 24, outputTokens: 7, totalTokens: 31))
        let bad = ModelUsageSample.ollama(Data(#"{"prompt_eval_count":true,"eval_count":"2"}"#.utf8))
        #expect(bad == .init())
        let gemini = ModelUsageSample.gemini(Data(#"{"usageMetadata":{"promptTokenCount":15,"candidatesTokenCount":5,"thoughtsTokenCount":3,"totalTokenCount":23}}"#.utf8))
        #expect(gemini == .init(inputTokens: 15, outputTokens: 5, totalTokens: 23, reasoningTokens: 3))
        let invalid = ModelUsageSample.gemini(Data(#"{"usageMetadata":{"promptTokenCount":-1,"candidatesTokenCount":1.5,"thoughtsTokenCount":5,"totalTokenCount":2}}"#.utf8))
        #expect(invalid == .init(reasoningTokens: 5))
        let plan = ModelUsageSample.chatGPTPlan(Data(#"{"response":{"usage":{"input_tokens":11,"output_tokens":10,"total_tokens":21,"output_tokens_details":{"reasoning_tokens":8}}}}"#.utf8))
        #expect(plan == .init(inputTokens: 11, outputTokens: 10, totalTokens: 21, reasoningTokens: 8))
        #expect(ModelUsageSample.chatGPTPlan(Data(#"{"response":{"usage":{"total_tokens":9}}}"#.utf8)) == .init(totalTokens: 9))
    }

    @Test func onceOnlyScopeAndProfileResetMaintainHonestUnknowns() throws {
        let meter = ModelUsageTelemetry(provider: .gemini)
        let a = meter.begin(.chat), b = meter.begin(.memory)
        meter.setContour(.engineering)
        let c = meter.begin(.chat)
        meter.finish(b, completion: .failed, sample: .init())
        meter.finish(c, completion: .cancelled, sample: .init(totalTokens: 30))
        meter.finish(a, completion: .completed, sample: .init(inputTokens: 3, outputTokens: 2, totalTokens: 5))
        meter.finish(a, completion: .completed, sample: .init(inputTokens: 9000))
        let chat = try #require(meter.summaries.first { $0.module == .chat })
        #expect(chat.contour == .personal && chat.totals.attempted == 1 && chat.totals.completed == 1 &&
            chat.totals.totalTokens == 5 && chat.totals.unknownCost == 1 && chat.totals.pending == 0)
        let memory = try #require(meter.summaries.first { $0.module == .memory })
        #expect(memory.totals.failed == 1 && memory.totals.unknownInput == 1 && memory.totals.unknownTotal == 1)
        let engineering = try #require(meter.summaries.first { $0.contour == .engineering })
        #expect(engineering.module == .engineering && engineering.totals.cancelled == 1 &&
            engineering.totals.totalTokens == 30 && engineering.totals.unknownOutput == 1)
        let late = meter.begin(.other); meter.reset()
        meter.finish(late, completion: .completed, sample: .init(inputTokens: 9))
        #expect(meter.summaries.isEmpty)
    }
    @Test func durableUTCPeriodsSeparateProviderContourAndUnknownCounts() throws {
        let clock = ISO8601DateFormatter()
        let jan = try #require(clock.date(from: "2026-01-31T23:59:00Z"))
        let feb = try #require(clock.date(from: "2026-02-01T00:01:00Z"))
        let febEnd = feb.addingTimeInterval(86_400)
        var ledger = DurableProviderUsage()
        try ledger.record(provider: .gemini, contour: .personal, module: .chat,
            completion: .completed, sample: .init(inputTokens: 7, totalTokens: 9), started: jan, settled: feb)
        try ledger.record(provider: .chatGPTPlan, contour: .personal, module: .memory,
            completion: .failed, sample: .init(), started: feb, settled: feb)
        try ledger.record(provider: .ollama, contour: .engineering, module: .engineering,
            completion: .cancelled, sample: .init(inputTokens: 1, outputTokens: 2, totalTokens: 3), started: febEnd, settled: febEnd)
        let reopened = try JSONDecoder().decode(DurableProviderUsage.self, from: JSONEncoder().encode(ledger))
        try reopened.validate()
        #expect(reopened == ledger)
        let today = reopened.summaries(at: febEnd)
        #expect(today.count == 1 && today.first?.totals.totalTokens == 3 && today.first?.totals.unknownCost == 0)
        let month = reopened.summaries(at: febEnd, monthly: true)
        #expect(month.count == 2)
        #expect(month.first { $0.provider == .chatGPTPlan }?.totals.unknownCost == 1)
        #expect(month.first { $0.provider == .chatGPTPlan }?.totals.unknownTotal == 1)
        #expect(reopened.summaries(at: jan).first?.totals.unknownOutput == 1)
        #expect(throws: DurableProviderUsageIssue.self) {
            try ledger.record(provider: .gemini, contour: .personal, module: .chat,
                completion: .completed, sample: .init(), started: jan, settled: jan)
        }
        let later = febEnd.addingTimeInterval(94 * 86_400)
        try ledger.record(provider: .ollama, contour: .personal, module: .chat,
            completion: .completed, sample: .init(), started: later, settled: later)
        #expect(ledger.summaries(at: febEnd, monthly: true).isEmpty)
    }

    @Test func sinkCapturedAtBeginExactlyOnceAndResetDiscardsLateSettlement() {
        let meter = ModelUsageTelemetry(provider: .gemini)
        var first = 0, second = 0
        meter.bindPersistence { { _, _, _, _, _, _ in first += 1; return true } }
        let a = meter.begin(.chat)
        meter.bindPersistence { { _, _, _, _, _, _ in second += 1; return false } }
        let b = meter.begin(.memory)
        meter.finish(a, completion: .completed, sample: .init(inputTokens: 1))
        meter.finish(a, completion: .completed, sample: .init(inputTokens: 2))
        meter.finish(b, completion: .failed, sample: .init())
        #expect(first == 1 && second == 1 && meter.persistenceDropped)
        let c = meter.begin(.chat)
        meter.reset()
        meter.finish(c, completion: .completed, sample: .init())
        #expect(first == 1 && second == 1 && !meter.persistenceDropped)
    }
}
