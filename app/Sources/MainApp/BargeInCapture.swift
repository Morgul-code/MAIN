import AppKit
import AVFoundation
import os

@MainActor protocol InterruptionInput: AnyObject, Sendable {
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void,
               failed: @escaping @MainActor @Sendable () -> Void) async throws
    /// Cancellation marks the capture stopped immediately; completion waits
    /// for the serial capture queue to release the input device.
    func cancel()
    func stop() async
}

/// Only a foreground, explicitly enabled voice conversation creates this
/// object. Audio is reduced to an energy level immediately; it never enters
/// SpeechAnalyzer, a file, or a request. No permission prompts here.
final class BargeInCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.main.interruption.level", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                       sampleRate: 16_000, channels: 1, interleaved: true)!
    private var detector = InterruptionDetector()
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
            if detector.process(rms: sqrt(energy / Double(n)), seconds: Double(n) / actual.sampleRate) {
                finish(failed: false)
            }
        } catch { finish(failed: true) }
    }

    private func finish(failed: Bool) {
        let first = stopped.withLock { flag in
            if flag { return false }
            flag = true
            return true
        }
        guard first else { return }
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
