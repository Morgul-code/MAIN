import AVFoundation
import Foundation
import Speech
import Testing
@testable import MainApp
@testable import MainCore

struct M5BenchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M5_WAV"] != nil))
    func syntheticFiles() async throws {
        let dir = URL(filePath: try #require(ProcessInfo.processInfo.environment["MAIN_M5_WAV"]))
        for index in 0..<12 {
            let path = dir.appendingPathComponent(String(format: "%02d.wav", index))
            let start = ContinuousClock.now
            let dictation = try await RussianDictation()
            try await dictation.analyzer.prepareToAnalyze(in: dictation.format)
            let asset = AVURLAsset(url: path)
            let reader = try AVAssetReader(asset: asset)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let output = AVAssetReaderTrackOutput(track: try #require(tracks.first),
                                                  outputSettings: dictation.format.settings)
            reader.add(output)
            try reader.start()
            let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
            while let sample = output.copyNextSampleBuffer() {
                audio.continuation.yield(try RussianDictation.frame(sample, format: dictation.format))
            }
            try #require(reader.status == .completed)
            audio.continuation.finish()
            let result = try await dictation.transcribe(audio.stream)
            let elapsed = start.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            print("MAIN_STT\t\(index)\t\(ms)\t\(result)")
        }
    }

    // Run only from a build without a sibling runtime, with port 11438 idle.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M5_ABSENT"] == "1"))
    func missingRuntime() async throws {
        let provider = LocalProvider()
        await #expect(throws: Failure.localMissing) { try await provider.check() }
        try #require(!Runtime.shared.installed)
        await #expect(throws: Failure.localMissing) { try await Runtime.shared.start() }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M5_CATALOG"] == "1"))
    func catalog() async throws {
        let provider = LocalProvider()
        try await provider.check()
        #expect(provider.installed == [.compact])
        for model in [LocalProvider.Model.balanced, .large] {
            provider.choose(model)
            await #expect(throws: Failure.localMissing) { try await provider.check() }
        }
    }
}
