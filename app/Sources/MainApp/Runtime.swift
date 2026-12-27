import AppKit
import CryptoKit
import MainCore

// Launch only the approved, version-pinned CLI next to MAIN.app. Never run shell input or pull a model.
@MainActor final class Runtime {
    static let shared = Runtime()
    static var root: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".local")
    }
    private var process: Process?
    private(set) var diagnostic: String?
    var running: Bool { process?.isRunning == true }

    // Only the instance launched from the pinned binary may handle embeddings.
    func prepareSearch() async -> Bool {
        guard !running else { return true }
        let path = "models/manifests/registry.ollama.ai/library/embeddinggemma/300m"
        guard FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path) else { return false }
        do {
            try await start()
            for _ in 0..<18 {
                try await Task.sleep(for: .milliseconds(120))
                guard running else { return false }
                let catalog = LocalProvider()
                _ = try? await catalog.check()
                if !catalog.installed.isEmpty { return running }
            }
        } catch { return false }
        return false
    }

    var installed: Bool {
        FileManager.default.isExecutableFile(atPath: Self.root.appendingPathComponent("bin/ollama").path)
    }

    func start() async throws {
        if process?.isRunning == true { return }
        diagnostic = nil
        guard installed else {
            diagnostic = "Не найден исполняемый .local/bin/ollama рядом с этой сборкой MAIN. Проверьте каталог проекта."
            throw Failure.localMissing
        }
        let root = Self.root
        let binary = root.appendingPathComponent("bin/ollama")
        let verified = await Task.detached {
            guard let data = try? Data(contentsOf: binary, options: .mappedIfSafe) else { return false }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return digest == "5efe05966431fa3236c272fb8d78268fdad9f7bd0475a6ec4555a25b804829c7"
        }.value
        try Task.checkCancellation()
        guard verified else {
            diagnostic = "Установленная версия Ollama не совпадает с закреплённой контрольной суммой."
            throw Failure.localMissing
        }
        // New worktrees may be missing only these runtime directories.
        // Do not touch the installed weights or change the executable.
        for directory in ["home", "tmp", "models"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let runner = Process()
        runner.executableURL = binary
        runner.currentDirectoryURL = root
        runner.arguments = ["serve"]
        runner.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": root.appendingPathComponent("home").path,
            "TMPDIR": root.appendingPathComponent("tmp").path + "/",
            "OLLAMA_HOST": "127.0.0.1:11438", "OLLAMA_NO_CLOUD": "1",
            "OLLAMA_MODELS": root.appendingPathComponent("models").path,
            "OLLAMA_CONTEXT_LENGTH": "4096", "OLLAMA_KEEP_ALIVE": "2m",
            "OLLAMA_MAX_LOADED_MODELS": "2", "OLLAMA_NUM_PARALLEL": "1",
            "NO_PROXY": "127.0.0.1,localhost"
        ]
        runner.standardOutput = FileHandle.nullDevice
        runner.standardError = FileHandle.nullDevice
        runner.standardInput = FileHandle.nullDevice
        do { try runner.run() }
        catch {
            diagnostic = "Не удалось запустить закреплённый Ollama. Проверьте разрешения запуска и каталог .local."
            throw error
        }
        process = runner
    }
    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}

final class MainDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--ux-audit") {
            Task { @MainActor in await UXAudit.run() }
            return
        }
        if CommandLine.arguments.contains("--audit32") {
            Task { @MainActor in await Audit32.run() }
            return
        }
        if CommandLine.arguments.contains("--audit31") {
            Task { @MainActor in await Audit31.run(Client()) }
            return
        }
        let diagnostics = ["--smoke", "--smoke-m1", "--smoke-m2", "--smoke-m3", "--check-restart", "--check-m42", "--check-m81"]
        if CommandLine.arguments.contains(where: diagnostics.contains) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                FileHandle.standardError.write(Data("FAIL MAIN · diagnostic timeout\n".utf8))
                Runtime.shared.stop()
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--check-m81") {
            Task { @MainActor in await M81Smoke.run() }
            return
        }
        if CommandLine.arguments.contains("--check-m42") {
            Task { @MainActor in
                let defaults = UserDefaults(suiteName: UUID().uuidString)!
                await M42Smoke.run(Client(voice: VoiceSession(defaults: defaults)))
            }
            return
        }
        if CommandLine.arguments.contains("--smoke-m3") {
            Task { @MainActor in await M3Smoke.run(Client()) }
            return
        }
        if CommandLine.arguments.contains("--check-restart") {
            // The persistence probe has no window dependency. Keep the same signed process and Keychain.
            Task { @MainActor in await M1Smoke.restart(Client()) }
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !CommandLine.arguments.contains(where: ["--audit31","--audit32"].contains) }
    func applicationWillTerminate(_ notification: Notification) { Runtime.shared.stop() }
}
