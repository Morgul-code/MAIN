import SwiftUI
import MainCore

/// Profile-local dashboard. No file picker, terminal, model, network, or
/// background executor. Every button operates only on fictional metadata.
@MainActor struct EngineeringDashboardView: View {
    let space: Workspace
    let confidential: Bool
    @State private var selectedProject: UUID?
    @State private var preset: EngineeringDryRunPreset = .full
    @State private var jobs: [EngineeringCheckpoint] = []
    @State private var issue: String?
    @State private var report: String?

    private var available: Bool {
        !confidential && !space.networked && !space.busy && space.approval == nil
    }
    private var projects: [ProjectItem] { available ? space.projects(confidential: false) : [] }
    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let available: Bool
    }
    private var key: Key { .init(profile: space.navigationIdentity, generation: space.generation, available: available) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Инженерный контур",
                    subtitle: "План → контрольная точка → синтетические квитанции → сверка.",
                    icon: "hammer.circle", tint: Theme.signal)
                DashboardTag(title: "Симуляция · 0 вызовов моделей · без файлов проекта", icon: "lock.shield")
                if !available {
                    DashboardEmpty(title: "Контур недоступен",
                        subtitle: "Нужен обычный локальный профиль MAIN без текущей операции или конфиденциального режима.",
                        icon: "lock")
                } else {
                    composer
                    if jobs.isEmpty {
                        DashboardEmpty(title: "Нет инженерных планов",
                            subtitle: "Выбери проект и вид синтетической проверки. История сохраняется зашифрованной на этом Mac.",
                            icon: "tray")
                    } else {
                        HStack {
                            Text("Локальные планы · \(jobs.count)").font(.headline)
                            Spacer()
                            Button("Обновить") { reload() }
                        }
                        ForEach(jobs, id: \.plan.id) { job in jobCard(job) }
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(Theme.warning)
                    }
                    if let report {
                        Text(report).font(.caption).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .padding(24).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task(id: key) {
            jobs = []
            issue = nil
            report = nil
            if !available { selectedProject = nil }
            else {
                if !projects.contains(where: { $0.id == selectedProject }) { selectedProject = nil }
                reload()
            }
        }
    }

    private var composer: some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Text("Новый пробный план").font(.headline)
            Text("Проект выбирается только для связи с карточкой. Виртуальная папка Fixture/Example.swift не существует как доступ к диску. MAIN не открывает реальные файлы и не запускает код.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Picker("Проект", selection: $selectedProject) {
                Text("Выбрать проект").tag(Optional<UUID>.none)
                ForEach(projects) { project in Text(project.title).tag(Optional(project.id)) }
            }
            Picker("Сценарий", selection: $preset) {
                ForEach(EngineeringDryRunPreset.allCases) { value in Text(value.rawValue).tag(value) }
            }
            Button("Создать синтетический план") {
                perform { host in
                    guard let project = selectedProject, projects.contains(where: { $0.id == project }) else { throw EngineeringIssue.denied }
                    _ = try host.create(projectID: project, selectedProjects: [project], preset: preset, ownerConfirmed: true)
                    return "Создан только локальный план; ничего не запущено."
                }
            }.buttonStyle(.borderedProminent).disabled(selectedProject == nil || projects.isEmpty)
            if projects.isEmpty { Text("Сначала создай проект в MAIN.").font(.caption).foregroundStyle(Theme.secondary) }
            Text("Зашифрованными сохраняются только неприватная метаинформация, ID проекта, статус, квитанции и контрольные точки. Провайдеры не вызываются.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func jobCard(_ job: EngineeringCheckpoint) -> some View {
        let project = projects.first(where: { $0.id == job.plan.selection.projectID })
        let enabled = project != nil
        let needsReview = [.awaitingReceipt, .needsReconciliation, .pendingSettlement, .uncertain].contains(job.status)
        return DashboardCard(tint: needsReview ? Theme.warning : Theme.signal) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(project?.title ?? "Проект недоступен").font(.headline)
                    Text(job.plan.objective.replacingOccurrences(of: "MAIN synthetic dry-run: ", with: "Симуляция: "))
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text("План #" + String(job.plan.id.uuidString.prefix(8)) + " · ревизия \(job.revision)")
                        .font(.caption2).foregroundStyle(Theme.secondary)
                }
                Spacer()
                DashboardTag(title: status(job.status), tint: needsReview ? Theme.warning : Theme.accent)
            }
            DashboardBar(fraction: Double(job.records.count) / Double(max(1, job.plan.steps.count)), tint: Theme.signal)
            Text("Квитанции: \(job.records.count) из \(job.plan.steps.count) · облачные токены: 0")
                .font(.caption).foregroundStyle(Theme.secondary)
            ForEach(Array(job.plan.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: index < job.records.count ? "checkmark.circle" :
                        (job.active?.index == index ? "exclamationmark.circle" : "circle"))
                        .foregroundStyle(index < job.records.count ? Theme.accent : Theme.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(operation(step.operation)).font(.callout.weight(.medium))
                        if index < job.records.count {
                            Text(receipt(job.records[index].receipt)).font(.caption).foregroundStyle(Theme.secondary)
                        } else if job.active?.index == index {
                            Text("Активная контрольная точка; завершение не подтверждено.")
                                .font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    Spacer()
                }
            }
            if !enabled {
                Text("Исходный проект недоступен. Новые шаги заблокированы.").font(.caption).foregroundStyle(Theme.warning)
            }
            if job.status == .ready || job.status == .paused {
                HStack {
                    Button("Следующий синтетический шаг") { run(job, all: false) }
                    Button("Прогнать весь пример") { run(job, all: true) }
                        .buttonStyle(.borderedProminent)
                    Button("Отменить", role: .cancel) { cancel(job) }
                }.disabled(!enabled)
            } else if job.status == .needsReconciliation || job.status == .awaitingReceipt {
                Text("После сбоя результат шага неизвестен. MAIN не повторяет его автоматически.")
                    .font(.caption).foregroundStyle(Theme.warning)
                HStack {
                    Button("Зафиксировать неизвестный результат") {
                        perform { host in
                            _ = try host.reconcileUnknown(jobID: job.plan.id, selectedProjects: try selected(job), ownerConfirmed: true)
                            return "Неизвестный результат записан; автоматического повтора не было."
                        }
                    }
                    if !job.cancellationRequested { Button("Запросить отмену") { cancel(job) } }
                }.disabled(!enabled)
            } else if job.status == .pendingSettlement {
                Text("Есть квитанция, но учёт не завершён. Можно повторить только учёт, не сам шаг.")
                    .font(.caption).foregroundStyle(Theme.warning)
                Button("Сверить учёт") {
                    perform { host in
                        _ = try host.retryAccounting(jobID: job.plan.id, selectedProjects: try selected(job), ownerConfirmed: true)
                        return "Повторён только учёт; шага или облачного запроса не было."
                    }
                }.disabled(!enabled)
            }
        }
    }

    private func status(_ value: EngineeringJobStatus) -> String {
        switch value {
        case .paused: "Ожидает подтверждения"
        case .ready: "Следующий шаг доступен"
        case .awaitingReceipt, .needsReconciliation: "Требуется сверка"
        case .pendingSettlement: "Учёт не завершён"
        case .complete: "Синтетический цикл завершён"
        case .failed: "Сбой"
        case .cancelled: "Отменён"
        case .uncertain: "Исход неизвестен"
        }
    }
    private func operation(_ value: EngineeringOperation) -> String {
        switch value {
        case .readSource: "Метаданные вымышленного исходника"
        case .proposeEdit: "Эскиз вымышленной правки (без записи)"
        case .proposeTests: "Эскиз тестового плана (без запуска)"
        }
    }
    private func receipt(_ value: EngineeringReceipt) -> String {
        switch value.outcome {
        case .sourceMetadata(let digest, let count): "Синтетический размер \(count) Б · SHA-256 \(digest.prefix(10))…"
        case .editPreview(_, let digest): "Синтетический эскиз · SHA-256 \(digest.prefix(10))…"
        case .testPlanPreview(let digest, let count): "Синтетические проверки \(count) · SHA-256 \(digest.prefix(10))…"
        case .failed: "Симуляция не завершена"
        case .unknown: "Подтверждённой квитанции нет"
        }
    }
    private func selected(_ job: EngineeringCheckpoint) throws -> Set<UUID> {
        let id = job.plan.selection.projectID
        guard available, projects.contains(where: { $0.id == id }) else { throw EngineeringIssue.denied }
        return [id]
    }
    private func run(_ job: EngineeringCheckpoint, all: Bool) {
        perform { host in
            let progress = try host.run(jobID: job.plan.id, selectedProjects: try selected(job), ownerConfirmed: true, all: all)
            return "Синтетические квитанции: \(progress.records.count) из \(progress.plan.steps.count). Реальных операций нет."
        }
    }
    private func cancel(_ job: EngineeringCheckpoint) {
        perform { host in
            _ = try host.cancel(jobID: job.plan.id, selectedProjects: try selected(job), ownerConfirmed: true)
            return "Новые шаги заблокированы. Неизвестный результат остаётся неизвестным."
        }
    }
    private func reload() {
        guard available else { jobs = []; return }
        do { jobs = try space.engineeringHost(confidential: confidential).jobs(); issue = nil }
        catch { jobs = []; issue = message(error) }
    }
    private func perform(_ action: (EngineeringDryRunHost) throws -> String) {
        guard available else { jobs = []; return }
        do {
            // Gate the workspace on every click, no retained host across profile switches.
            let host = try space.engineeringHost(confidential: confidential)
            report = try action(host)
            reload()
        } catch {
            reload()
            issue = message(error)
        }
    }
    private func message(_ error: Error) -> String {
        switch error as? EngineeringIssue {
        case .staleCheckpoint: "Контрольная точка изменена другим экземпляром или достигнут предел. Обнови список."
        case .corruptCheckpoint: "Защищённое хранилище недоступно или повреждено. Запись не выполняется."
        case .denied: "Выбор проекта или полномочия не подтверждены."
        case .settlementPending: "Ожидается сверка учёта. Повтор шага запрещён."
        case .wrongState: "Состояние изменилось. Обнови список и выбери доступное действие."
        case .budgetDenied: "Локальный предел симуляции достигнут. Облачные вызовы не выполнялись."
        default: "Операция симуляции не завершена. Проверь контрольную точку."
        }
    }
}
