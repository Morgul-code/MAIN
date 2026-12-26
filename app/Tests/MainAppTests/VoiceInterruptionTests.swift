import Foundation
import MainCore
@testable import MainApp
import Testing

struct InterruptionDetectorTests {
    @Test func requiresSustainedSignalAfterWarmup() {
        var meter = InterruptionDetector()
        #expect(!meter.process(rms: 0.1, seconds: 0.2))
        #expect(!meter.process(rms: 0.1, seconds: 0.2))
        #expect(!meter.process(rms: 0.1, seconds: 0.15))
        #expect(!meter.process(rms: 0.001, seconds: 0.03))
        #expect(!meter.process(rms: 0.1, seconds: 0.15))
        #expect(meter.process(rms: 0.1, seconds: 0.15))
        #expect(!meter.process(rms: 0.1, seconds: 0.5))
    }

    @Test func quietAndMalformedSamplesNeverTrigger() {
        var meter = InterruptionDetector()
        for _ in 0..<100 {
            #expect(!meter.process(rms: 0.02, seconds: 0.1))
        }
        #expect(!meter.process(rms: .nan, seconds: 0.3))
        #expect(!meter.process(rms: 0.8, seconds: .infinity))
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
        try await wait { meter.started }
        #expect(voice.monitoringInterruption && output.speaking)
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
