import AVFoundation
import Foundation
import Speech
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
        let recognized = try await dictation.transcribe(audio.stream).lowercased()
        #expect(recognized.contains("погода"))
        #expect(recognized.contains("завтра"))
    }
}
