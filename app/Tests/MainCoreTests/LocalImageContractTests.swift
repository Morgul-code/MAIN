import Foundation
import Testing
@testable import MainCore

@MainActor private final class FakeLocalImageRunner: LocalImageRunning {
    var commands: [LocalImageCommand] = []
    var results: [Int32]
    var cancelOnRun: Int?
    init(_ results: [Int32], cancelOnRun: Int? = nil) { self.results = results; self.cancelOnRun = cancelOnRun }
    func run(_ command: LocalImageCommand) async throws -> Int32 {
        commands.append(command)
        if commands.count == cancelOnRun { withUnsafeCurrentTask { $0?.cancel() } }
        return results.removeFirst()
    }
}

@MainActor struct LocalImageContractTests {
    private var home: URL { URL(fileURLWithPath: "/Users/fixture") }
    private var root: URL { home.appendingPathComponent("Library/Application Support/MAIN/ImagePreview-v1") }

    @Test func fixedArgumentsAndPrivateStdin() throws {
        let prompt = "--model https://not-a-model.invalid; $(whoami)"
        let request = try LocalImageRequest(prompt, seed: 7)
        let job = URL(fileURLWithPath: "/tmp/job-fixture")
        let render = LocalImageCommand.render(request, root: root, job: job, home: home)
        #expect(render.stdin == Data(prompt.utf8))
        #expect(!render.arguments.joined().contains(prompt))
        #expect(render.arguments.suffix(19).contains("--no-exif"))
        #expect(render.arguments.contains("--low-ram") && render.arguments.contains("--base-model"))
        #expect(render.arguments.contains(LocalImageCommand.module) && render.arguments.contains("512"))
        #expect(render.arguments.contains(job.appendingPathComponent("render.png").path))
        #expect(render.environment["HF_HUB_OFFLINE"] == "1" && render.environment["TRANSFORMERS_OFFLINE"] == "1")
        #expect(render.environment["HOME"] == job.path && render.environment["HF_TOKEN"] == nil && render.environment["HTTP_PROXY"] == nil)
        #expect(LocalImageCommand.profile.contains("(deny network*)") && LocalImageCommand.profile.contains("(deny process-exec"))
        #expect(LocalImageCommand.sandbox.path == "/usr/bin/sandbox-exec")
        let probe = LocalImageCommand.check(root: root, job: job, home: home)
        #expect(probe.stdin.isEmpty && probe.arguments.contains(LocalImageCommand.probe))
        #expect(!probe.arguments.contains(LocalImageCommand.module))
        #expect(throws: LocalImageIssue.prompt) { try LocalImageRequest(String(repeating: "a", count: 1001)) }
        #expect(throws: LocalImageIssue.prompt) { try LocalImageRequest("\u{0}") }
    }

    @Test func probeFailuresAndMissingRuntimeNeverRender() async throws {
        let request = try LocalImageRequest("Synthetic", seed: 42)
        let absent = FakeLocalImageRunner([])
        let denied = LocalImagePipeline(runner: absent, verify: { _ in throw LocalImageIssue.integrity }, validatePNG: { _ in Data() })
        await #expect(throws: LocalImageIssue.integrity) { try await denied.generate(request, root: root, home: home) }
        #expect(absent.commands.isEmpty)
        let failure = FakeLocalImageRunner([72])
        let unsafe = LocalImagePipeline(runner: failure, verify: { _ in }, validatePNG: { _ in Data() })
        await #expect(throws: LocalImageIssue.isolation) { try await unsafe.generate(request, root: root, home: home) }
        #expect(failure.commands.count == 1 && failure.commands[0].stdin.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: failure.commands[0].directory.path))
    }

    @Test func onlyValidatedSuccessIsReturnedAndJobsRemoved() async throws {
        let request = try LocalImageRequest("Synthetic", seed: 1)
        let failure = FakeLocalImageRunner([0, 1])
        let refused = LocalImagePipeline(runner: failure, verify: { _ in }, validatePNG: { _ in Issue.record("Should never decode"); return Data() })
        await #expect(throws: LocalImageIssue.failed) { try await refused.generate(request, root: root, home: home) }
        #expect(failure.commands.count == 2 && !FileManager.default.fileExists(atPath: failure.commands[0].directory.path))
        let invalid = FakeLocalImageRunner([0, 0])
        let malformed = LocalImagePipeline(runner: invalid, verify: { _ in }, validatePNG: { _ in throw LocalImageIssue.invalidPNG })
        await #expect(throws: LocalImageIssue.invalidPNG) { try await malformed.generate(request, root: root, home: home) }
        let success = FakeLocalImageRunner([0, 0])
        let preview = LocalImagePipeline(runner: success, verify: { _ in }, validatePNG: { url in
            #expect(url.lastPathComponent == "render.png")
            return Data([1, 2, 3]) // Synthetic fake decoder; no real media generation.
        })
        #expect(try await preview.generate(request, root: root, home: home) == Data([1, 2, 3]))
        #expect(success.commands.count == 2 && !FileManager.default.fileExists(atPath: success.commands[0].directory.path))
    }

    @Test func cancellationAfterProbeCannotStartRenderAndAfterRenderCannotDeliver() async throws {
        let request = try LocalImageRequest("Synthetic", seed: 1)
        for cancellation in [1, 2] {
            let runner = FakeLocalImageRunner(Array(repeating: 0, count: cancellation), cancelOnRun: cancellation)
            let pipeline = LocalImagePipeline(runner: runner, verify: { _ in }, validatePNG: { _ in
                Issue.record("Cancelled pipeline must not decode")
                return Data()
            })
            // Cancel a child Task, not this Testing case's own current task.
            let child = Task { @MainActor in try await pipeline.generate(request, root: root, home: home) }
            await #expect(throws: CancellationError.self) { try await child.value }
            #expect(runner.commands.count == cancellation)
            #expect(runner.commands.first.map { !FileManager.default.fileExists(atPath: $0.directory.path) } == true)
        }
    }

}
