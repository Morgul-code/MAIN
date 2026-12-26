import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore
@testable import MainApp

@MainActor private final class PairVoiceInput: DictationInput {
    var detectsPauses = false
    private(set) var started = false
    private(set) var draining = false
    private(set) var drained = false
    var holdRelease = false
    private var release: CheckedContinuation<Void, Never>?
    private var completion: CheckedContinuation<String, Error>?
    var text = "Синтетический вопрос"
    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
        try await withCheckedThrowingContinuation { pending in
            completion = pending; self.started = true; started()
        }
    }
    func finish() { let pending = completion; completion = nil; pending?.resume(returning: text) }
    func cancel() { let pending = completion; completion = nil; pending?.resume(throwing: CancellationError()) }
    func drain() async {
        draining = true
        if holdRelease { await withCheckedContinuation { release = $0 } }
        drained = true
    }
    func allowRelease() { holdRelease = false; let pending = release; release = nil; pending?.resume() }
}

@MainActor private final class PairVoiceOutput: SpeechOutput {
    private(set) var words: [String] = []
    private(set) var speaking = false
    var completion: (@MainActor () -> Void)?
    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws {
        words.append(text); speaking = true; completion = finished
    }
    func stop() { speaking = false }
}

@MainActor private final class PairVoiceProvider: AIProvider {
    var ready = true
    private(set) var requests = 0
    var failNext = false
    private let title: String
    init(_ title: String) { self.title = title }
    var capabilities: Capabilities { .init(mode: .local, model: title, problem: ready ? nil : .provider) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests += 1
        if failNext { failNext = false; throw Failure.offline }
        emit("Синтетический ответ " + title)
    }
}

@MainActor private final class PairVoiceForeground {
    var allowed = false
}

@MainActor private final class PairVoiceGeminiHTTP: Transport {
    private(set) var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let data = try JSONSerialization.data(withJSONObject: [
            "modelVersion": GeminiProbe.Model.lite.rawValue,
            "candidates": [["finishReason": "STOP", "content": ["role": "model", "parts": [["text": "Синтетический ответ."]]]]]
        ])
        return Reply(status: 200, body: data)
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}

