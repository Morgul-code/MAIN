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
}
