import AVFoundation
import Foundation
import Speech
import os
import MainCore
import Testing
@testable import MainApp

// Requires installed Russian system resources. File output only, no input
// device, TCC prompt, audible playback, network service or project profile.
struct SyntheticSpeechTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_TEST_RU_SPEECH"] == "1"))
    func localRussianVoice() async throws {
        let utterance = try MacSpeech.utterance("Синтетическая проверка голоса", voice: "", speed: 0.9)
        #expect(utterance.voice?.language.hasPrefix("ru-") == true)
        #expect(utterance.rate < AVSpeechUtteranceDefaultSpeechRate)
        let synthesizer = AVSpeechSynthesizer()
        let frames = AsyncStream<UInt32>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            frames.continuation.finish()
        }
        defer {
            timeout.cancel()
            synthesizer.stopSpeaking(at: .immediate)
        }
        synthesizer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                frames.continuation.finish()
                return
            }
            frames.continuation.yield(pcm.frameLength)
        }
        let count = await frames.stream.reduce(0, +)
        #expect(count > 1000)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_TEST_RU_SPEECH"] == "1"))
    func localRussianPCM() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: path) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Milena", "-o", path.path, "Сегодня отличная погода. Какой у нас план на завтра?"]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)

        let recognized = try await Self.recognize(path)
        #expect(recognized.contains("погода"))
        #expect(recognized.contains("завтра"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_TEST_RU_SPEECH"] == "1"))
    func progressiveLocalWordsWithoutMicrophone() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: path) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Milena", "-o", path.path, "Подожди секунду. Сегодня отличная погода."]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        let dictation = try await RussianDictation(progressive: true)
        try await dictation.analyzer.prepareToAnalyze(in: dictation.format)
        let asset = AVURLAsset(url: path)
        let reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let output = AVAssetReaderTrackOutput(track: try #require(tracks.first), outputSettings: dictation.format.settings)
        reader.add(output)
        try reader.start()
        let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        while let sample = output.copyNextSampleBuffer() {
            audio.continuation.yield(try RussianDictation.frame(sample, format: dictation.format))
        }
        try #require(reader.status == .completed)
        audio.continuation.finish()
        let recognized = OSAllocatedUnfairLock(initialState: [(String, Double, Double)]())
        try await dictation.monitor(audio.stream) { words, start, duration, _ in
            recognized.withLock { $0.append((words.lowercased(), start, duration)) }
        }
        let rows = recognized.withLock { $0 }
        #expect(rows.contains { $0.0.contains("подожди") && $0.1 >= 0 && $0.2 > 0 })
    }

    private static func recognize(_ path: URL) async throws -> String {
        let dictation = try await RussianDictation()
        try await dictation.analyzer.prepareToAnalyze(in: dictation.format)
        let asset = AVURLAsset(url: path)
        let reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: dictation.format.settings)
        reader.add(output)
        try reader.start()
        let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        while let sample = output.copyNextSampleBuffer() {
            audio.continuation.yield(try RussianDictation.frame(sample, format: dictation.format))
        }
        try #require(reader.status == .completed)
        audio.continuation.finish()
        return try await dictation.transcribe(audio.stream).lowercased()
    }

    // Opt in only with a pinned local model running and all three voices installed.
    // Substitute an audio file for the input device and a PCM sink for the speaker.
    @MainActor private final class FileInput: DictationInput {
        var detectsPauses = false
        var starts = 0

        func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
            starts += 1
            guard starts == 1 else { throw VoiceError.silence }
            started()
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
            defer { try? FileManager.default.removeItem(at: path) }
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", "Milena", "-o", path.path, "Какого цвета трава? Ответь одним словом."]
            try say.run()
            say.waitUntilExit()
            guard say.terminationStatus == 0 else { throw VoiceError.input }
            return try await SyntheticSpeechTests.recognize(path)
        }

        func finish() {}
        func cancel() {}
    }

    @MainActor private final class PCMSink: SpeechOutput {
        var bytes = [Int]()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".local/m42-piper")
        var task: Task<Void, Error>?

        func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws {
            task = Task {
                for option in PiperRenderer.Speaker.allCases {
                    var count = 0
                    try await PiperRenderer.render(text, speed: speed, speaker: option, at: root) { count += $0.count }
                    bytes.append(count)
                }
                finished()
            }
        }

        func stop() { task?.cancel() }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_TEST_M5_LOCAL"] == "1"))
    func localTurnThroughRealModels() async throws {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let input = FileInput(), sink = PCMSink()
        let voice = VoiceSession(defaults: UserDefaults(suiteName: suite)!, makeInput: { input }, output: sink)
        let client = Client(voice: voice)
        client.foreground = { true }
        try await client.local.check()
        client.listenAgain()
        for _ in 0..<900 where voice.conversational && sink.task == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let task = try #require(sink.task)
        try await task.value
        for _ in 0..<100 where !voice.reviewRequired { try await Task.sleep(for: .milliseconds(10)) }
        #expect(input.starts == 2 && input.detectsPauses && voice.conversational && voice.reviewRequired)
        client.interrupt()
        #expect(client.chat.exchanges.count == 1)
        let turn = try #require(client.chat.exchanges.first)
        #expect(turn.prompt.contains("трава") && turn.state == .complete && !turn.localOperation)
        #expect(sink.bytes.count == 3 && sink.bytes.allSatisfy { $0 > 1000 })
    }
}
