import AppKit
import AVFoundation
import Speech
import CoreMedia
import os

@MainActor final class MacDictation: DictationInput {
    var detectsPauses = false
    private var capture: MicrophoneCapture?
    private var analyzer: SpeechAnalyzer?

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices
    }

    static var foreground: Bool {
        // A test helper or headless launch may not have an NSApplication yet.
        // Fail closed; do not initialize AppKit just to test visibility.
        guard let app = NSApp else { return false }
        return app.isActive && app.keyWindow?.isVisible == true && app.keyWindow?.isMiniaturized == false
    }

    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            throw VoiceError.bundle
        }
        // A synthesis voice is not a recognition model. Resolve the local
        // language assets before asking for microphone permission, and
        // recheck foreground after awaiting resource discovery.
        let dictation = try await RussianDictation()
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            // A grant can arrive much later, after a window or context change.
            // Never open the device from the permission callback.
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            throw granted ? VoiceError.retry : VoiceError.permission
        default: throw VoiceError.permission
        }
        try Task.checkCancellation()
        analyzer = dictation.analyzer
        try await dictation.analyzer.prepareToAnalyze(in: dictation.format)
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        let microphone = MicrophoneCapture(format: dictation.format, detectsPauses: detectsPauses)
        capture = microphone
        let stream = try await microphone.start(device: device)
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        started()
        defer { analyzer = nil }
        return try await dictation.transcribe(stream)
    }

    func finish() { capture?.stop() }

    func cancel() {
        capture?.stop()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    func drain() async {
        await capture?.drain()
    }
}

// Use the installed on-device dictation model. No server recognizer or automatic download.
struct RussianDictation {
    let analyzer: SpeechAnalyzer
    let format: AVAudioFormat
    private let transcriber: DictationTranscriber

