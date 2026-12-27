import Foundation
import MainCore
@testable import MainApp
import Testing

struct InterruptionDetectorTests {
    private func warmup(_ meter: inout InterruptionDetector) {
        for _ in 0..<4 { meter.observe(rms: 0.001, seconds: 0.08) }
    }

    @Test func requiresSustainedSignalAndConfidentSpeechInSameWindow() {
        var meter = InterruptionDetector()
        warmup(&meter)
        for _ in 0..<4 { meter.observe(rms: 0.020, seconds: 0.08) }
        // Energy alone is not a detection. A weak/missing speech class fails.
        let weak = meter.speech(confidence: 0.60, start: 0.30, duration: 0.32)
        #expect(!weak)
        let unrelated = meter.speech(confidence: 0.95, start: 0, duration: 0.30)
        #expect(!unrelated)
        let speech = meter.speech(confidence: 0.90, start: 0.31, duration: 0.32)
        #expect(speech)
        let repeated = meter.speech(confidence: 1.0, start: 0.31, duration: 0.32)
        #expect(!repeated)
    }

    @Test func isolatedNoiseNeverMeetsEnergyRequirementEvenIfMisclassified() {
        var meter = InterruptionDetector()
        warmup(&meter)
        for _ in 0..<3 {
            meter.observe(rms: 0.5, seconds: 0.05)
            meter.observe(rms: 0.001, seconds: 0.15)
        }
        let result = meter.speech(confidence: 0.99, start: 0.31, duration: 0.60)
        #expect(!result)
    }

    @Test func steadyBackgroundAndMalformedOrStaleClassifierResultsNeverTrigger() {
        var background = InterruptionDetector()
        for _ in 0..<100 { background.observe(rms: 0.02, seconds: 0.10) }
        let steady = background.speech(confidence: 0.98, start: 9.0, duration: 0.9)
        #expect(!steady)
        var meter = InterruptionDetector()
        warmup(&meter)
        meter.observe(rms: .nan, seconds: 0.3)
        meter.observe(rms: 0.8, seconds: .infinity)
        meter.observe(rms: 0.1, seconds: 0.3)
        let malformed = meter.speech(confidence: .nan, start: 0.32, duration: 0.30)
        #expect(!malformed)
        let future = meter.speech(confidence: 0.99, start: 10, duration: 0.3)
        #expect(!future)
        for _ in 0..<20 { meter.observe(rms: 0.001, seconds: 0.10) }
        let stale = meter.speech(confidence: 0.99, start: 0.32, duration: 0.30)
        #expect(!stale)
    }

    @Test func recognizedWordsRejectNoiseAndPlaybackEcho() {
        var meter = InterruptionDetector()
        warmup(&meter)
        for _ in 0..<4 { meter.observe(rms: 0.04, seconds: 0.08) }
        let noise = meter.recognized("...", during: "Сегодня прекрасная погода", start: 0.31, duration: 0.32)
        let echo = meter.recognized("прекрасная погода", during: "Сегодня прекрасная погода", start: 0.31, duration: 0.32)
        let user = meter.recognized("подожди секунду", during: "Сегодня прекрасная погода", start: 0.31, duration: 0.32)
        #expect(!noise && !echo && user)
    }

    @Test func recognizedWordsRequireRecentEnergyAndRejectShortHallucination() {
        var meter = InterruptionDetector()
        warmup(&meter)
        let silence = meter.recognized("подожди", during: "Ответ", start: 0.1, duration: 0.2)
        for _ in 0..<4 { meter.observe(rms: 0.04, seconds: 0.08) }
        let short = meter.recognized("а", during: "Ответ", start: 0.31, duration: 0.32)
        let stale = meter.recognized("послушай меня", during: "Ответ", start: 0.01, duration: 0.20)
        #expect(!silence && !short && !stale)
    }

}

@MainActor private final class InterruptionTestInput: DictationInput {
    var detectsPauses = false
    private var continuation: CheckedContinuation<String, Error>?
    private(set) var started = false
    var text = "Новая реплика"
    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
        try await withCheckedThrowingContinuation {
            continuation = $0
            self.started = true
            started()
        }
    }
    func finish() {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: text)
    }
    func cancel() {
        let pending = continuation
        continuation = nil
        pending?.resume(throwing: CancellationError())
    }
}