@MainActor struct PairVoiceTests {
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test func dictationStaysInSelectedLaneAndMicCannotStartInAnotherLane() async throws {
        let suite = "pair.voice." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), second = PairVoiceInput(), output = PairVoiceOutput()
        let a = PairVoiceProvider("A"), b = PairVoiceProvider("B")
        let pair = DualChatPair(factory: { $0 == .compact ? a : b })
        var inputs = [first, second]
        let mainVoice = VoiceSession(defaults: defaults)
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: mainVoice, voice: voice, foreground: { true })
        controller.toggleDictation(in: pair.left)
        try await wait { first.started }
        #expect(controller.capturing(in: pair.left) && !controller.canUse(pair.right))
        controller.toggleDictation(in: pair.right)
        #expect(!second.started && controller.isActive(pair.left))
        controller.toggleDictation(in: pair.left)
        try await wait { voice.preview && voice.phase == .idle }
        #expect(pair.left.dialogue.draft == first.text && pair.right.dialogue.draft.isEmpty)
        #expect(a.requests == 0 && b.requests == 0)
        try controller.sendDraft(in: pair.left)
        try await wait { voice.phase == .speaking }
        #expect(a.requests == 1 && b.requests == 0 && output.words == ["Синтетический ответ A"])
        controller.stop()
        let late = output.completion
        late?()
        #expect(!output.speaking && !second.started && controller.activeLane == nil)
        controller.toggleDictation(in: pair.right)
        try await wait { second.started }
        second.finish()
        try await wait { voice.preview }
        #expect(pair.right.dialogue.draft == second.text && a.requests == 1 && b.requests == 0)
        controller.stop()
    }

    @Test func explicitConversationAutoSendsAndManualBargeInRequiresReview() async throws {
        let suite = "pair.voice.loop." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), second = PairVoiceInput(), resumed = PairVoiceInput(), output = PairVoiceOutput()
        let a = PairVoiceProvider("A"), b = PairVoiceProvider("B")
        let pair = DualChatPair(factory: { $0 == .compact ? a : b })
        var inputs = [first, second, resumed]
        let mainVoice = VoiceSession(defaults: defaults)
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: mainVoice, voice: voice, foreground: { true })
        // A disconnected lane may dictate to a draft, but cannot start an
        // automatic-send conversation until its provider permits requests.
        a.ready = false
        controller.startConversation(in: pair.left)
        await Task.yield()
        #expect(!first.started && a.requests == 0)
        a.ready = true
        controller.startConversation(in: pair.left)
        try await wait { first.started }
        #expect(voice.conversational && first.detectsPauses)
        first.finish()
        try await wait { voice.phase == .speaking }
        #expect(a.requests == 1 && b.requests == 0 && output.speaking)
        voice.interruptSpeaking()
        #expect(!output.speaking)
        try await wait { second.started }
        #expect(voice.conversational && voice.reviewRequired && second.detectsPauses)
        second.finish()
        try await wait { voice.preview && voice.phase == .idle }
        #expect(pair.left.dialogue.draft == second.text && a.requests == 1 && b.requests == 0)
        #expect(voice.conversational && voice.reviewRequired && !controller.canUse(pair.right))
        pair.left.dialogue.draft = "Проверенная реплика"
        try controller.sendDraft(in: pair.left)
        try await wait { voice.phase == .speaking && a.requests == 2 }
        #expect(voice.conversational && !voice.reviewRequired && b.requests == 0)
        output.completion?()
        try await wait { resumed.started && voice.phase == .recording }
        #expect(voice.conversational && resumed.detectsPauses && a.requests == 2 && b.requests == 0)
        controller.stop()
    }

    @Test func emptyInterruptedUtteranceLeavesConversationPausedWithoutSending() async throws {
        let suite = "pair.voice.empty.barge." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), empty = PairVoiceInput(), retry = PairVoiceInput(), output = PairVoiceOutput()
        empty.text = " "
        var inputs = [first, empty, retry]
        let provider = PairVoiceProvider("A"), pair = DualChatPair(factory: { _ in provider })
        let primary = VoiceSession(defaults: defaults)
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: primary, voice: voice, foreground: { true })
        controller.startConversation(in: pair.left)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .speaking }
        voice.interruptSpeaking()
        try await wait { empty.started }
        empty.finish()
        try await wait { voice.phase == .idle && voice.notice != nil }
        #expect(!retry.started && pair.left.dialogue.draft.isEmpty && provider.requests == 1)
        #expect(voice.conversational && voice.reviewRequired)
        controller.toggleDictation(in: pair.left)
        try await wait { retry.started }
        retry.finish()
        try await wait { voice.phase == .idle && voice.preview }
        #expect(pair.left.dialogue.draft == retry.text && voice.conversational && voice.reviewRequired && provider.requests == 1)
        controller.stop()
    }

    @Test func recognizedPrefixIsReviewDraftOnly() async throws {
        let suite = "pair.voice.prefix." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), continuation = PairVoiceInput(), output = PairVoiceOutput()
        continuation.text = "дополни ответ"
        let provider = PairVoiceProvider("A"), pair = DualChatPair(factory: { _ in provider })
        var inputs = [first, continuation]
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: VoiceSession(defaults: defaults), voice: voice, foreground: { true })
        controller.startConversation(in: pair.left)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .speaking }
        voice.interruptSpeaking(recognizedPrefix: "Подожди")
        try await wait { continuation.started }
        #expect(pair.left.dialogue.draft == "Подожди" && provider.requests == 1)
        continuation.finish()
        try await wait { voice.phase == .idle && voice.preview }
        #expect(pair.left.dialogue.draft == "Подожди дополни ответ" && provider.requests == 1)
        #expect(voice.conversational && voice.reviewRequired && pair.right.dialogue.draft.isEmpty)
        controller.stop()
    }

    @Test func failedProviderTurnPausesAndExplicitRetryResumes() async throws {
        let suite = "pair.voice.failed." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), next = PairVoiceInput(), output = PairVoiceOutput()
        let provider = PairVoiceProvider("A"), pair = DualChatPair(factory: { _ in provider })
        var inputs = [first, next]
        provider.failNext = true
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: VoiceSession(defaults: defaults), voice: voice, foreground: { true })
        controller.startConversation(in: pair.left)
        try await wait { first.started }
        first.finish()
        try await wait { provider.requests == 1 && voice.reviewRequired }
        #expect(voice.conversational && voice.phase == .idle && !next.started)
        #expect(pair.left.dialogue.draft == first.text)
        try controller.sendDraft(in: pair.left)
        try await wait { voice.phase == .speaking && provider.requests == 2 }
        output.completion?()
        try await wait { next.started }
        #expect(voice.conversational && pair.right.dialogue.exchanges.isEmpty)
        controller.stop()
    }

    @Test func spokenRateChangeStaysLocalInPairAndConversationContinues() async throws {
        let suite = "pair.voice.rate." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PairVoiceInput(), next = PairVoiceInput(), output = PairVoiceOutput()
        first.text = "Говори чуть быстрее"
        let provider = PairVoiceProvider("A"), pair = DualChatPair(factory: { _ in provider })
        var inputs = [first, next]
        let reference = VoiceSession(defaults: defaults), voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() }, output: output)
        let controller = PairVoiceController(referenceVoice: reference, voice: voice, foreground: { true })
        controller.startConversation(in: pair.left)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .speaking }
        #expect(voice.speed == 1.1 && reference.speed == 1.1 && provider.requests == 0)
        #expect(pair.left.dialogue.exchanges.last?.localOperation == true)
        output.completion?()
        try await wait { next.started }
        #expect(voice.conversational && pair.right.dialogue.exchanges.isEmpty)
        controller.stop()
    }

    @Test func geminiConversationRequiresItsOwnProviderConsent() async throws {
        let suite = "pair.voice.cloud." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = PairVoiceInput(), output = PairVoiceOutput(), local = PairVoiceProvider("A")
        let http = PairVoiceGeminiHTTP(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        let pair = DualChatPair(factory: { model in if model == .compact { return local }; return provider })
        let mainVoice = VoiceSession(defaults: defaults)
        let voice = VoiceSession(defaults: defaults, makeInput: { input }, output: output)
        let controller = PairVoiceController(referenceVoice: mainVoice, voice: voice, foreground: { true })
        try pair.configureGemini("fixture-pair-voice-key")
        controller.startConversation(in: pair.right)
        await Task.yield()
        #expect(!input.started && http.requests.isEmpty)
        pair.allowGeminiFree(true)
        controller.startConversation(in: pair.right)
        try await wait { input.started }
        input.finish()
        try await wait { voice.phase == .speaking }
        let request = try #require(http.requests.first)
        #expect(http.requests.count == 1 && request.url?.host == "generativelanguage.googleapis.com")
        #expect(local.requests == 0 && pair.left.dialogue.exchanges.isEmpty && output.speaking)
        controller.stop()
    }

    @Test func handoffWaitsForPrimaryAndPairDeviceRelease() async throws {
        let suite = "pair.voice.handoff." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let normalFirst = PairVoiceInput(), normalNext = PairVoiceInput(), pairInput = PairVoiceInput()
        normalFirst.holdRelease = true; pairInput.holdRelease = true
        var normalInputs = [normalFirst, normalNext]
        let mainVoice = VoiceSession(defaults: defaults, makeInput: { normalInputs.removeFirst() }, output: PairVoiceOutput())
        let provider = PairVoiceProvider("A"), pair = DualChatPair(factory: { _ in provider })
        let voice = VoiceSession(defaults: defaults, makeInput: { pairInput }, output: PairVoiceOutput())
        let controller = PairVoiceController(referenceVoice: mainVoice, voice: voice, foreground: { true })
        let normalChat = Dialogue(provider)
        mainVoice.begin(in: normalChat)
        try await wait { normalFirst.started }
        controller.toggleDictation(in: pair.left)
        try await wait { normalFirst.draining }
        #expect(!normalFirst.drained && !pairInput.started)
        normalFirst.allowRelease()
        try await wait { pairInput.started }
        #expect(normalFirst.drained && mainVoice.phase == .idle)
        controller.stop()
        try await wait { pairInput.draining }
        mainVoice.begin(in: normalChat)
        await Task.yield()
        #expect(!normalNext.started && !pairInput.drained)
        pairInput.allowRelease()
        try await wait { normalNext.started }
        #expect(pairInput.drained && controller.activeLane == nil)
        mainVoice.stop()
    }

    @Test func foregroundExitAndDisabledMicBlockNewCapture() async throws {
        let suite = "pair.voice.foreground." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = PairVoiceInput(), output = PairVoiceOutput(), provider = PairVoiceProvider("A")
        let pair = DualChatPair(factory: { _ in provider })
        let mainVoice = VoiceSession(defaults: defaults)
        let voice = VoiceSession(defaults: defaults, makeInput: { input }, output: output)
        let foreground = PairVoiceForeground()
        let controller = PairVoiceController(referenceVoice: mainVoice, voice: voice, foreground: { foreground.allowed })
        controller.toggleDictation(in: pair.left)
        await Task.yield()
        #expect(!input.started)
        foreground.allowed = true
        mainVoice.microphoneEnabled = false
        controller.toggleDictation(in: pair.left)
        await Task.yield()
        #expect(!input.started)
        mainVoice.microphoneEnabled = true
        controller.toggleDictation(in: pair.left)
        try await wait { input.started }
        foreground.allowed = false
        controller.stop()
        input.finish()
        await Task.yield()
        #expect(controller.activeLane == nil && voice.phase == .idle && pair.left.dialogue.draft.isEmpty && provider.requests == 0)
    }
}
