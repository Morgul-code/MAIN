import AppKit
import MainCore
import SwiftUI
import UniformTypeIdentifiers

/// The only native M8 entry. No shell, cloud model, background watcher, or
/// automatic write to a real project; all work goes through the coordinator.
@MainActor struct EngineeringAgentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var coordinator: EngineeringAgentCoordinator
    let reviewer: EngineeringLocalReviewer
    let valid: @MainActor () -> Bool
    @State private var goal = ""
    @State private var intent: EngineeringTaskState.Intent = .repair
    @State private var model = EngineeringModelID.synthetic.name
    @State private var iterations = 3
    @State private var commands = 10
    @State private var timeout = 4000
    @State private var tokens = 0
    @State private var resume = false
    @State private var journalID = ""
    @State private var passphrase = ""
    @State private var phraseConfirmation = ""
    @State private var reply = ""
    @State private var picker = false
    @State private var argvOpen = false
    @State private var logOpen = false
    @State private var cancelConfirm = false
    @State private var closeUnknown = false

    init(coordinator: EngineeringAgentCoordinator = EngineeringAgentCoordinator(),
         reviewer: EngineeringLocalReviewer, valid: @escaping @MainActor () -> Bool) {
        _coordinator = State(initialValue: coordinator)
        self.reviewer = reviewer; self.valid = valid
    }

    private var prepared: Bool { coordinator.state != nil }
    private var unavailable: Bool { coordinator.revoked || !valid() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                DashboardTitle(title: "Инженерный агент",
                    subtitle: "M8.1 · отдельная локальная задача · численный Python",
                    icon: "hammer.circle", tint: Theme.signal)
                Spacer(minLength: 4)
                Button(coordinator.isUnknown ? "Закрыть без повтора" : "Закрыть") {
                    if coordinator.isUnknown { closeUnknown = true }
                    else { close() }
                }.disabled(!coordinator.canClose)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if unavailable {
                        DashboardCard(tint: Theme.warning) {
                            Label("Доступ отозван", systemImage: "lock")
                            Text("Закрой окно. Новые команды не разрешены; журнал остаётся отдельно на Mac.")
                                .foregroundStyle(Theme.secondary)
                        }
                    } else {
                        scopeCard
                        if !prepared { setupCard }
                        else {
                            runCard
                            if let state = coordinator.state {
                                receiptCard(state)
                                if state.status == .question { questionCard(state) }
                                if let review = coordinator.patchReview { patchCard(review, state: state) }
                                else if state.status == .verified {
                                    Text("Проверки прошли без изменений; diff для принятия отсутствует.")
                                        .font(.caption).foregroundStyle(Theme.secondary)
                                }
                                if !coordinator.output.isEmpty { logCard }
                            }
                        }
                    }
                    if let notice = coordinator.notice {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(Theme.warning).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(minWidth: 520, idealWidth: 840, minHeight: 420, idealHeight: 650)
        .background(Theme.background)
        // No escape/interactive sheet dismissal while a command/model is
        // unsettled. The explicit close action revokes the source scope.
        .interactiveDismissDisabled(true)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            perform {
                guard let url = try result.get().first else { return }
                try coordinator.selectFolder(url, ownerSelected: true, valid: valid)
            }
        }
        .onChange(of: model) {
            tokens = model == EngineeringModelID.synthetic.name ? 0 : 24576
        }
        .onChange(of: resume) { clearSecret() }
        .onChange(of: valid()) { _, allowed in
            if !allowed { clearSecret(); coordinator.revoke() }
        }
        .onDisappear { clearSecret(); coordinator.revoke() }
        .confirmationDialog("Окончательно отменить задачу?", isPresented: $cancelConfirm, titleVisibility: .visible) {
            Button("Отменить задачу", role: .destructive) { perform { try coordinator.cancel(ownerConfirmed: true) } }
            Button("Продолжить", role: .cancel) {}
        } message: { Text("Новые команды не будут запущены. Уже подтверждённые квитанции останутся в зашифрованном журнале.") }
        .confirmationDialog("Завершение не подтверждено", isPresented: $closeUnknown, titleVisibility: .visible) {
            Button("Закрыть без повторного запуска", role: .destructive) { close() }
            Button("Остаться", role: .cancel) {}
        } message: { Text("Задача остаётся uncertain. MAIN не утверждает, что неизвестная операция завершилась; продолжение заблокировано.") }
    }

    private var scopeCard: some View {
        DashboardCard(tint: Theme.control) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("1 · Папка и манифест", systemImage: "folder")
                        .font(.headline)
                    Text("Выбор папки открывает только список имён и размеров. Содержимое читается после READ.")
                        .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if !prepared { Button("Выбрать папку…") { picker = true }.disabled(unavailable) }
            }
            if let manifest = coordinator.manifest {
                Text(verbatim: coordinator.selectedFolderName ?? "Выбранная папка")
                    .font(.callout.weight(.semibold))
                Text("\(manifest.files.count) .py · \(manifest.totalBytes) байт · исключено обходом \(manifest.omitted), другие типы \(manifest.excludedOther)")
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                if !manifest.files.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(manifest.files) { file in
                                HStack {
                                    Text(verbatim: file.path).font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer(minLength: 4)
                                    Text("\(file.byteCount) Б").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 145)
                }
                if !manifest.admissible {
                    Text("Набор не подходит: нужен полный обход, 2–32 обычных .py до 12 КиБ каждый и 96 КиБ суммарно, включая исходники и тесты.")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
            } else {
                Text("Папка не выбрана. Открывай только разрешённый к чтению небольшой проект без секретов.")
                    .foregroundStyle(Theme.secondary).font(.callout)
            }
        }
    }

    private var setupCard: some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Label("2 · Подготовить задачу", systemImage: "key.horizontal").font(.headline)
            Picker("Задача", selection: $resume) {
                Text("Новая").tag(false); Text("Открыть журнал").tag(true)
            }.pickerStyle(.segmented)
            if resume {
                TextField("UUID сохранённой задачи", text: $journalID)
                    .font(.system(.callout, design: .monospaced))
                Text("Укажи ту же папку и независимую фразу. Старые разрешения не восстанавливаются.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else {
                TextField("Цель · например, исправь численную функцию по тестам", text: $goal, axis: .vertical)
                    .lineLimit(2...4)
                Picker("Режим", selection: $intent) {
                    Text("Repair · устранить сбой").tag(EngineeringTaskState.Intent.repair)
                    Text("Change · изменить").tag(EngineeringTaskState.Intent.change)
                }
                Picker("Модель", selection: $model) {
                    Text("Синтетический числовой подбор · без LLM").tag(EngineeringModelID.synthetic.name)
                    ForEach(LocalProvider.Model.allCases) { item in
                        Text(item.title + " · " + item.rawValue).tag(item.rawValue)
                    }
                }
                if model != EngineeringModelID.synthetic.name {
                    Text("Только уже запущенная закреплённая локальная модель, проверяемая на 127.0.0.1:11438. Никаких загрузок или облачной подмены.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Stepper("Попытки модели: \(iterations)", value: $iterations, in: 1...5)
                Stepper("Команды: \(commands)", value: $commands, in: 1...16)
                Stepper("Таймаут команды: \(timeout) мс", value: $timeout, in: 500...10_000, step: 500)
                if model != EngineeringModelID.synthetic.name {
                    Stepper("Резерв модельных токенов: \(tokens)", value: $tokens, in: 0...40960, step: 8192)
                    Text("8192 токена резервируются на одну модельную попытку, независимо от результата.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            SecureField("Отдельная фраза журнала · 12–254 байт", text: $passphrase)
            if !resume { SecureField("Повтори фразу", text: $phraseConfirmation) }
            Text("Фраза не сохраняется и не передаётся модели. Запомни её: журнал /private/tmp может быть удалён системой. Не используй пароль MAIN.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Button(resume ? "READ · Открыть журнал и сверить файлы" : "READ · Разрешить чтение и подготовить") { prepare() }
                .buttonStyle(.borderedProminent).disabled(!setupReady)
        }
    }
    private var setupReady: Bool {
        guard !unavailable, coordinator.manifest?.admissible == true,
              (12...254).contains(passphrase.utf8.count) else { return false }
        if resume { return UUID(uuidString: journalID.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }
        return !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            goal.utf8.count <= 512 && passphrase == phraseConfirmation
    }

    private var runCard: some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Label("3 · План и ограниченный запуск", systemImage: "play.rectangle").font(.headline)
            if let state = coordinator.state {
                Text(verbatim: state.goal).font(.callout.weight(.medium))
                Text("UUID: " + state.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                Text("\(state.model) · \(state.intent.rawValue) · попытки \(state.attempts)/\(state.limits.iterations) · команды \(state.commands)/\(state.limits.commands)")
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                Text("\(state.limits.timeoutMS) мс на процесс · резерв \(state.reservedTokens)/\(state.limits.modelTokens) токенов · RUN действует до 15 минут.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Text("Статус: " + status(state.status)).font(.callout.bold())
                    .foregroundStyle(state.status == .uncertain ? Theme.warning : Theme.accent)
            }
            if let analysis = coordinator.analysis {
                Text("План:").font(.caption.weight(.semibold))
                ForEach(Array(analysis.plan.enumerated()), id: \.offset) { _, step in
                    Text("• " + step).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Разрешены только build/test в новых частных копиях: фиксированный Python 3.9 через sandbox-exec; без сети, произвольных команд и записи в оригинал.")
                .font(.caption).foregroundStyle(Theme.secondary)
            DisclosureGroup("Точные argv всех ревизий · \(coordinator.commandRows.count) командных вариантов", isExpanded: $argvOpen) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(coordinator.commandRows) { command in
                            Text("Ревизия \(command.revision) · \(command.command.rawValue)").font(.caption.bold())
                            Text(verbatim: command.directory).font(.caption.monospaced()).textSelection(.enabled)
                            Text(verbatim: command.exactJSON).font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 200)
            }.font(.caption)
            if coordinator.running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(coordinator.stopping ? "Останавливаю; жду фактический результат…" : "Выполняется локальный цикл")
                        .font(.caption)
                    Spacer()
                    Button("Пауза") { coordinator.pause() }.disabled(coordinator.stopping)
                    Button("Отмена", role: .destructive) { cancelConfirm = true }.disabled(coordinator.stopping)
                }
            } else if coordinator.canRun {
                HStack {
                    Button("RUN · Разрешить локальный цикл") { launchRun() }.buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Отменить задачу", role: .destructive) { cancelConfirm = true }
                }
            } else if coordinator.isUnknown {
                Text("Неизвестный исход. Команды не повторяются, даже после открытия журнала.")
                    .foregroundStyle(Theme.warning).font(.callout)
            }
        }
    }

    private func receiptCard(_ state: EngineeringTaskState) -> some View {
        DashboardCard {
            Label("4 · Фактические квитанции", systemImage: "checklist").font(.headline)
            if state.runs.isEmpty { Text("Команды ещё не запускались.").font(.callout).foregroundStyle(Theme.secondary) }
            ForEach(Array(state.runs.enumerated()), id: \.offset) { index, run in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Image(systemName: run.successful ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(run.successful ? Theme.success : Theme.warning)
                        Text("\(index+1). \(run.command.rawValue) · \(run.outcome.rawValue)").font(.callout.bold())
                        Spacer()
                        Text("\(run.milliseconds) мс").font(.caption.monospacedDigit())
                    }
                    Text("Код: " + (run.exitCode.map(String.init) ?? "signal \(run.signal ?? 0)") +
                         " · утверждения: \(run.cases.filter(\.passed).count)/\(run.cases.count)")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text("SHA-256 " + run.manifest).font(.caption2.monospaced()).textSelection(.enabled)
                    if !run.path.isEmpty { Text(verbatim: "\(run.path):\(run.line)").font(.caption) }
                    ForEach(Array(run.cases.filter { !$0.passed }.enumerated()), id: \.offset) { _, item in
                        Text(verbatim: "\(item.test):\(item.line) · \(item.actual) вместо \(item.expected)")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                Divider()
            }
        }
    }

    private func questionCard(_ state: EngineeringTaskState) -> some View {
        DashboardCard(tint: Theme.warning) {
            Label("Уточнение", systemImage: "questionmark.bubble").font(.headline)
            if let question = state.events.last { Text(verbatim: question).textSelection(.enabled) }
            TextField("Ответ владельца", text: $reply)
            HStack {
                Button("Сохранить ответ · затем новый RUN") {
                    let value = reply; reply = ""
                    perform { try coordinator.reply(value, valid: valid) }
                }.disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer(); Button("Отменить задачу", role: .destructive) { cancelConfirm = true }
            }
        }
    }

    private func patchCard(_ review: EngineeringAgentCoordinator.PatchReview, state: EngineeringTaskState) -> some View {
        DashboardCard(tint: Theme.success, emphasized: true) {
            Label("5 · Проверенный diff", systemImage: "doc.badge.checkmark").font(.headline)
            Text("Изменено файлов: \(review.files.count). Зелёная сборка и непустой прогон тестов одной ревизии.")
                .font(.caption)
            Text(verbatim: review.files.joined(separator: ", ")).font(.caption.monospaced()).textSelection(.enabled)
            Text("SHA-256 diff: " + review.sha256).font(.caption2.monospaced()).textSelection(.enabled)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: review.patch).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 250)
            Text("Принять означает только утвердить эти байты для ручного переноса; исходный проект не меняется.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if state.status == .verified {
                HStack {
                    Button("ACCEPT · Принять diff") { perform { try coordinator.decide(review, accept: true, ownerConfirmed: true, valid: valid) } }
                        .buttonStyle(.borderedProminent)
                    Button("Отклонить", role: .destructive) { perform { try coordinator.decide(review, accept: false, ownerConfirmed: true, valid: valid) } }
                }
            } else if state.status == .accepted {
                if let path = coordinator.journalDirectory?.appendingPathComponent("review.patch").path {
                    Text(verbatim: path).font(.caption2.monospaced()).textSelection(.enabled)
                }
                if let file = coordinator.exportedFile {
                    Label("Экспорт подтверждён: " + file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.success)
                } else {
                    Text("Повторная выгрузка не заменяет уже существующий файл.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Button("EXPORT · Создать новый review.patch") {
                        perform { try coordinator.export(review, ownerConfirmed: true, valid: valid) }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var logCard: some View {
        DashboardCard {
            DisclosureGroup("Журнал хода задачи · \(coordinator.output.count)", isExpanded: $logOpen) {
                ScrollView {
                    Text(verbatim: coordinator.output.joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 180)
            }
        }
    }

    private func status(_ value: EngineeringTaskState.Status) -> String {
        switch value {
        case .paused: "Пауза / ожидает RUN"
        case .running: "В работе"
        case .question: "Нужно уточнение"
        case .verified: "Проверено"
        case .exhausted: "Лимит исчерпан"
        case .failed: "Проверка не прошла"
        case .cancelled: "Отменено"
        case .accepted: "Diff принят"
        case .rejected: "Diff отклонён"
        case .uncertain: "Исход неизвестен"
        }
    }
    private func clearSecret() { passphrase = ""; phraseConfirmation = "" }
    private func prepare() {
        guard setupReady, let displayed = coordinator.manifest else { return }
        let secret = passphrase
        clearSecret()
        perform {
            if resume {
                guard let id = UUID(uuidString: journalID.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw EngineeringIssue.denied }
                try coordinator.prepareResume(displayed: displayed, jobID: id, passphrase: secret,
                    reviewer: reviewer, ownerConfirmed: true, valid: valid)
            } else {
                let limits = try EngineeringLimits(iterations: iterations, commands: commands, timeoutMS: timeout, modelTokens: tokens)
                try coordinator.prepareNew(displayed: displayed, goal: goal, intent: intent,
                    modelName: model, limits: limits, passphrase: secret, reviewer: reviewer,
                    ownerConfirmed: true, valid: valid)
            }
        }
    }
    private func launchRun() {
        perform {
            let approval = try coordinator.approveRun(ownerConfirmed: true, valid: valid)
            Task { @MainActor in
                do { try await coordinator.run(approval, valid: valid) }
                catch { coordinator.record(error) }
            }
        }
    }
    private func close() {
        perform { try coordinator.close(); clearSecret(); dismiss() }
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { coordinator.record(error) }
    }
}