    init(progressive: Bool = false) async throws {
        let supported = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ru-RU"))
        let installed = await DictationTranscriber.installedLocales
        let locale = try Self.checkedLocale(supported: supported, installed: installed)
        try Task.checkCancellation()
        let module = DictationTranscriber(locale: locale, preset: progressive ? .progressiveShortDictation : .longDictation)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw VoiceError.languageFormat
        }
        self.format = format
        transcriber = module
        analyzer = SpeechAnalyzer(modules: [module])
    }

    /// Pure classification of the Apple platform's supported/installed
    /// locale results. No download, TCC prompt or microphone access.
    static func checkedLocale(supported: Locale?, installed: [Locale]) throws -> Locale {
        guard let supported else { throw VoiceError.language }
        guard installed.contains(supported) else { throw VoiceError.languageAssets }
        return supported
    }

    static func frame(_ sample: CMSampleBuffer, format: AVAudioFormat) throws -> AnalyzerInput {
        AnalyzerInput(buffer: try pcm(sample, format: format))
    }

    static func pcm(_ sample: CMSampleBuffer, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, let description = sample.formatDescription else { throw VoiceError.input }
        let source = AVAudioFormat(cmAudioFormatDescription: description)
        guard source.sampleRate == format.sampleRate, source.commonFormat == format.commonFormat,
              source.channelCount == format.channelCount,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            throw VoiceError.input
        }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
            into: buffer.mutableAudioBufferList) == noErr else { throw VoiceError.input }
        return buffer
    }

    /// No transcript is retained by this playback-only monitor. Emit only
    /// local partial/final words and their audio range for interruption gating.
    func monitor(_ audio: AsyncThrowingStream<AnalyzerInput, Error>,
                 result: @escaping @Sendable (String, Double, Double, Bool) -> Void) async throws {
        async let analysis: Void = {
            do {
                if let end = try await analyzer.analyzeSequence(audio) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else { await analyzer.cancelAndFinishNow() }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }()
        do {
            for try await item in transcriber.results {
                try Task.checkCancellation()
                result(String(item.text.characters), CMTimeGetSeconds(item.range.start), CMTimeGetSeconds(item.range.duration), item.isFinal)
            }
            try await analysis
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    func transcribe(_ audio: AsyncThrowingStream<AnalyzerInput, Error>) async throws -> String {
        async let transcript = transcriber.results.reduce(into: "") { text, result in
            text += String(result.text.characters)
        }
        do {
            if let end = try await analyzer.analyzeSequence(audio) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                throw VoiceError.silence
            }
            return try await transcript
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

// Only enabled by the foreground conversation gesture. Count audio duration,
// independent of callback frequency. No audio is stored by this detector.
struct PhraseEnd {
    private var voiced = 0.0
    private var quiet = 0.0
    private var elapsed = 0.0
    mutating func process(rms: Double, seconds: Double) -> Bool {
        elapsed += seconds
        if rms >= 0.012 {
            voiced += seconds
            quiet = 0
        } else { quiet += seconds }
        return voiced >= 0.16 ? quiet >= 1.15 : elapsed >= 9
    }

    mutating func process(_ pcm: AVAudioPCMBuffer) throws -> Bool {
        let n = Int(pcm.frameLength)
        let step = pcm.stride
        var energy = 0.0
        for i in 0..<n {
            let value: Double
            if let samples = pcm.int16ChannelData { value = Double(samples[0][i * step]) / 32768 }
            else if let samples = pcm.floatChannelData { value = Double(samples[0][i * step]) }
            else if let samples = pcm.int32ChannelData { value = Double(samples[0][i * step]) / 2147483648 }
            else { throw VoiceError.input }
            energy += value * value
        }
        return process(rms: sqrt(energy / Double(n)), seconds: Double(n) / pcm.format.sampleRate)
    }
}

// One session per turn. Configuration, blocking start/stop and sample callbacks
// all run on the same serial queue. Only the stop flag crosses queues.
private final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.main.microphone", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let format: AVAudioFormat
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
    private var observers: [NSObjectProtocol] = []

    private var endpoint: PhraseEnd?
    init(format: AVAudioFormat, detectsPauses: Bool) {
        self.format = format
        endpoint = detectsPauses ? PhraseEnd() : nil
    }

    func start(device: String) async throws -> AsyncThrowingStream<AnalyzerInput, Error> {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let chosen = device.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: device)
                    guard let chosen, chosen.hasMediaType(.audio), chosen.isConnected,
                          !stopped.withLock({ $0 }) else { throw VoiceError.input }
                    let input = try AVCaptureDeviceInput(device: chosen)
                    let output = AVCaptureAudioDataOutput()
                    output.audioSettings = format.settings
                    output.setSampleBufferDelegate(self, queue: queue)
                    guard session.canAddInput(input) else { throw VoiceError.input }
                    session.addInput(input)
                    guard session.canAddOutput(output) else { throw VoiceError.input }
                    session.addOutput(output)
                    observe(AVCaptureSession.runtimeErrorNotification, from: session)
                    observe(AVCaptureSession.wasInterruptedNotification, from: session)
                    observe(AVCaptureDevice.wasDisconnectedNotification, from: chosen)
                    guard !stopped.withLock({ $0 }) else { throw CancellationError() }
                    session.startRunning()
                    guard session.isRunning else { throw VoiceError.input }
                    continuation.resume(returning: audio.stream)
                } catch {
                    stop(error: .input)
                    continuation.resume(throwing: VoiceError.input)
                }
            }
        }
    }

    private func observe(_ event: Notification.Name, from object: AnyObject) {
        observers.append(NotificationCenter.default.addObserver(forName: event, object: object, queue: nil) {
            [weak self] _ in self?.stop(error: .input)
        })
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped.withLock({ $0 }) else { return }
        do {
            let pcm = try RussianDictation.pcm(sample, format: format)
            let end = try endpoint?.process(pcm) == true
            if case .dropped = audio.continuation.yield(AnalyzerInput(buffer: pcm)) { stop(error: .input) }
            if end { stop() }
        } catch { stop(error: .input) }
    }

    func drain() async {
        // stop() marks capture cancelled immediately, but the platform's
        // stopRunning call blocks on its dedicated serial queue. A new
        // capture must wait until that queue has released the device.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    func stop(error: VoiceError? = nil) {
        let alreadyStopped = stopped.withLock { flag in
            defer { flag = true }
            return flag
        }
        guard !alreadyStopped else { return }
        queue.async { [self] in
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            // Also stop interrupted sessions, which could otherwise resume automatically.
            session.stopRunning()
            audio.continuation.finish(throwing: error)
        }
    }
}
