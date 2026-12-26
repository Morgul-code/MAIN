import AppKit
import AVFoundation
import Speech
import os

@MainActor final class MacDictation: DictationInput {
    private var capture: MicrophoneCapture?
    private var analyzer: SpeechAnalyzer?

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices
    }

    static var foreground: Bool {
        NSApp.isActive && NSApp.keyWindow?.isVisible == true && NSApp.keyWindow?.isMiniaturized == false
    }

    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            throw VoiceError.bundle
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            // A grant can arrive much later, after a window or context change.
            // Never open the device from the permission callback.
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            throw granted ? VoiceError.retry : VoiceError.permission
        default: throw VoiceError.permission
        }
        let dictation = try await RussianDictation()
        try Task.checkCancellation()
        analyzer = dictation.analyzer
        try await dictation.analyzer.prepareToAnalyze(in: dictation.format)
        try Task.checkCancellation()
        guard Self.foreground else { throw CancellationError() }
        let microphone = MicrophoneCapture(format: dictation.format)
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
}

// Use the installed on-device dictation model. No server recognizer or automatic download.
struct RussianDictation {
    let analyzer: SpeechAnalyzer
    let format: AVAudioFormat
    private let transcriber: DictationTranscriber

    init() async throws {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ru-RU")),
              await DictationTranscriber.installedLocales.contains(locale) else { throw VoiceError.language }
        let module = DictationTranscriber(locale: locale, preset: .longDictation)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw VoiceError.language
        }
        self.format = format
        transcriber = module
        analyzer = SpeechAnalyzer(modules: [module])
    }

    static func frame(_ sample: CMSampleBuffer, format: AVAudioFormat) throws -> AnalyzerInput {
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
        return AnalyzerInput(buffer: buffer)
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

// One session per gesture. Configuration, blocking start/stop and sample callbacks
// all run on the same serial queue. Only the stop flag crosses queues.
private final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.main.microphone", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let format: AVAudioFormat
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
    private var observers: [NSObjectProtocol] = []

    init(format: AVAudioFormat) { self.format = format }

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
            let frame = try RussianDictation.frame(sample, format: format)
            if case .dropped = audio.continuation.yield(frame) { stop(error: .input) }
        } catch { stop(error: .input) }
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
