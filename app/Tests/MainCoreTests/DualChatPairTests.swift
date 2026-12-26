import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class PairRecordingProvider: AIProvider {
    let identity: String
    var captured: [[Turn]] = []
    var response: String
    var suspended = false
    init(_ identity: String) {
        self.identity = identity
        response = "Независимый анализ \(identity)"
    }
    var capabilities: Capabilities { .init(mode: .local, model: identity, problem: nil) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        captured.append(messages)
        if suspended { try await Task.sleep(for: .seconds(30)) }
        try Task.checkCancellation()
        emit(response)
    }
}

@MainActor private final class PairGeminiHTTP: Transport {
    let model: GeminiProbe.Model
    var requests: [URLRequest] = []
    init(model: GeminiProbe.Model) { self.model = model }
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        return Reply(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": model.rawValue,
            "candidates": [["finishReason": "STOP",
                            "content": ["role": "model", "parts": [["text": "Синтетический независимый ответ"]]]]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

@MainActor struct DualChatPairTests {
    private func fixtures() -> DualChatPair {
        DualChatPair(factory: { PairRecordingProvider($0.rawValue) })
    }

    private func recorder(_ lane: DualChatLane) throws -> PairRecordingProvider {
        try #require(lane.dialogue.provider as? PairRecordingProvider)
    }

    @Test func productionProvidersAreDistinctEvenForSameModel() throws {
        let pair = DualChatPair()
        #expect(pair.left.dialogue !== pair.right.dialogue)
        #expect(pair.left.dialogue.conversationID != pair.right.dialogue.conversationID)
        #expect(pair.left.local?.model == .compact && pair.right.gemini?.model == .lite)
        #expect(pair.right.choose(.compact))
        let a = try #require(pair.left.local)
        let b = try #require(pair.right.local)
        #expect(a !== b)
        #expect(pair.right.choose(.geminiFlash))
        #expect(pair.right.gemini?.model == .flash)
        #expect(pair.left.local?.model == .compact)
    }

    @Test func modelSwitchPreservesPerLaneHistoryAndDraft() async throws {
        let pair = fixtures()
        let first = pair.left.dialogue
        pair.left.dialogue.draft = "Придумай структуру синтетического теста."
        let sent = try #require(try pair.left.send())
        await sent.value
        pair.left.dialogue.draft = "Черновик первого разработчика"
        #expect(pair.left.choose(.balanced))
        #expect(pair.left.dialogue !== first && pair.left.dialogue.exchanges.isEmpty && !pair.left.dialogue.hasDraft)
        pair.left.dialogue.draft = "Черновик второй модели"
        #expect(pair.left.choose(.compact))
        #expect(pair.left.dialogue === first)
        #expect(pair.left.dialogue.exchanges.count == 1)
        #expect(pair.left.dialogue.draft == "Черновик первого разработчика")
        #expect(pair.right.dialogue.exchanges.isEmpty && !pair.right.dialogue.hasDraft)
        #expect(pair.left.choose(.balanced))
        #expect(pair.left.dialogue.draft == "Черновик второй модели")
    }

    @Test func selectedAnswerTransfersOnlyToDraftAndRequiresExplicitSend() async throws {
        let pair = fixtures()
        let a = try recorder(pair.left)
        let b = try recorder(pair.right)
        a.response = "Предложение A: индексируй тестовый массив."
        pair.left.dialogue.draft = "Синтетический маркер A_ONLY_123"
        let first = try #require(try pair.left.send())
        await first.value
        pair.right.dialogue.draft = "Синтетический маркер B_ONLY_456"
        let second = try #require(try pair.right.send())
        await second.value
        pair.right.dialogue.draft = "Мой отдельный вопрос"
        let item = try #require(pair.left.dialogue.exchanges.last)
        try pair.transfer(from: pair.left, answerID: item.id)
        #expect(pair.right.dialogue.draft.hasPrefix("Мой отдельный вопрос"))
        #expect(pair.right.dialogue.draft.contains("> Предложение A"))
        #expect(!pair.right.dialogue.draft.contains("A_ONLY_123"))
        #expect(pair.right.dialogue.exchanges.count == 1)
        #expect(a.captured.count == 1 && b.captured.count == 1)
        let third = try #require(try pair.right.send())
        await third.value
        let sent = try #require(b.captured.last)
        #expect(sent.last?.content.contains("Предложение A") == true)
        #expect(sent.contains { $0.content.contains("B_ONLY_456") })
        #expect(!sent.contains { $0.content.contains("A_ONLY_123") })
        #expect(a.captured.count == 1 && b.captured.count == 2)
    }

    @Test func invalidLocalAndOverlongTransfersNeverOverwrite() async throws {
        let pair = fixtures()
        pair.left.dialogue.localReply("Искусственный запрос", "Локальный скрытый результат")
        let local = try #require(pair.left.dialogue.exchanges.last)
        #expect(throws: DualChatPair.TransferIssue.unsupported) { try pair.transfer(from: pair.left, answerID: local.id) }
        #expect(pair.right.dialogue.draft.isEmpty)
        pair.left.dialogue.draft = "Синтетический вопрос"
        let first = try #require(try pair.left.send())
        await first.value
        let answer = try #require(pair.left.dialogue.exchanges.last)
        pair.right.dialogue.draft = String(repeating: "x", count: 3900)
        let before = pair.right.dialogue.draft
        #expect(throws: DualChatPair.TransferIssue.tooLong) { try pair.transfer(from: pair.left, answerID: answer.id) }
        #expect(pair.right.dialogue.draft == before)
    }

    @Test func localOperationsDoNotCallAnyModel() throws {
        let pair = fixtures()
        let provider = try recorder(pair.left)
        pair.left.dialogue.draft = "Создай задачу тестовой проверки"
        #expect(try pair.left.send() == nil)
        #expect(provider.captured.isEmpty)
        #expect(pair.left.dialogue.exchanges.last?.localOperation == true)
        #expect(pair.right.dialogue.exchanges.isEmpty)
    }

    @Test func sharedGeminiConsentAndIndependentContexts() async throws {
        var transports: [DualChatModel: [PairGeminiHTTP]] = [:]
        let pair = DualChatPair(factory: { selected in
            if selected.isCloud {
                let model: GeminiProbe.Model = selected == .geminiLite ? .lite : .flash
                let transport = PairGeminiHTTP(model: model)
                transports[selected, default: []].append(transport)
                let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
                provider.choose(model)
                return provider
            }
            return PairRecordingProvider(selected.rawValue)
        })
        #expect(pair.left.choose(.geminiFlash))
        let flash = try #require(transports[.geminiFlash]?.first)
        let lite = try #require(transports[.geminiLite]?.first)
        let fake = "fixture-" + UUID().uuidString
        try pair.configureGemini(fake)
        #expect(pair.hasGeminiKey && !pair.geminiConfirmed)
        #expect(pair.left.gemini?.hasKey == true && pair.right.gemini?.hasKey == true)
        pair.left.dialogue.draft = "Синтетический вопрос A"
        pair.right.dialogue.draft = "Синтетический вопрос B"
        #expect(throws: Failure.geminiBudget) { try pair.left.send() }
        #expect(throws: Failure.geminiBudget) { try pair.right.send() }
        #expect(flash.requests.isEmpty && lite.requests.isEmpty)
        pair.allowGeminiFree(true)
        #expect(pair.left.gemini?.confirmed == true && pair.right.gemini?.confirmed == true)
        let taskA = try #require(try pair.left.send())
        await taskA.value
        #expect(flash.requests.count == 1 && lite.requests.isEmpty)
        #expect(flash.requests[0].url?.path.contains(GeminiProbe.Model.flash.rawValue) == true)
        let taskB = try #require(try pair.right.send())
        await taskB.value
        #expect(flash.requests.count == 1 && lite.requests.count == 1)
        #expect(lite.requests[0].url?.path.contains(GeminiProbe.Model.lite.rawValue) == true)
        let requestBody = String(decoding: try #require(lite.requests[0].httpBody), as: UTF8.self)
        #expect(!requestBody.contains(fake))
        #expect(!requestBody.contains("Синтетический вопрос A"))
        #expect(pair.left.gemini?.sessionID != pair.right.gemini?.sessionID)
        #expect(pair.right.choose(.geminiFlash))
        let sameModel = try #require(transports[.geminiFlash]?.last)
        #expect(sameModel !== flash)
        #expect(pair.right.gemini?.hasKey == true && pair.right.gemini?.confirmed == true)
        #expect(pair.right.gemini?.sessionID != pair.left.gemini?.sessionID)
        pair.right.dialogue.draft = "Третий независимый вопрос"
        let taskC = try #require(try pair.right.send())
        await taskC.value
        #expect(sameModel.requests.count == 1 && flash.requests.count == 1)
        let thirdBody = String(decoding: try #require(sameModel.requests[0].httpBody), as: UTF8.self)
        #expect(!thirdBody.contains("Синтетический вопрос A") && !thirdBody.contains("Синтетический вопрос B"))
        pair.right.dialogue.draft = "Черновик для отзыва"
        let provider = try #require(pair.right.gemini)
        let prepared = try pair.right.dialogue.prepareGemini()
        try pair.right.dialogue.approveGemini(prepared)
        #expect(provider.isApproved(prepared))
        pair.allowGeminiFree(false)
        #expect(pair.left.gemini?.confirmed == false && pair.right.gemini?.confirmed == false)
        #expect(!provider.isApproved(prepared))
        #expect(pair.right.dialogue.draft == "Черновик для отзыва")
        pair.allowGeminiFree(true)
        #expect(!provider.isApproved(prepared))
        #expect(pair.right.choose(.geminiLite))
        #expect(pair.right.dialogue.exchanges.first?.prompt == "Синтетический вопрос B")
        #expect(pair.right.gemini?.confirmed == true)
    }

    @Test func accountReplacementRequiresExplicitResetAndPreservesLocalDraft() throws {
        let pair = DualChatPair()
        pair.left.dialogue.draft = "Локальный черновик"
        let first = "fixture-" + UUID().uuidString
        let second = "fixture-" + UUID().uuidString
        try pair.configureGemini(first)
        pair.allowGeminiFree(true)
        let previousProvider = try #require(pair.right.gemini)
        let previousID = previousProvider.sessionID
        pair.right.dialogue.draft = "Облачный черновик"
        #expect(throws: Failure.denied) { try pair.configureGemini(second) }
        #expect(pair.right.dialogue.draft == "Облачный черновик")
        #expect(previousProvider.sessionID == previousID)
        pair.resetGemini()
        #expect(pair.left.dialogue.draft == "Локальный черновик")
        #expect(pair.right.dialogue.draft.isEmpty)
        #expect(pair.right.gemini?.hasKey == false)
        #expect(!pair.hasGeminiKey && !pair.geminiConfirmed)
        #expect(previousProvider.hasKey == false && previousProvider.confirmed == false)
        try pair.configureGemini(second)
        #expect(pair.right.gemini?.sessionID != previousID)
        #expect(pair.right.gemini?.confirmed == false)
    }

    @Test func revokingCloudConsentLeavesAnIndependentLocalRequestOngoing() async throws {
        let pair = fixtures()
        let provider = try recorder(pair.left)
        provider.suspended = true
        pair.left.dialogue.draft = "Синтетический запрос"
        let running = try #require(try pair.left.send())
        #expect(pair.left.dialogue.streaming)
        pair.allowGeminiFree(false)
        #expect(pair.left.dialogue.streaming)
        pair.left.stop()
        await running.value
    }

    @Test func inFlightLaneCannotSwitchAndStopDoesNotCancelOtherLane() async throws {
        let pair = fixtures()
        let a = try recorder(pair.left)
        let b = try recorder(pair.right)
        a.suspended = true
        b.suspended = true
        pair.left.dialogue.draft = "Вопрос A"
        pair.right.dialogue.draft = "Вопрос B"
        let ta = try #require(try pair.left.send())
        let tb = try #require(try pair.right.send())
        #expect(pair.left.dialogue.streaming && pair.right.dialogue.streaming)
        #expect(!pair.left.choose(.balanced))
        pair.left.stop()
        #expect(!pair.left.dialogue.streaming && pair.right.dialogue.streaming)
        pair.stopAll()
        await ta.value
        await tb.value
        #expect(!pair.right.dialogue.streaming)
        #expect(pair.left.dialogue.exchanges.first?.prompt == "Вопрос A")
        #expect(pair.right.dialogue.exchanges.first?.prompt == "Вопрос B")
    }
}
