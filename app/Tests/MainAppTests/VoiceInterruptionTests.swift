import Foundation
import MainCore
@testable import MainApp
import Testing

struct InterruptionDetectorTests {
    // Evaluate the mutating call before Swift Testing's assertion macro.
    private func expectSample(_ meter: inout InterruptionDetector, rms: Double, seconds: Double, expected: Bool) {
        let actual = meter.process(rms: rms, seconds: seconds)
        #expect(actual == expected, "RMS \(rms), frame duration \(seconds)")
    }

    @Test func requiresSustainedSignalAfterWarmup() {
        var meter = InterruptionDetector()
        expectSample(&meter, rms: 0.001, seconds: 0.12, expected: false)
        expectSample(&meter, rms: 0.001, seconds: 0.12, expected: false)
        // A quiet real utterance is below the former fixed 0.035 threshold.
        expectSample(&meter, rms: 0.017, seconds: 0.08, expected: false)
        expectSample(&meter, rms: 0.001, seconds: 0.03, expected: false)
        expectSample(&meter, rms: 0.018, seconds: 0.11, expected: true)
        expectSample(&meter, rms: 0.1, seconds: 0.5, expected: false)
    }

    @Test func isolatedNoiseDoesNotTrigger() {
        var meter = InterruptionDetector()
        for _ in 0..<4 { expectSample(&meter, rms: 0.002, seconds: 0.08, expected: false) }
        for _ in 0..<10 {
            expectSample(&meter, rms: 0.2, seconds: 0.05, expected: false)
            expectSample(&meter, rms: 0.002, seconds: 0.12, expected: false)
        }
    }

    @Test func quietAndMalformedSamplesNeverTrigger() {
        var meter = InterruptionDetector()
        for _ in 0..<100 {
            expectSample(&meter, rms: 0.02, seconds: 0.1, expected: false)
        }
        expectSample(&meter, rms: .nan, seconds: 0.3, expected: false)
        expectSample(&meter, rms: 0.8, seconds: .infinity, expected: false)
    }
}

@MainActor private final class InterruptionTestInput: DictationInput {
    var detectsPauses = false
    private var continuation: CheckedContinuation<String, Error>?
    private(set) var started = false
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
        pending?.resume(returning: "Новая реплика")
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
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void,
               failed: @escaping @MainActor @Sendable () -> Void) async throws {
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
        voice.onBargeIn = { voice.begin(in: main.chat, reviewBeforeSend: true) }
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
        #expect(next.detectsPauses && !voice.conversational)
        next.finish()
        try await wait { voice.phase == .idle && voice.preview }
        #expect(main.chat.draft == "Новая реплика")
        #expect(sends == 1)
        voice.stop()
        voice.onBargeIn = nil
        voice.onSend = nil
    }

    @Test func actualClientCallbackCreatesDraftAndDoesNotSubmit() async throws {
        let suite = "voice.client.interruption." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meter = InterruptionTestMeter(), first = InterruptionTestInput(), next = InterruptionTestInput()
        let output = InterruptionTestOutput(), provider = InterruptionTestProvider()
        var inputs = [first, next]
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
        #expect(!voice.conversational && !voice.monitoringInterruption)
        main.interrupt()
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
