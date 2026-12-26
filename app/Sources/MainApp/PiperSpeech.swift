import AVFoundation
import CryptoKit
import Foundation

// Optional, explicitly installed runtime next to MAIN.app. Only PCM crosses
// stdout, speech is passed on stdin and never appears in arguments or logs.
enum PiperRenderer {
    static var directory: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".local/m42-piper")
    }
    static let model = "ru_RU-denis-medium.onnx"
    static var installed: Bool {
        FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("bin/python").path)
            && FileManager.default.fileExists(atPath: directory.appendingPathComponent(model).path)
    }

    @concurrent static func render(_ text: String, speed: Double, at root: URL = directory,
                                   receive: @MainActor @Sendable (Data) throws -> Void) async throws {
        for (file, hash) in [
            (model, "879bc365cb14d1380e3f5ed6044162ccf54c99f6161871569b7f830aec3ce841"),
            (model + ".json", "5891b94580ae739a8cdc5d17591db6800333f85164d13599aca893883d99b9eb")
        ] {
            let data = try Data(contentsOf: root.appendingPathComponent(file), options: .mappedIfSafe)
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash else { throw VoiceError.voice }
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", #"(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal "/dev/null"))"#,
            root.appendingPathComponent("bin/python").path, "-I", "-B", "-c",
            "import onnxruntime,runpy; onnxruntime.disable_telemetry_events(); runpy.run_module('piper',run_name='__main__')",
            "-m", root.appendingPathComponent(model).path, "--output-raw",
            "--length-scale", String(1 / min(1.4, max(0.6, speed))), "--sentence-silence", "0.18"]
        process.currentDirectoryURL = root
        process.environment = ["PATH": "/usr/bin:/bin", "LC_CTYPE": "UTF-8", "HOME": root.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(90))
            if process.isRunning { process.terminate() }
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            // Bound sentence length and write independently of the reader to
            // avoid filling both pipes on long answers.
            let writer = Task.detached {
                let handle = input.fileHandleForWriting
                _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
                defer { try? handle.close() }
                for line in text.split(whereSeparator: \.isNewline) {
                    var rest = line
                    while !rest.isEmpty {
                        let head = rest.prefix(350)
                        let boundary = rest.count > 350 ? head.lastIndex(of: " ") ?? head.endIndex : head.endIndex
                        let end = boundary == rest.startIndex ? head.endIndex : boundary
                        try handle.write(contentsOf: Data((rest[..<end] + "\n").utf8))
                        rest = rest[end...].drop(while: \.isWhitespace)
                    }
                }
            }
            defer { writer.cancel() }
            var count = 0
            while let data = try output.fileHandleForReading.read(upToCount: 32768), !data.isEmpty {
                try Task.checkCancellation()
                count += data.count
                guard count <= 32_000_000, data.count.isMultiple(of: 2) else { throw VoiceError.voice }
                try await receive(data)
            }
            try await writer.value
            process.waitUntilExit()
            guard process.terminationStatus == 0, count > 0 else { throw VoiceError.voice }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

@MainActor final class PiperSpeech {
    private var task: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!

    func start(_ text: String, speed: Double, started: @escaping @MainActor () -> Void,
               finished: @escaping @MainActor () -> Void, failed: @escaping @MainActor (Bool) -> Void) {
        stop()
        task = Task { [self] in
            do {
                try await PiperRenderer.render(text, speed: speed) { [weak self] data in
                    try Task.checkCancellation()
                    guard let self else { throw CancellationError() }
                    if node == nil {
                        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
                        engine.attach(player)
                        engine.connect(player, to: engine.mainMixerNode, format: format)
                        try engine.start()
                        self.engine = engine
                        node = player
                        player.play()
                        started()
                    }
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(data.count / 2)),
                          let samples = buffer.floatChannelData?[0] else { throw VoiceError.voice }
                    buffer.frameLength = buffer.frameCapacity
                    data.withUnsafeBytes { bytes in
                        for i in 0..<Int(buffer.frameLength) {
                            samples[i] = Float(bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768
                        }
                    }
                    node?.scheduleBuffer(buffer)
                }
                try Task.checkCancellation()
                guard let node, let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else { throw VoiceError.voice }
                tail.frameLength = 1
                tail.floatChannelData?[0][0] = 0
                let id = ObjectIdentifier(node)
                node.scheduleBuffer(tail, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let active = self.node, ObjectIdentifier(active) == id else { return }
                        self.stop()
                        finished()
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let began = node != nil
                stop()
                failed(began)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        node?.stop()
        node = nil
        engine?.stop()
        engine = nil
    }
}
