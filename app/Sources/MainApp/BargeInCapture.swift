import AppKit
import AVFoundation
import Speech
import CoreMedia
import os

@MainActor protocol InterruptionInput: AnyObject, Sendable {
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void,
               failed: @escaping @MainActor @Sendable () -> Void) async throws
    /// Cancellation marks the capture stopped immediately; completion waits
    /// for the serial capture queue to release the input device.
    func cancel()
    func stop() async
    /// True only when the classifier itself failed while the device and
    /// foreground authorization are still valid. Capture/permission loss
    /// must stop the conversation, not just automatic interruption.
    var failureWasClassifier: Bool { get }
    func setPlaybackText(_ text: String)
    func takeDetectedPhrase() -> String?
}

extension InterruptionInput {
    var failureWasClassifier: Bool { false }
    func setPlaybackText(_ text: String) {}
    func takeDetectedPhrase() -> String? { nil }
}

/// Only a foreground, explicitly enabled voice conversation creates this
/// object. The installed local DictationTranscriber evaluates progressive
/// words, with energy coincidence and a conservative playback-echo check.
/// No recording file, transcript archive, model request or permission prompt.
/// An unavailable local speech model fails closed to manual interruption.
final class BargeInCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.main.interruption.level", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let classifierFailed = OSAllocatedUnfairLock(initialState: false)
    private let detectedPhrase = OSAllocatedUnfairLock<String?>(initialState: nil)
    @MainActor func takeDetectedPhrase() -> String? {
        detectedPhrase.withLock { phrase in defer { phrase = nil }; return phrase }
    }
    @MainActor var failureWasClassifier: Bool {
        classifierFailed.withLock { $0 } && MacDictation.foreground && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    private var format: AVAudioFormat?
    private var detector = InterruptionDetector()
    private var playbackText = ""
    private let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
    @MainActor private var analysisTask: Task<Void, Never>?
    @MainActor private var recognizer: RussianDictation?

    @MainActor func setPlaybackText(_ text: String) {
        queue.async { [self] in playbackText = text }
    }
    private var observers: [NSObjectProtocol] = []
    private var trigger: (@MainActor @Sendable () -> Void)?
    private var failure: (@MainActor @Sendable () -> Void)?

    @MainActor func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void,
                          failed: @escaping @MainActor @Sendable () -> Void) async throws {
        try Task.checkCancellation()
        guard MacDictation.foreground,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw VoiceError.permission
        }
        let local: RussianDictation
        do {
            local = try await RussianDictation(progressive: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as VoiceError where issue.isRecognitionResourceIssue {
            throw issue
        } catch {
            throw VoiceError.speechDetection
        }
        do {
            try await local.analyzer.prepareToAnalyze(in: local.format)
            try Task.checkCancellation()
        } catch {
            await local.analyzer.cancelAndFinishNow()
            if error is CancellationError { throw CancellationError() }
            throw VoiceError.speechDetection
        }
        guard MacDictation.foreground, !stopped.withLock({ $0 }) else {
            await local.analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
        recognizer = local
        let stream = audio.stream
        analysisTask = Task { [weak self] in
            do {
                try await local.monitor(stream) { [weak self] text, start, duration, isFinal in
                    self?.queue.async { [weak self] in
                        guard let self, !stopped.withLock({ $0 }) else { return }
                        if detector.recognized(text, during: playbackText, start: start, duration: duration, isFinal: isFinal) {
                            detectedPhrase.withLock { $0 = String(text.prefix(500)) }
                            finish(failed: false)
                        }
                    }
                }
                if !Task.isCancelled { self?.finish(failed: true, classifier: true) }
            } catch {
                if !Task.isCancelled { self?.finish(failed: true, classifier: true) }
            }
        }
        let captureFormat = local.format
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    let chosen = device.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: device)
                    guard let chosen, chosen.hasMediaType(.audio), chosen.isConnected,
                          !stopped.withLock({ $0 }) else { throw VoiceError.input }
                    trigger = triggered
                    failure = failed
                    format = captureFormat
                    let input = try AVCaptureDeviceInput(device: chosen)
                    let output = AVCaptureAudioDataOutput()
                    output.audioSettings = captureFormat.settings
                    output.setSampleBufferDelegate(self, queue: queue)
                    guard session.canAddInput(input) else { throw VoiceError.input }
                    session.addInput(input)
                    guard session.canAddOutput(output) else { throw VoiceError.input }
                    session.addOutput(output)
                    observe(AVCaptureSession.runtimeErrorNotification, from: session)
                    observe(AVCaptureSession.wasInterruptedNotification, from: session)
                    observe(AVCaptureDevice.wasDisconnectedNotification, from: chosen)
                    // Stop the meter if the foreground window disappears.
                    observe(NSApplication.willResignActiveNotification, from: nil)
                    observe(NSWindow.didResignKeyNotification, from: nil)
                    guard !stopped.withLock({ $0 }) else { throw CancellationError() }
                    session.startRunning()
                    guard session.isRunning, !stopped.withLock({ $0 }) else { throw CancellationError() }
                    continuation.resume()
                } catch {
                    stopped.withLock { $0 = true }
                    shutDown()
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        guard MacDictation.foreground else { cancel(); throw CancellationError() }
    }

    private func observe(_ event: Notification.Name, from object: AnyObject?) {
        observers.append(NotificationCenter.default.addObserver(forName: event, object: object, queue: nil) {
            [weak self] _ in self?.finish(failed: true)
        })
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped.withLock({ $0 }) else { return }
        do {
            guard let actual = format else { throw VoiceError.input }
            let buffer = try RussianDictation.pcm(sample, format: actual)
            let n = Int(buffer.frameLength)
            guard n > 0, actual.sampleRate > 0, actual.channelCount > 0 else { throw VoiceError.input }
            var energy = 0.0
            let step = buffer.stride
            for i in 0..<n {
                let x: Double
                if let samples = buffer.int16ChannelData { x = Double(samples[0][i * step]) / 32768 }
                else if let samples = buffer.floatChannelData { x = Double(samples[0][i * step]) }
                else if let samples = buffer.int32ChannelData { x = Double(samples[0][i * step]) / 2147483648 }
                else { throw VoiceError.input }
                energy += x * x
            }
            detector.observe(rms: min(1, sqrt(energy / Double(n))), seconds: Double(n) / actual.sampleRate)
            if case .dropped = audio.continuation.yield(AnalyzerInput(buffer: buffer)) {
                finish(failed: true, classifier: true)
            }
        } catch { finish(failed: true) }
    }

    private func finish(failed: Bool, classifier: Bool = false) {
        let first = stopped.withLock { flag in
            if flag { return false }
            flag = true
            return true
        }
        guard first else { return }
        classifierFailed.withLock { $0 = classifier }
        queue.async { [self] in
            let callback = failed ? failure : trigger
            // Stop audible playback without waiting for the blocking hardware
            // shutdown. VoiceSession drains this queue before any new capture.
            Task { @MainActor in callback?() }
            shutDown()
        }
    }

    private func shutDown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        trigger = nil
        failure = nil
        audio.continuation.finish()
        playbackText = ""
        format = nil
        if session.isRunning { session.stopRunning() }
    }

    @MainActor func cancel() {
        stopped.withLock { $0 = true }
        detectedPhrase.withLock { $0 = nil }
        analysisTask?.cancel()
        if let recognizer { Task { await recognizer.analyzer.cancelAndFinishNow() } }
        queue.async { [self] in shutDown() }
    }

    @MainActor func stop() async {
        cancel()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
        await analysisTask?.value
        analysisTask = nil
        recognizer = nil
    }
}

extension BargeInCapture: InterruptionInput {}
