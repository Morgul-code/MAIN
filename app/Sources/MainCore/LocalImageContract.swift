import Foundation

package enum LocalImageIssue: Error, Equatable, Sendable {
    case unavailable, unprepared, integrity, unsafePath, prompt, isolation, failed, invalidPNG, timeout
    package var label: String {
        switch self {
        case .unavailable: "Локальная генерация требует Apple Silicon и доступной системной изоляции macOS. Запуск запрещён."
        case .unprepared: "Не подготовлен закреплённый MFLUX 0.25.0 и FLUX.2 Klein 4B Q4. Следуйте инструкции. MAIN ничего не скачивает."
        case .integrity: "Установленный runtime или файлы модели не совпали с контрольными суммами. Запуск запрещён."
        case .unsafePath: "Небезопасный путь к локальным файлам. Запуск запрещён."
        case .prompt: "Введите непустое описание до 1 000 символов (4 000 байт), без управляющих символов."
        case .isolation: "Не подтверждена блокировка сети в системной песочнице. Генерация не запускалась."
        case .failed: "Локальная модель не подтвердила успешную генерацию. Проверьте подготовку и доступную память; автоматических повторов нет."
        case .invalidPNG: "Модель не вернула корректное PNG 512×512. Результат не сохранён."
        case .timeout: "Истёк лимит времени локальной генерации. Процесс остановлен, результат не сохранён."
        }
    }
}

package struct LocalImageRequest: Equatable, Sendable {
    package let prompt: String
    package let seed: UInt32
    package init(_ prompt: String, seed: UInt32 = UInt32.random(in: 0...1_000_000_000)) throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, p.count <= 1000, p.utf8.count <= 4000, seed <= 1_000_000_000,
              !p.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 10 }) else { throw LocalImageIssue.prompt }
        self.prompt = p; self.seed = seed
    }
}

/// The sole argv construction path; caller input lives only on bounded stdin.
/// Neither prompt nor model path can supply flags, code, a command or URL.
package struct LocalImageCommand: Equatable, Sendable {
    package static let module = "mflux.models.flux2.cli.flux2_generate"
    package static let version = "0.25.0"
    package static let modelRevision = "794cd159538149ad9830848508c31f0ea7088e58"
    package static let sandbox = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    package static let side = 512
    package static let maxPNG = 8 * 1024 * 1024
    package static let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny system-socket appleevent-send lsopen job-creation process-fork)
        (deny process-exec (require-not (literal (param "PYTHON"))))
        (deny file-write* (require-not (subpath (param "JOB"))))
        (deny file-read-data (require-all (subpath (param "USERHOME")) (require-not (subpath (param "RUNTIME"))) (require-not (subpath (param "MODEL"))) (require-not (subpath (param "JOB")))))
        """
    /// A fixed negative probe. Only loopback addresses, connect without a
    /// payload, and success requires kernel EPERM/EACCES for IPv4 and IPv6.
    /// Offline environment and the exact installed version are checked too.
    package static let probe = """
        import errno, importlib.metadata, os, socket, sys
        if importlib.metadata.version('mflux') != '0.25.0' or os.environ.get('HF_HUB_OFFLINE') != '1' or os.environ.get('TRANSFORMERS_OFFLINE') != '1':
            sys.exit(71)
        for family, address in ((socket.AF_INET, ('127.0.0.1', 9)), (socket.AF_INET6, ('::1', 9, 0, 0))):
            try:
                with socket.socket(family, socket.SOCK_STREAM) as s:
                    s.settimeout(1.0)
                    result = s.connect_ex(address)
            except OSError as exc:
                result = exc.errno
            if result not in (errno.EPERM, errno.EACCES):
                sys.exit(72)
        """
    package let arguments: [String]
    package let environment: [String: String]
    package let directory: URL
    package let stdin: Data
    package let deadlineSeconds: Int

    private static func prefix(root: URL, job: URL, home: URL) -> [String] {
        let runtime = root.appendingPathComponent("runtime", isDirectory: true)
        let model = root.appendingPathComponent("model", isDirectory: true)
        let python = runtime.appendingPathComponent("bin/python3.13")
        return ["-D", "PYTHON=" + python.path, "-D", "JOB=" + job.path,
                "-D", "USERHOME=" + home.path, "-D", "RUNTIME=" + runtime.path,
                "-D", "MODEL=" + model.path, "-p", profile, python.path, "-I", "-B"]
    }
    private static func environment(for job: URL) -> [String: String] {
        // Never inherit auth tokens, proxy settings, DYLD/PYTHONPATH, or shell config.
        ["PATH": "/usr/bin:/bin", "HOME": job.path, "TMPDIR": job.path,
         "XDG_CACHE_HOME": job.appendingPathComponent("cache").path,
         "HF_HOME": job.appendingPathComponent("hf").path,
         "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_DATASETS_OFFLINE": "1",
         "HF_HUB_DISABLE_TELEMETRY": "1", "DO_NOT_TRACK": "1", "TOKENIZERS_PARALLELISM": "false",
         "PYTHONUTF8": "1"]
    }
    package static func check(root: URL, job: URL, home: URL) -> Self {
        .init(arguments: prefix(root: root, job: job, home: home) + ["-c", probe],
              environment: environment(for: job), directory: job, stdin: Data(), deadlineSeconds: 15)
    }
    package static func render(_ request: LocalImageRequest, root: URL, job: URL, home: URL) -> Self {
        .init(arguments: prefix(root: root, job: job, home: home) + ["-m", module,
            "--model", root.appendingPathComponent("model", isDirectory: true).path,
            "--base-model", "flux2-klein-4b", "--prompt", "-", "--steps", "4", "--width", "512", "--height", "512",
            "--seed", String(request.seed), "--low-ram", "--no-exif", "--output", job.appendingPathComponent("render.png").path],
              environment: environment(for: job), directory: job, stdin: Data(request.prompt.utf8), deadlineSeconds: 600)
    }
}

@MainActor package protocol LocalImageRunning {
    func run(_ command: LocalImageCommand) async throws -> Int32
}

/// Real runtime and PNG validators are injected for isolated synthetic tests.
/// No automatic persistence. The caller receives sanitized bytes only after
/// successful offline probe, renderer exit, validation and cancellation checks.
@MainActor package struct LocalImagePipeline {
    private let runner: any LocalImageRunning
    private let verify: @MainActor (URL) async throws -> Void
    private let validatePNG: @MainActor (URL) throws -> Data
    package init(runner: any LocalImageRunning, verify: @escaping @MainActor (URL) async throws -> Void,
                 validatePNG: @escaping @MainActor (URL) throws -> Data) {
        self.runner = runner; self.verify = verify; self.validatePNG = validatePNG
    }
    package func generate(_ request: LocalImageRequest, root: URL, home: URL,
                          scratch: URL = FileManager.default.temporaryDirectory) async throws -> Data {
        try await verify(root)
        try Task.checkCancellation()
        let base = scratch.resolvingSymlinksInPath()
        let job = base.appendingPathComponent("main-image-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: job) }
        let check = try await runner.run(.check(root: root, job: job, home: home))
        try Task.checkCancellation()
        guard check == 0 else { throw LocalImageIssue.isolation }
        let status = try await runner.run(.render(request, root: root, job: job, home: home))
        try Task.checkCancellation()
        guard status == 0 else { throw LocalImageIssue.failed }
        let data = try validatePNG(job.appendingPathComponent("render.png"))
        try Task.checkCancellation()
        return data
    }
}