@MainActor private final class InterruptionTestOutput: SpeechOutput {
    var speaking = false
    private(set) var stops = 0
    var completed: (@MainActor () -> Void)?
    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws {
        speaking = true
        completed = finished
    }
    func stop() { speaking = false; stops += 1 }
}

@MainActor private final class InterruptionTestMeter: InterruptionInput {
    var trigger: (@MainActor @Sendable () -> Void)?
    var failure: (@MainActor @Sendable () -> Void)?
    private(set) var started = false
    private(set) var cancelled = false
    var unavailable = false
    var unavailableIssue = VoiceError.speechDetection
    var failureWasClassifier = false
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void,
               failed: @escaping @MainActor @Sendable () -> Void) async throws {
        if unavailable { throw unavailableIssue }
        started = true
        trigger = triggered
        failure = failed
    }
    func cancel() { cancelled = true }
    func stop() async { cancel() }
}

@MainActor private final class InterruptionTestProvider: AIProvider {
    let capabilities = Capabilities(mode: .local, model: "synthetic interruption", problem: nil)
    private(set) var requests = 0
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests += 1
        emit("Продолжаю длинный ответ.")
    }
}

@MainActor struct VoiceInterruptionTests {
    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @Test func optInInterruptionStopsPlaybackAndLeavesReviewDraft() async throws {
        let suite = "voice.interruption." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), first = InterruptionTestInput(), next = InterruptionTestInput()
        let output = InterruptionTestOutput()
        var inputs = [first, next]
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() },
                                 output: output, makeMeter: { meter })
        let main = Client(voice: voice)
        var sends = 0
        voice.onSend = { sends += 1 }
        voice.onBargeIn = { voice.begin(in: main.chat, conversationMode: voice.conversational, reviewBeforeSend: true) }
        #expect(!voice.voiceInterruptionEnabled)
        voice.voiceInterruptionEnabled = true
        voice.begin(in: main.chat, conversationMode: true)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .idle }
        #expect(sends == 1)
        main.chat.draft = ""
        voice.speak("Продолжаю")
        try await wait { voice.monitoringInterruption }
        #expect(meter.started && output.speaking)
        meter.trigger?()
        try await wait { next.started && voice.phase == .recording }
        #expect(meter.cancelled && !output.speaking && !voice.monitoringInterruption)
        #expect(next.detectsPauses && voice.conversational && voice.reviewRequired)
        next.finish()
        try await wait { voice.phase == .idle && voice.preview }
        #expect(main.chat.draft == "Новая реплика")
        #expect(sends == 1 && voice.conversational && voice.reviewRequired)
        voice.stop()
        voice.onBargeIn = nil
        voice.onSend = nil
    }

    @Test func actualClientCallbackCreatesDraftAndDoesNotSubmit() async throws {
        let suite = "voice.client.interruption." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), first = InterruptionTestInput(), next = InterruptionTestInput(), resumed = InterruptionTestInput()
        let output = InterruptionTestOutput(), provider = InterruptionTestProvider()
        var inputs = [first, next, resumed]
        let voice = VoiceSession(defaults: defaults, makeInput: { inputs.removeFirst() },
                                 output: output, makeMeter: { meter })
        let main = Client(voice: voice)
        main.chat.reset(to: provider)
        main.foreground = { true }
        voice.voiceInterruptionEnabled = true
        main.listenAgain()
        try await wait { first.started }
        first.finish()
        try await wait { voice.monitoringInterruption }
        #expect(output.speaking && provider.requests == 1)
        meter.trigger?()
        #expect(!output.speaking)
        try await wait { next.started && voice.phase == .recording }
        next.finish()
        try await wait { voice.preview && voice.phase == .idle }
        #expect(main.chat.draft == "Новая реплика" && provider.requests == 1)
        #expect(voice.conversational && voice.reviewRequired && !voice.monitoringInterruption)
        main.chat.draft = "Проверенная реплика"
        main.sendOrFinish()
        try await wait { voice.phase == .speaking && provider.requests == 2 }
        #expect(voice.conversational && !voice.reviewRequired)
        output.completed?()
        try await wait { resumed.started && voice.phase == .recording }
        #expect(resumed.detectsPauses && voice.conversational && provider.requests == 2)
        main.interrupt()
    }

    @Test(arguments: [VoiceError.speechDetection, .language, .languageAssets, .languageFormat])
    func unavailableSpeechClassifierKeepsManualInterruptUsable(issue: VoiceError) async throws {
        let suite = "voice.classifier.unavailable." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = InterruptionTestInput(), meter = InterruptionTestMeter(), output = InterruptionTestOutput()
        let voice = VoiceSession(defaults: defaults, makeInput: { first }, output: output, makeMeter: { meter })
        let main = Client(voice: voice)
        meter.unavailable = true
        meter.unavailableIssue = issue
        var interrupted = false
        voice.onSend = {}
        voice.onBargeIn = { interrupted = true }
        voice.voiceInterruptionEnabled = true
        voice.begin(in: main.chat, conversationMode: true)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .idle }
        voice.speak("Длинный ответ")
        try await wait { voice.notice == issue.interruptionUnavailableNotice }
        #expect(output.speaking && voice.conversational && !voice.monitoringInterruption && !voice.preparingInterruption)
        #expect(meter.cancelled && !meter.started)
        voice.interruptSpeaking()
        #expect(!output.speaking && interrupted)
        voice.stop()
    }

    @Test func runtimeClassifierFailureStopsOnlyAutomaticMonitor() async throws {
        let suite = "voice.classifier.runtime-failure." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = InterruptionTestInput(), meter = InterruptionTestMeter(), output = InterruptionTestOutput()
        let voice = VoiceSession(defaults: defaults, makeInput: { first }, output: output, makeMeter: { meter })
        let main = Client(voice: voice)
        voice.onSend = {}
        voice.onBargeIn = {}
        voice.voiceInterruptionEnabled = true
        voice.begin(in: main.chat, conversationMode: true)
        try await wait { first.started }
        first.finish()
        try await wait { voice.phase == .idle }
        voice.speak("Длинный ответ")
        try await wait { voice.monitoringInterruption }
        meter.failureWasClassifier = true
        meter.failure?()
        #expect(output.speaking && voice.conversational && !voice.monitoringInterruption && meter.cancelled)
        #expect(voice.notice == VoiceError.speechDetection.rawValue)
        voice.stop()
    }

    @Test func manualInterruptionStopsEvenWithoutOptIn() async throws {
        let suite = "voice.manual.interruption." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), input = InterruptionTestInput(), output = InterruptionTestOutput()
        let voice = VoiceSession(defaults: defaults, makeInput: { input }, output: output, makeMeter: { meter })
        var listened = false
        voice.onBargeIn = { listened = true }
        // Ordinary playback must not open the microphone without a gesture.
        voice.speak("Длинный ответ")
        #expect(output.speaking && !voice.monitoringInterruption && !meter.started)
        voice.interruptSpeaking()
        // Stop is synchronous: neither device acquisition nor the next turn
        // is allowed to hold the audible output open.
        #expect(!output.speaking && listened && voice.phase == .idle)
        voice.microphoneEnabled = false
        listened = false
        voice.speak("Повтор")
        voice.interruptSpeaking()
        #expect(!output.speaking && !listened && !meter.started)
    }

    @Test func enabledDetectorDoesNotStartForOrdinaryPlayback() async throws {
        let suite = "voice.ordinary.playback." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), output = InterruptionTestOutput()
        let voice = VoiceSession(defaults: defaults, output: output, makeMeter: { meter })
        voice.onBargeIn = {}
        voice.voiceInterruptionEnabled = true
        voice.speak("Ответ вне разговора")
        try await Task.sleep(for: .milliseconds(30))
        #expect(output.speaking && !meter.started && !voice.monitoringInterruption && !voice.preparingInterruption)
        voice.stop()
    }

    @Test func stoppedSessionIgnoresLateMeterTriggerAndCompletion() async throws {
        let suite = "voice.stop.interruption." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), input = InterruptionTestInput(), output = InterruptionTestOutput()
        let voice = VoiceSession(defaults: defaults, makeInput: { input }, output: output, makeMeter: { meter })
        let main = Client(voice: voice)
        var interrupted = false, autoListen = false
        voice.onSend = {}
        voice.onBargeIn = { interrupted = true }
        voice.onListen = { autoListen = true }
        voice.voiceInterruptionEnabled = true
        voice.begin(in: main.chat, conversationMode: true)
        try await wait { input.started }
        input.finish()
        try await wait { voice.phase == .idle }
        voice.speak("Проверка отмены")
        try await wait { meter.started }
        voice.stop()
        meter.trigger?()
        output.completed?()
        #expect(meter.cancelled && !voice.monitoringInterruption)
        #expect(!interrupted && !autoListen && voice.phase == .idle)
    }
}
