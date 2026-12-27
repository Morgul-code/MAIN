import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import MainCore

/// Standalone native host. No MainApp profile, settings, key store or chat.
@main @MainActor struct EngineeringConsole {
    static func main() async {
        do { try await start(Array(CommandLine.arguments.dropFirst())) }
        catch {
            if let issue = error as? EngineeringIssue { print("Остановлено · \(issue)") }
            else if let issue = error as? EngineeringReadIssue { print("Проверка репозитория · \(issue)") }
            else { print("Операция не подтверждена. Проверьте доступ, ключ и среду выполнения.") }
            exit(1)
        }
    }

    static func ask(_ prompt: String) throws -> String {
        print(prompt)
        guard let line = readLine(), !line.isEmpty else { throw EngineeringIssue.denied }
        return line
    }

    static func key(_ id: UUID) throws -> Data {
        var buffer = [CChar](repeating: 0, count: 256)
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let length = buffer.count
        guard readpassphrase("Фраза защиты задачи, от 12 байт (не пароль MAIN): ", &buffer,
                             length, RPP_REQUIRE_TTY) != nil else { throw EngineeringIssue.denied }
        let count = strlen(buffer)
        guard (12...254).contains(count) else { throw EngineeringIssue.denied }
        var result = [UInt8](repeating: 0, count: 32)
        let salt = Array(id.uuidString.utf8)
        guard CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), buffer, count, salt, salt.count,
                                   CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32) == kCCSuccess
        else { throw EngineeringIssue.denied }
        return Data(result)
    }

    static func start(_ args: [String]) async throws {
        if args == ["--demo"] {
            let folder = URL(fileURLWithPath: "/private/tmp/MAIN-demo-" + UUID().uuidString, isDirectory: true)
            guard mkdir(folder.path, 0o700) == 0 else { throw EngineeringIssue.denied }
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = Data("def volume(width, height):\n    return width + height\n".utf8)
            let tests = Data("from measure import volume\n\ndef test_volume():\n    assert volume(5, 6) == 30\n    assert volume(2, 2) == 4\n".utf8)
            let src = folder.appendingPathComponent("measure.py"), suite = folder.appendingPathComponent("test_measure.py")
            try source.write(to: src)
            try tests.write(to: suite)
            let journal = try EngineeringJournal(id: UUID(), key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, create: true)
            defer { try? FileManager.default.removeItem(at: journal.directory) }
            try await operate(folder, journal, demo: true, resume: false)
            guard try Data(contentsOf: src) == source, try Data(contentsOf: suite) == tests else { throw EngineeringIssue.invalidReceipt }
            print("Байты исходников и тестов оригинала совпадают. Демо завершено без переноса.")
            return
        }
        let resume = args.count == 3 && args[0] == "--resume"
        guard (args.count == 2 && args[0] == "--new") || resume, let path = args.last, path.hasPrefix("/") else {
            print("MAINEngineer --demo | --new /absolute/project | --resume UUID /absolute/project")
            return
        }
        guard let id = resume ? UUID(uuidString: args[1]) : UUID() else { throw EngineeringIssue.denied }
        print("Задача \(id.uuidString) · контрольная точка во временной папке Mac.")
        let journal = try EngineeringJournal(id: id, key: key(id), create: !resume)
        try await operate(URL(fileURLWithPath: path, isDirectory: true), journal, demo: false, resume: resume)
    }

    static func operate(_ folder: URL, _ journal: EngineeringJournal, demo: Bool, resume: Bool) async throws {
        let session = EngineeringReadSession()
        defer { session.revoke() }
        let saved = try resume ? journal.load() : nil
        let project = saved?.project ?? UUID()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        guard let index = session.index, !index.truncated else { throw EngineeringIssue.denied }
        print("Источник только для чтения · \(folder.path)")
        print("Исключено при обходе \(index.omitted). Точный список для чтения и копирования")
        print(index.entries.map(\.relativePath).filter { $0.hasSuffix(".py") }.joined(separator: "\n"))
        if !demo {
            guard try ask("Разрешить чтение этих файлов и создание временных копий? Введите READ.") == "READ"
            else { throw EngineeringIssue.denied }
        }
        let goal = try saved?.goal ?? (demo ? "Исправь volume по тестам" : ask("Задача для инженера"))
        let intent: EngineeringTaskState.Intent
        let model: String
        let limits: EngineeringLimits
        if let saved {
            intent = saved.intent
            model = saved.model
            limits = saved.limits
        } else if demo {
            intent = .repair
            model = EngineeringModelID.synthetic.name
            limits = try .init()
        } else {
            guard let choice = try EngineeringTaskState.Intent(rawValue: ask("repair — устранить сбой, change — изменить по заданию")) else {
                throw EngineeringIssue.denied
            }
            intent = choice
            let name = try ask("synthetic или ID уже запущенной локальной модели " + LocalProvider.Model.allCases.map(\.rawValue).joined(separator: ", "))
            model = name == "synthetic" ? EngineeringModelID.synthetic.name : name
            let fields = try ask("Лимиты попыток, команд, миллисекунд на команду и токенов через пробел. Например 3 10 4000 24576").split(separator: " ")
            let values = fields.compactMap { Int($0) }
            guard fields.count == 4, values.count == 4 else { throw EngineeringIssue.invalidPlan }
            limits = try .init(iterations: values[0], commands: values[1], timeoutMS: values[2], modelTokens: values[3])
        }
        let provider: any EngineeringModelProvider
        if model == EngineeringModelID.synthetic.name { provider = EngineeringSyntheticModel() }
        else if let local = LocalProvider.Model(rawValue: model) {
            provider = EngineeringLocalModel(reviewer: EngineeringLocalReviewer(), model: local)
            print("Локальная модель получит цель, ответы, выбранный модуль и примеры только на 127.0.0.1:11438.")
        } else { throw EngineeringIssue.denied }
        let agent = try EngineeringAgent(session: session, scope: index.scopeID, project: project, goal: goal,
            intent: intent, limits: limits, journal: journal, provider: provider, resume: resume, ownerConfirmed: true)
        defer { agent.close() }
        print("\(goal) · \(model) · \(intent.rawValue)")
        for path in agent.analysis.relevant {
            print("\(path) · \(agent.analysis.functions[path] ?? []) → \(agent.analysis.dependencies[path] ?? [])")
        }
        for item in agent.analysis.plan { print("• " + item) }
        print("Лимиты · \(limits.iterations) попыток · \(limits.commands) команд · \(limits.timeoutMS) мс · \(limits.modelTokens) токенов")
        print("Запрет сети, записи и запуска дочерних процессов. Подготовленный код поступает через stdin.")
        print("Рабочие папки")
        for dir in agent.workingDirectories { print(dir.path) }
        for command in EngineeringCommand.allCases {
            let argv = command.argv(in: agent.currentDirectory)
            print("\(argv[0]) → \(argv[argv.count - 7]) -I -B -S -c [фиксированный драйвер] \(command.rawValue)")
        }
        print("Ctrl+C при выполнении ставит задачу на паузу.")
        if resume { for item in agent.state.events { print(item) } }
        while [.paused,.question].contains(agent.state.status) {
            if !demo {
                let action = try ask("RUN — разрешить обе команды и модель на 15 мин, ARGV — полные аргументы, SAVE — выйти, CANCEL — отменить, иначе текст уточнения")
                switch action {
                case "SAVE": return
                case "CANCEL": try agent.cancel(); return
                case "ARGV":
                    for dir in agent.workingDirectories {
                        for cmd in EngineeringCommand.allCases {
                            print(String(decoding: try JSONEncoder().encode(cmd.argv(in: dir)), as: UTF8.self))
                        }
                    }
                    continue
                case "RUN":
                    if agent.state.status == .question { print("Сначала дайте уточнение."); continue }
                default: try agent.reply(action); continue
                }
            }
            let previous = signal(SIGINT, SIG_IGN)
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            interrupt.setEventHandler { [weak agent] in MainActor.assumeIsolated { agent?.pause() } }
            interrupt.resume()
            defer { interrupt.cancel(); signal(SIGINT, previous) }
            try await agent.run(commands: [.build,.test], ownerConfirmed: true,
                expires: Date().addingTimeInterval(900), valid: { session.isOpen }) { print($0) }
            if demo { break }
        }
        print("Итог · \(agent.state.status.rawValue) · команд \(agent.state.commands) · попыток \(agent.state.attempts)")
        for run in agent.state.runs {
            print("\(run.command.rawValue) · \(run.outcome.rawValue) · \(run.manifest) · \(run.cases.filter(\.passed).count)/\(run.cases.count)")
        }
        let result = try agent.result
        print("Файлы \(result.files)")
        print(result.patch)
        if demo {
            guard agent.state.status == .verified, agent.state.runs.map(\.exitCode) == [0,1,0,0],
                  result.files == ["measure.py"] else { throw EngineeringIssue.invalidReceipt }
            return
        }
        guard [.verified,.accepted].contains(agent.state.status), !result.files.isEmpty else { return }
        let digest = SHA256.hash(data: Data(result.patch.utf8)).map { String(format: "%02x",$0) }.joined()
        if agent.state.status == .verified {
            let choice = try ask("SHA-256 \(digest)\nACCEPT — принять для ручного переноса, REJECT — отклонить, SAVE — решить позже")
            guard choice == "ACCEPT" || choice == "REJECT" else { return }
            _ = try agent.decide(accept: choice == "ACCEPT", reviewedSHA256: digest, ownerConfirmed: true)
        }
        if agent.state.status == .accepted {
            let destination = journal.directory.appendingPathComponent("review.patch")
            guard try ask("EXPORT — создать незашифрованный файл \(destination.path) без перезаписи, SAVE — выйти") == "EXPORT"
            else { return }
            let file = try agent.exportAcceptedPatch(reviewedSHA256: digest, ownerConfirmed: true)
            print("Выгружен \(file.path) · SHA-256 \(digest). Исходный проект не изменён.")
        }
    }
}
