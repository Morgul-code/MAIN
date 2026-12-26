import AppKit
import AVFoundation
import SoundAnalysis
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
}

extension InterruptionInput {
    var failureWasClassifier: Bool { false }
}

/// Only a foreground, explicitly enabled voice conversation creates this
/// object. Short PCM windows are classified locally using macOS SoundAnalysis;
/// nothing enters transcription, a recording file or a network request. No
/// permission prompts here; an unavailable speech classifier fails closed.
final class BargeInCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, SNResultsObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.main.interruption.level", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let classifierFailed = OSAllocatedUnfairLock(initialState: false)
    @MainActor var failureWasClassifier: Bool {
        classifierFailed.withLock { $0 } && MacDictation.foreground && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                       sampleRate: 16_000, channels: 1, interleaved: true)!
    private var detector = InterruptionDetector()
    private var soundRequest: SNClassifySoundRequest?
    private var soundAnalyzer: SNAudioStreamAnalyzer?
    private var soundFormat: AVAudioFormat?
    private var speechLabel: String?
    private var framePosition: AVAudioFramePosition = 0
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    let chosen = device.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: device)
                    guard let chosen, chosen.hasMediaType(.audio), chosen.isConnected,
                          !stopped.withLock({ $0 }) else { throw VoiceError.input }
                    trigger = triggered
                    failure = failed
                    // This is the documented built-in classifier, not the
                    // SpeechDetector module whose result sequence reports only
                    // errors. Validate the label against the installed classifier.
                    soundRequest = try Self.makeSpeechRequest()
                    speechLabel = soundRequest?.knownClassifications.first { $0.lowercased() == "speech" }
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
            // The input's hardware format can differ from audioSettings,
            // especially for Bluetooth microphones. Energy measurement does
            // not need conversion to the dictation model's exact format.
            guard let description = sample.formatDescription else { throw VoiceError.input }
            let actual = AVAudioFormat(cmAudioFormatDescription: description)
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
            if soundAnalyzer == nil {
                guard let soundRequest else { throw VoiceError.speechDetection }
                let analyzer = SNAudioStreamAnalyzer(format: actual)
                do { try analyzer.add(soundRequest, withObserver: self) }
                catch { throw VoiceError.speechDetection }
                soundAnalyzer = analyzer
                soundFormat = actual
            }
            // A mid-stream device/format change invalidates this analyzer's
            // audio clock. Stop instead of mixing incomparable time ranges.
            guard soundFormat?.isEqual(actual) == true, !stopped.withLock({ $0 }) else { throw VoiceError.input }
            soundAnalyzer?.analyze(buffer, atAudioFramePosition: framePosition)
            framePosition += AVAudioFramePosition(n)
        } catch { finish(failed: true, classifier: error as? VoiceError == .speechDetection) }
    }

    /// Native-only test may create this request without opening a microphone.
    static func makeSpeechRequest() throws -> SNClassifySoundRequest {
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            guard request.knownClassifications.contains(where: { $0.lowercased() == "speech" }) else {
                throw VoiceError.speechDetection
            }
            // Apple recommends a one-second starting window for its built-in
            // classifier. Check the installed model's constraint before setting
            // it; a different unsupported model must not trigger by RMS alone.
            let desired = CMTime(seconds: 1.0, preferredTimescale: 1000)
            let supportsDesired: Bool
            switch request.windowDurationConstraint {
            case .durationRange(let range):
                supportsDesired = CMTimeCompare(desired, range.start) >= 0 && CMTimeCompare(desired, CMTimeRangeGetEnd(range)) <= 0
            case .enumeratedDurations(let durations):
                supportsDesired = durations.contains { CMTimeCompare($0, desired) == 0 }
            @unknown default: supportsDesired = false
            }
            if supportsDesired { request.windowDuration = desired }
            guard (0.5...1.5).contains(CMTimeGetSeconds(request.windowDuration)) else { throw VoiceError.speechDetection }
            request.overlapFactor = 0.5
            return request
        } catch { throw VoiceError.speechDetection }
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let classification = result as? SNClassificationResult else { return }
        // Read immutable primitive values before hopping to the capture queue;
        // never retain or share the framework's audio/classification objects.
        let confidence = classification.classifications.first(where: { $0.identifier.lowercased() == "speech" })?.confidence ?? 0
        let start = CMTimeGetSeconds(classification.timeRange.start)
        let duration = CMTimeGetSeconds(classification.timeRange.duration)
        queue.async { [weak self] in
            guard let self, !stopped.withLock({ $0 }), speechLabel != nil else { return }
            if detector.speech(confidence: confidence, start: start, duration: duration) { finish(failed: false) }
        }
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) { finish(failed: true, classifier: true) }
    func requestDidComplete(_ request: any SNRequest) {
        // The stream is supposed to be active throughout speech playback.
        // An unexpected classifier termination must not enable an RMS fallback.
        finish(failed: true, classifier: true)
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
        soundAnalyzer?.removeAllRequests()
        soundAnalyzer = nil
        soundRequest = nil
        soundFormat = nil
        speechLabel = nil
        if session.isRunning { session.stopRunning() }
    }

    @MainActor func cancel() {
        stopped.withLock { $0 = true }
        queue.async { [self] in shutDown() }
    }

    @MainActor func stop() async {
        cancel()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }
}

extension BargeInCapture: InterruptionInput {}
