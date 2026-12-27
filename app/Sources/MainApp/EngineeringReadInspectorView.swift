import SwiftUI
import UniformTypeIdentifiers
import MainCore

/// Real, read-only preview, explicitly separate from simulated engineering
/// plans. No background scan, model context, project import, archive or save.
@MainActor struct EngineeringReadInspectorView: View {
    let space: Workspace
    let confidential: Bool
    var reviewer: EngineeringLocalReviewer? = nil
    var selectedModel: @MainActor () -> LocalProvider.Model = { .compact }
    @State private var session = EngineeringReadSession()
    @State private var workflow = EngineeringAdvisoryWorkflow()
    @State private var projectID: UUID?
    @State private var pickerProject: UUID?
    @State private var pickerProfile: UUID?
    @State private var pickFolder = false
    @State private var issue: String?
    @State private var filter = ""
    @State private var replacement = ""
    @State private var newName = ""
    @State private var newText = ""
    @State private var creating = false
    @State private var createReceipt: EngineeringCreateReceipt?
    @State private var createEpoch: UUID?
    @State private var createProjectRevision: Int?
    @State private var drafting = false
    @State private var analysisOpen = false
    @State private var firstLine = 1
    @State private var lastLine = 1
    @State private var analysisKind: EngineeringAnalysisKind = .risks
    @State private var analysisTask: Task<Void, Never>?
    @State private var analysisTaskID: UUID?

    private var available: Bool {
        !confidential && !space.networked && !space.busy && space.approval == nil
    }
    private var projects: [ProjectItem] { available ? space.projects(confidential: false) : [] }
    private struct ScopeKey: Hashable {
        let profile: UUID
        let available: Bool
        let projects: Set<UUID>
    }
    private var scopeKey: ScopeKey {
        .init(profile: space.navigationIdentity, available: available, projects: Set(projects.map(\.id)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Просмотр реального проекта",
                    subtitle: "Локальный просмотр и отдельное создание нового текстового документа. Не инженерная симуляция.",
                    icon: "folder.badge.gearshape", tint: Theme.signal)
                DashboardTag(title: "Реальное чтение · только на Mac · модель только по явной кнопке", icon: "lock.shield")
                if !available {
                    DashboardEmpty(title: "Просмотр недоступен",
                        subtitle: "Нужен обычный локальный профиль MAIN без конфиденциального режима или текущей операции.", icon: "lock")
                } else {
                    folderControl
                    if let index = session.index, index.projectID == projectID {
                        if workflow.scopeID == nil || (workflow.scopeID == index.scopeID && workflow.projectID == index.projectID) {
                            workflowPanel(index)
                        }
                        createPanel(index)
                        listing(index)
                        if let preview = session.preview, preview.scopeID == index.scopeID {
                            previewPanel(preview)
                            if drafting { patchPanel(preview, projectID: index.projectID) }
                            if analysisOpen { analysisPanel(preview, projectID: index.projectID) }
                        }
                    }
                    if let receipt = createReceipt {
                        Label("Создан новый файл: " + receipt.name + " · " + String(receipt.byteCount) + " Б", systemImage: "checkmark.circle")
                            .font(.callout).foregroundStyle(Theme.accent)
                        Text("SHA-256: " + receipt.sha256).font(.system(.caption2, design: .monospaced))
                        Text("Доступ к папке закрыт. Для следующей операции выбери папку заново.").font(.caption)
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(Theme.warning)
                    }
                }
            }
            .padding(24).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            defer { pickerProject = nil; pickerProfile = nil }
            guard available, pickerProfile == space.navigationIdentity, let selected = pickerProject,
                  selected == projectID, projects.contains(where: { $0.id == selected }) else {
                revoke(); return
            }
            switch result {
            case .success(let urls):
                guard urls.count == 1, let url = urls.first else { issue = "Выбери ровно одну папку."; return }
                do {
                    try session.openSelected(url, projectID: selected, ownerConfirmed: true)
                    issue = nil
                } catch { issue = message(error) }
            case .failure:
                // No picker path, raw NSError or file contents are logged.
                issue = "Папка не выбрана или недоступна."
            }
        }
        .onChange(of: newName) { _, _ in session.invalidateCreate() }
        .onChange(of: Data(newText.utf8)) { old, new in
            session.invalidateCreate()
            if new.count > EngineeringCreatePolicy.limit {
                newText = String(data: old, encoding: .utf8) ?? ""
                issue = "Документ не может превышать 16 КиБ."
            }
        }
        .onChange(of: space.dialogueObservationEpoch) { _, _ in session.invalidateCreate() }
        .onChange(of: space.generation) { _, _ in session.invalidateCreate() }
        .onChange(of: projectID) { _, _ in revoke() }
        .onChange(of: session.index?.scopeID) { old, new in
            if old != new { session.invalidateCreate() }
            if old != new, workflow.scopeID != nil, workflow.scopeID != new {
                workflow.revoke()
                cancelAnalysis()
            }
        }
        .onChange(of: session.preview?.revision) { _, _ in
            clearDraft()
            if let draft = session.analysisDraft, workflow.ownsDraft(draft.id),
               draft.binding.readRevision == session.preview?.revision {
                // prepareNext intentionally reopened the approved row.
                analysisOpen = true
            } else { closeAnalysis() }
        }
        .onChange(of: firstLine) { _, _ in cancelAnalysis() }
        .onChange(of: lastLine) { _, _ in cancelAnalysis() }
        .onChange(of: analysisKind) { _, _ in cancelAnalysis() }
        .onChange(of: selectedModel().rawValue) { _, modelID in
            if let planned = workflow.modelID, planned != modelID { workflow.stop(session: session) }
            cancelAnalysis()
        }
        .onChange(of: Data(replacement.utf8)) { old, new in
            session.invalidatePatch()
            if new.count > EngineeringReadPolicy.fileLimit {
                replacement = String(data: old, encoding: .utf8) ?? ""
                issue = "Черновик превышает 64 КиБ; изменение не принято."
            }
        }
        .onChange(of: scopeKey) { old, new in
            if !new.available || old.profile != new.profile || projectID.map({ !new.projects.contains($0) }) == true {
                revoke()
                projectID = nil
            }
        }
        .onDisappear {
            revoke()
            projectID = nil
        }
    }

    private var folderControl: some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Text("Явный доступ только на время просмотра").font(.headline)
            Text("Сначала выбери карточку проекта MAIN, затем конкретную папку в системном окне. Список содержит только ограниченные метаданные подходящих исходников. Текст читается при отдельном выборе строки, никуда не передаётся и не сохраняется.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Picker("Проект MAIN", selection: $projectID) {
                Text("Выбрать проект").tag(Optional<UUID>.none)
                ForEach(projects) { item in Text(item.title).tag(Optional(item.id)) }
            }
            HStack {
                Button(session.isOpen ? "Выбрать другую папку…" : "Выбрать папку и показать список…") {
                    guard available, let projectID, projects.contains(where: { $0.id == projectID }) else { return }
                    revoke()
                    pickerProject = projectID; pickerProfile = space.navigationIdentity
                    pickFolder = true
                }.buttonStyle(.borderedProminent).disabled(projectID == nil)
                if session.isOpen {
                    Button("Закрыть доступ") { revoke() }
                }
            }
            Text("Скрытые папки, ссылки, зависимости, подозрительные имена и неподдерживаемые форматы исключаются. Проверка текста консервативна, но не гарантирует обнаружение всех секретов. Не выбирай папки с конфиденциальными данными.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func createPanel(_ index: EngineeringReadIndex) -> some View {
        DashboardCard(tint: Theme.signal, emphasized: creating) {
            HStack {
                Text("Новый документ").font(.headline)
                Spacer()
                Button(creating ? "Отмена" : "Создать…") {
                    session.invalidateCreate()
                    createReceipt = nil
                    creating.toggle()
                    newName = ""; newText = ""
                }.disabled(analysisTask != nil)
            }
            if creating {
                Text("Только новый .md или .txt в корне выбранной папки; не более 16 КиБ. Существующий файл никогда не перезаписывается.")
                    .font(.callout).foregroundStyle(Theme.secondary)
                TextField("Например, Notes.md", text: $newName).textFieldStyle(.roundedBorder)
                TextEditor(text: $newText).font(.system(.body, design: .monospaced))
                    .frame(minHeight: 140)
                if let draft = session.createPreview {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: "Проверь перед записью: " + draft.name).font(.headline)
                        Text(verbatim: "Папка: " + draft.rootPath).font(.caption).textSelection(.enabled)
                        Text(String(draft.byteCount) + " Б · SHA-256 " + draft.sha256)
                            .font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        ScrollView {
                            Text(verbatim: draft.text).font(.system(.body, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 230)
                        Text("Запись только на Mac. При сбое может остаться новый неполный файл. MAIN не удаляет и не повторяет запись автоматически.")
                            .font(.caption).foregroundStyle(Theme.warning)
                        Button("Записать именно этот новый файл") {
                            guard available, projectID == index.projectID, analysisTask == nil,
                                  let epoch = createEpoch, let revision = createProjectRevision else { return }
                            do {
                                let done = try space.commitEngineeringCreate(session: session, preview: draft,
                                    expectedEpoch: epoch, expectedProjectRevision: revision, name: newName, text: newText,
                                    confidential: confidential, ownerConfirmed: true)
                                newName = ""; newText = ""; creating = false
                                createReceipt = done
                                issue = nil
                            } catch { issue = message(error) }
                        }.buttonStyle(.borderedProminent)
                        .disabled(analysisTask != nil || draft.generation != space.generation)
                    }
                } else {
                    Button("Подготовить точный предпросмотр") {
                        guard available, projectID == index.projectID, analysisTask == nil,
                              let item = projects.first(where: { $0.id == index.projectID }) else { return }
                        do {
                            createEpoch = space.dialogueObservationEpoch; createProjectRevision = item.revision
                            _ = try session.prepareCreate(scopeID: index.scopeID, projectID: index.projectID,
                                profileID: space.navigationIdentity, generation: space.generation,
                                name: newName, text: newText, ownerConfirmed: true)
                            issue = nil
                        } catch { issue = message(error) }
                    }.buttonStyle(.borderedProminent)
                    .disabled(newName.isEmpty || newText.isEmpty || analysisTask != nil)
                }
            }
        }
    }

    /// One volatile, sequential plan per selected folder. It only stores
    /// queue metadata; every actual excerpt must be reopened and reviewed.
    private func workflowPanel(_ index: EngineeringReadIndex) -> some View {
        let summary = workflow.summary
        return DashboardCard(tint: Theme.signal, emphasized: !workflow.steps.isEmpty) {
            HStack {
                Text("План локальных консультаций").font(.headline)
                Spacer()
                DashboardTag(title: "\(workflow.steps.count)/3 шага · только Mac", icon: "list.bullet.rectangle")
            }
            Text("Открой 1–3 нужных фрагмента, подготовь запросы и добавь их в план. Каждый шаг заново показывает точный текст, затем ожидает отдельного подтверждения. Без автоматического повтора, облака, записи или исполнения.")
                .font(.callout).foregroundStyle(Theme.secondary)
            if workflow.steps.isEmpty {
                Text("Пока план пуст. Добавление доступно в обычном предпросмотре локального запроса.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else {
                Text("Область #\(String(index.scopeID.uuidString.prefix(8))) · модель " + (workflow.modelID ?? "—"))
                    .font(.caption).foregroundStyle(Theme.secondary)
                ForEach(Array(workflow.steps.enumerated()), id: \.offset) { number, step in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(number + 1). \(step.relativePath) · \(step.firstLine)–\(step.lastLine)")
                                    .font(.callout.weight(.medium))
                                Text(step.kind.title + " · \(step.byteCount) Б")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            DashboardTag(title: advisoryStatus(step.status), tint: step.status == .completed ? Theme.accent : Theme.secondary)
                        }
                        Text("SHA-256 фрагмента: " + step.excerptSHA256)
                            .font(.system(.caption2, design: .monospaced)).foregroundStyle(Theme.secondary)
                        if let receipt = step.receipt {
                            Text("Отчёт модели: вход " + (receipt.sample.inputTokens.map(String.init) ?? "неизвестно") +
                                 " · ответ " + (receipt.sample.outputTokens.map(String.init) ?? "неизвестно"))
                                .font(.caption).foregroundStyle(Theme.secondary)
                        } else if step.authorizedAttempt {
                            Text("Попытка разрешена; квитанция транспорта пока неизвестна.")
                                .font(.caption).foregroundStyle(Theme.warning)
                        }
                        if let result = step.result, step.status == .completed {
                            DisclosureGroup("Проверенная квитанция консультации") {
                                VStack(alignment: .leading, spacing: 6) {
                                    advisory("Краткий вывод", result.summary)
                                    advisory("Возможные риски", result.risks)
                                    advisory("Предлагаемые проверки", result.checks)
                                }
                            }
                        }
                    }.padding(6).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                }
                DashboardBar(fraction: Double(summary.completed + summary.failed + summary.stale + summary.cancelled) /
                    Double(max(1, summary.planned)), tint: Theme.signal)
                Text("Завершено \(summary.completed) · ошибка \(summary.failed) · устарело \(summary.stale) · отменено \(summary.cancelled). Разрешено попыток \(summary.authorizedAttempts)/3; квитанций транспорта \(summary.transportReceipts).")
                    .font(.caption)
                Text("Учтённые токены только этих шагов: вход \(summary.reportedInputTokens), ответ \(summary.reportedOutputTokens). Попытки без сведений: \(summary.unknownInputAttempts)/\(summary.unknownOutputAttempts).")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if summary.terminal {
                    DashboardTag(title: "Итог плана: только фактические завершённые консультации", icon: "checkmark.circle")
                } else {
                    HStack {
                        Button("Показать следующий фрагмент") { showNextAdvisory(index) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!workflow.canPrepareNext || analysisTask != nil || workflow.modelID != selectedModel().rawValue)
                        if !workflow.stopped {
                            Button("Остановить план", role: .cancel) {
                                workflow.stop(session: session)
                                closeAnalysis()
                            }
                        }
                        if !workflow.sealed {
                            Button("Очистить черновик плана") {
                                do { try workflow.clearUnstarted(ownerConfirmed: true); issue = nil }
                                catch { issue = message(error) }
                            }
                        }
                    }
                }
                Text("План действует только в выбранной папке и текущем сеансе. Обновление списка, закрытие папки или приложения удаляет план и результаты. Автоматического возобновления нет.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func advisoryStatus(_ value: EngineeringAdvisoryStepStatus) -> String {
        switch value {
        case .pending: "Ожидает показа"
        case .awaitingApproval: "Проверь запрос"
        case .running: "Локальный шаг"
        case .completed: "Консультация получена"
        case .failed: "Ошибка"
        case .stale: "Исходник устарел"
        case .cancelled: "Отменён"
        }
    }

    private func showNextAdvisory(_ index: EngineeringReadIndex) {
        guard available, index.projectID == projectID, analysisTask == nil else { return }
        do {
            clearDraft()
            _ = try workflow.prepareNext(session: session, modelID: selectedModel().rawValue, ownerConfirmed: true)
            analysisOpen = true
            issue = nil
        } catch { issue = message(error) }
    }

    private func listing(_ index: EngineeringReadIndex) -> some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = index.entries.filter { query.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(query) }
        return DashboardCard {
            HStack {
                Text("Доступные текстовые файлы · \(index.entries.count)").font(.headline)
                Spacer()
                Button("Обновить список") {
                    guard available, index.projectID == projectID else { revoke(); return }
                    do { try session.refresh(projectID: index.projectID, ownerConfirmed: true); issue = nil }
                    catch { issue = message(error) }
                }
            }
            Text("Пропущено: \(index.omitted). " +
                 (index.truncated ? "Список ограничен глубиной, числом записей или доступностью подпапок." : "Показаны только разрешённые форматы."))
                .font(.caption).foregroundStyle(Theme.secondary)
            TextField("Фильтр по относительному имени", text: $filter)
                .textFieldStyle(.roundedBorder)
            if rows.isEmpty {
                Text("В пределах текущего безопасного просмотра файлы не найдены.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { entry in
                            Button {
                                guard available, index.projectID == projectID else { revoke(); return }
                                do {
                                    try session.readSelected(scopeID: index.scopeID, projectID: index.projectID,
                                                             entryID: entry.id, ownerConfirmed: true)
                                    issue = nil
                                } catch { issue = message(error) }
                            } label: {
                                HStack {
                                    Image(systemName: "doc.text")
                                    Text(verbatim: entry.relativePath).font(.system(.callout, design: .monospaced))
                                        .lineLimit(2)
                                    Spacer()
                                    Text("\(entry.byteCount) Б").font(.caption).foregroundStyle(Theme.secondary)
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                                .padding(7).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 420)
            }
        }
    }

    private func previewPanel(_ preview: EngineeringReadPreview) -> some View {
        DashboardCard(tint: Theme.signal) {
            HStack {
                Text(verbatim: preview.entry.relativePath).font(.headline)
                Spacer()
                Button(drafting ? "Закрыть черновик" : "Подготовить правку") {
                    if drafting { clearDraft() }
                    else { closeAnalysis(); replacement = preview.text; drafting = true }
                }
                Button(analysisOpen ? "Закрыть анализ" : "Локальный анализ") {
                    if analysisOpen { closeAnalysis() }
                    else {
                        clearDraft()
                        firstLine = 1
                        lastLine = max(1, min(20, session.analysisLineCount))
                        analysisOpen = true
                    }
                }
                Button("Закрыть текст") { session.clearPreview(); clearDraft(); closeAnalysis() }
            }
            HStack {
                Button("Проверить файл без модели") {
                    guard available, let index = session.index, index.projectID == projectID else {
                        session.clearFileCheck(); return
                    }
                    do {
                        try session.checkSelectedFile(scopeID: index.scopeID, projectID: index.projectID,
                            entryID: preview.entry.id, readRevision: preview.revision, ownerConfirmed: true)
                        issue = nil
                    } catch { issue = message(error) }
                }.buttonStyle(.bordered).disabled(session.analysisRunning)
                if session.fileCheckReport != nil {
                    Button("Скрыть отчёт") { session.clearFileCheck() }
                }
            }
            if let report = session.fileCheckReport, report.binding.readRevision == preview.revision {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Снимок проверки · " + report.checkedAt.formatted(date: .omitted, time: .standard))
                        .font(.subheadline.bold())
                    Text(report.jsonStatus.label + (report.jsonErrorLine.map { " · строка \($0)" } ?? ""))
                    Text("SHA-256: " + report.sha256).font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                    Text("Эвристика оформления, не компиляция и не проверка схемы JSON. Повторите проверку после изменения файла.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    if report.findings.isEmpty { Text("Выбранные признаки оформления не обнаружены.").font(.caption) }
                    ForEach(Array(report.findings.enumerated()), id: \.offset) { _, finding in
                        Text("Строка \(finding.line): " + finding.kind.label).font(.caption)
                    }
                    if report.omittedFindings > 0 {
                        Text("Дополнительно: \(report.omittedFindings) признаков скрыто лимитом.").font(.caption)
                    }
                }
            }
            Text("Локальная временная копия · \(preview.entry.byteCount) Б · без сохранения")
                .font(.caption).foregroundStyle(Theme.secondary)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: preview.text.isEmpty ? "(пустой файл)" : preview.text)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }.frame(minHeight: 90, maxHeight: 420)
        }
    }
    /// One-file replacement draft; no disk write route. Show every diff
    /// row and explicit whitespace/line-ending representation.
    private func patchPanel(_ preview: EngineeringReadPreview, projectID: UUID) -> some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Text("Черновик правки одного файла · без записи").font(.headline)
            Text("Измени локальный черновик. MAIN проверит исходный inode, точные байты, выбранный проект и текущий сеанс, затем покажет полный diff. На диск ничего не записывается.")
                .font(.callout).foregroundStyle(Theme.secondary)
            TextEditor(text: $replacement)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 140, maxHeight: 260)
                .accessibilityLabel("Временный текст замены")
            Text("Размер замены: \(replacement.utf8.count) Б. До 512 строк на исходник/замену.")
                .font(.caption).foregroundStyle(Theme.secondary)
            HStack {
                Button("Показать полный diff") {
                    guard available, projectID == self.projectID else { revoke(); return }
                    do {
                        _ = try session.preparePatch(scopeID: preview.scopeID, projectID: projectID, entryID: preview.entry.id,
                            readRevision: preview.revision, replacement: replacement, ownerConfirmed: true)
                        issue = nil
                    } catch { issue = message(error) }
                }.buttonStyle(.borderedProminent)
                    .disabled(replacement.utf8.count > EngineeringReadPolicy.fileLimit)
                Button("Сбросить черновик") {
                    session.invalidatePatch(); replacement = preview.text; issue = nil
                }
            }
            if let patch = session.patch, patch.binding.readRevision == preview.revision {
                diffPanel(patch, preview: preview, projectID: projectID)
            }
            Text("Перезапись исходника недоступна: обычное атомарное переименование не гарантирует, что другой редактор не изменил файл между проверкой и заменой. Ты можешь перенести текст вручную; MAIN не выдаёт проверку за выполненную правку.")
                .font(.caption).foregroundStyle(Theme.warning)
        }
    }

    private func diffPanel(_ patch: EngineeringPatchPreview, preview: EngineeringReadPreview, projectID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("−\(patch.removed) / +\(patch.added) строк · \(patch.baseBytes) → \(patch.replacementBytes) Б")
                .font(.headline)
            Text("· пробел · ⇥ табуляция · LF/CRLF/EOF окончание строки · \\u{…} невидимый/комбинирующий символ")
                .font(.caption).foregroundStyle(Theme.secondary)
            Text("Исходник SHA-256: " + patch.baseSHA256).font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Theme.secondary)
            Text("Замена SHA-256: " + patch.replacementSHA256).font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Theme.secondary)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(patch.rows) { row in
                        HStack(alignment: .top, spacing: 6) {
                            Text(row.oldLine.map(String.init) ?? "·").frame(width: 34, alignment: .trailing)
                            Text(row.newLine.map(String.init) ?? "·").frame(width: 34, alignment: .trailing)
                            Text(row.kind.rawValue).frame(width: 15)
                            Text(verbatim: row.visibleText.isEmpty ? " " : row.visibleText)
                            Text("⟦" + row.ending.rawValue + " · " + String(row.byteCount) + " Б⟧")
                                .foregroundStyle(Theme.secondary)
                        }.font(.system(.caption, design: .monospaced))
                        .foregroundStyle(row.kind == .removed ? Theme.warning : row.kind == .added ? Theme.accent : Theme.secondary)
                    }
                }.padding(7)
            }.frame(minHeight: 90, maxHeight: 440)
            Button("Проверить актуальность этого diff") {
                guard available, projectID == self.projectID else { revoke(); return }
                do {
                    _ = try session.verifyPatch(previewID: patch.id, scopeID: preview.scopeID, projectID: projectID,
                        entryID: preview.entry.id, readRevision: preview.revision, replacement: replacement, ownerConfirmed: true)
                    issue = nil
                } catch { issue = message(error) }
            }
            if let verification = session.verification, verification.previewID == patch.id {
                Label("Основание совпало на момент проверки. Запись не выполнялась.", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(Theme.accent)
                Text(verification.checkedAt.formatted(date: .omitted, time: .standard))
                    .font(.caption2).foregroundStyle(Theme.secondary)
                patchHandoffPanel(patch, preview: preview, projectID: projectID)
            }
        }
    }

    private func patchHandoffPanel(_ patch: EngineeringPatchPreview, preview: EngineeringReadPreview,
                                   projectID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Новый независимый .patch · исходник не меняется").font(.subheadline.bold())
            Text("Точный снимок полного diff, до 16 КиБ. MAIN не применяет patch, не запускает git/код и не обещает совместимость с каждым внешним редактором.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if session.isPatchHandoffPrepared, let draft = session.createPreview {
                Text(verbatim: draft.name).font(.caption.weight(.medium))
                Text(verbatim: "Папка: " + draft.rootPath).font(.caption).textSelection(.enabled)
                Text(String(draft.byteCount) + " Б · SHA-256 " + draft.sha256)
                    .font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: draft.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.frame(maxHeight: 180)
                Text("Перед и после создания сверяются исходные байты. При неопределённом результате проверь папку: MAIN не удаляет и не повторяет запись.")
                    .font(.caption).foregroundStyle(Theme.warning)
                HStack {
                    Button("Записать именно этот новый .patch") {
                        guard available, projectID == self.projectID, analysisTask == nil,
                              session.patchHandoffMatchesReplacement(replacement),
                              let epoch = createEpoch, let revision = createProjectRevision else {
                            session.invalidateCreate(); return
                        }
                        do {
                            createReceipt = try space.commitEngineeringCreate(session: session, preview: draft,
                                expectedEpoch: epoch, expectedProjectRevision: revision, name: draft.name, text: draft.text,
                                confidential: confidential, ownerConfirmed: true)
                            issue = nil
                        } catch { issue = message(error) }
                    }.buttonStyle(.borderedProminent)
                        .disabled(analysisTask != nil || draft.generation != space.generation)
                    Button("Отмена") { session.invalidateCreate() }
                }
            } else {
                Button("Предпросмотр нового .patch") {
                    guard available, projectID == self.projectID, analysisTask == nil,
                          let item = projects.first(where: { $0.id == projectID }) else { return }
                    creating = false; createReceipt = nil
                    do {
                        createEpoch = space.dialogueObservationEpoch; createProjectRevision = item.revision
                        _ = try session.preparePatchHandoff(previewID: patch.id, scopeID: preview.scopeID,
                            projectID: projectID, entryID: preview.entry.id, readRevision: preview.revision,
                            replacement: replacement, profileID: space.navigationIdentity,
                            generation: space.generation, ownerConfirmed: true)
                        issue = nil
                    } catch { issue = message(error) }
                }.buttonStyle(.bordered).disabled(analysisTask != nil)
            }
        }
    }

    /// Separate owner-selected source analysis; no patch editor content,
    /// project context, memory or cloud provider runs through this panel.
    private func analysisPanel(_ preview: EngineeringReadPreview, projectID: UUID) -> some View {
        let lineCount = session.analysisLineCount
        let model = selectedModel()
        let stepPrepared = session.analysisDraft.map { workflow.ownsDraft($0.id) } ?? false
        return DashboardCard(tint: Theme.signal, emphasized: true) {
            Text("Локальная консультация по фрагменту").font(.headline)
            Text("Выбери строки исходного файла (не черновика правки), проверь точный запрос и отдельно разреши один вызов установленной Qwen на Mac. Это советы, а не исправление файла или запуск теста.")
                .font(.callout).foregroundStyle(Theme.secondary)
            DashboardTag(title: "Только 127.0.0.1 · \(model.title) · без облака", icon: "lock.shield")
            if stepPrepared {
                DashboardTag(title: "Шаг плана · точный фрагмент восстановлен", icon: "list.bullet.rectangle")
                Text("Диапазон и цель этого шага зафиксированы при добавлении. Сверь исходник и JSON перед отдельным запуском.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else if lineCount == 0 {
                Text("Файл пуст или имеет неподдерживаемые окончания строк. Анализ недоступен.").font(.caption)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Stepper("Первая строка: \(firstLine)", value: $firstLine, in: 1...max(1,lineCount))
                    Stepper("Последняя строка: \(lastLine)", value: $lastLine, in: 1...max(1,lineCount))
                    Picker("Цель", selection: $analysisKind) {
                        ForEach(EngineeringAnalysisKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    Text("Строк в файле: \(lineCount) · максимум 40 строк / 2 000 Б выбранного текста.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Button("Подготовить локальный запрос") {
                        guard available, projectID == self.projectID else { revoke(); return }
                        do {
                            _ = try session.prepareAnalysis(scopeID: preview.scopeID, projectID: projectID,
                                entryID: preview.entry.id, readRevision: preview.revision,
                                firstLine: firstLine, lastLine: lastLine, kind: analysisKind,
                                modelID: model.rawValue, ownerConfirmed: true)
                            issue = nil
                        } catch { issue = message(error) }
                    }.buttonStyle(.borderedProminent)
                        .disabled(firstLine > lastLine || lastLine - firstLine >= EngineeringAnalysisPolicy.maxLines)
                }.disabled(session.analysisRunning)
            }
            if let draft = session.analysisDraft, draft.binding.readRevision == preview.revision {
                analysisPayload(draft, model: model)
            }
            if let result = session.analysisResult {
                VStack(alignment: .leading, spacing: 8) {
                    DashboardTag(title: "Консультация · действий не выполнялось", icon: "text.bubble")
                    advisory("Краткий вывод", result.summary)
                    advisory("Возможные риски", result.risks)
                    advisory("Предлагаемые проверки", result.checks)
                }
            }
            if let reviewer {
                Text("Локальный инженерный учёт сеанса: запросов \(reviewer.totals.requests), завершено \(reviewer.totals.completed), ошибок \(reviewer.totals.failed), отменено \(reviewer.totals.cancelled). Токены вход \(reviewer.totals.inputTokens), ответ \(reviewer.totals.outputTokens); неизвестно: \(reviewer.totals.unknownInput)/\(reviewer.totals.unknownOutput).")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func analysisPayload(_ draft: EngineeringAnalysisDraft, model: LocalProvider.Model) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Проверь перед отправкой · строки \(draft.firstLine)–\(draft.lastLine) · \(draft.byteCount) Б")
                .font(.headline)
            Text("SHA-256 фрагмента: " + draft.excerptSHA256)
                .font(.system(.caption2, design: .monospaced)).foregroundStyle(Theme.secondary)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: draft.excerpt).font(.system(.caption, design: .monospaced)).padding(6)
            }.frame(maxHeight: 140)
            Text("Точный JSON user-сообщения:").font(.caption.weight(.medium))
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: draft.payload).font(.system(.caption, design: .monospaced)).padding(6)
            }.frame(maxHeight: 130)
            DisclosureGroup("Фиксированная системная инструкция") {
                Text(verbatim: draft.instructions).font(.caption)
            }
            Text("Модель: " + draft.modelID + " · максимум 384 токена ответа. Ни путь, ни имя проекта, ни память, ни другие файлы не отправляются.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if !workflow.ownsDraft(draft.id), !session.analysisRunning, session.analysisResult == nil {
                Button("Добавить фрагмент в план (без запуска)") {
                    do {
                        try workflow.append(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
                        issue = nil
                    } catch { issue = message(error) }
                }.disabled(!workflow.canAppend(draft, modelID: model.rawValue))
            }
            if let reviewer {
                HStack {
                    Button(workflow.ownsDraft(draft.id) ? "Выполнить этот шаг" : "Проанализировать локально") { launchAnalysis(draft, reviewer: reviewer, model: model) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.analysisRunning || session.analysisResult != nil || reviewer.busy || draft.modelID != model.rawValue ||
                            (workflow.sealed && !workflow.summary.terminal && !workflow.ownsDraft(draft.id)))
                    if session.analysisRunning {
                        ProgressView().controlSize(.small)
                        Button("Отменить") { cancelAnalysis() }
                    } else { Button("Очистить запрос") { cancelAnalysis() } }
                }
                Text("Модель должна уже работать на Mac; MAIN не запускает загрузку модели и не переключается на облако.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else {
                Text("Доступен только предпросмотр запроса: локальный анализатор не подключён.")
                    .font(.caption).foregroundStyle(Theme.warning)
                Button("Очистить запрос") { cancelAnalysis() }
            }
        }
    }

    private func advisory(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            Text(verbatim: text).font(.callout).foregroundStyle(Theme.secondary)
        }
    }

    private func launchAnalysis(_ draft: EngineeringAnalysisDraft, reviewer: EngineeringLocalReviewer, model: LocalProvider.Model) {
        guard available, projectID == draft.binding.projectID, selectedModel() == model, analysisTask == nil else { return }
        let planned = workflow.ownsDraft(draft.id)
        guard planned || !workflow.sealed || workflow.summary.terminal else {
            issue = "Сначала закончи или останови текущий план консультаций."
            return
        }
        do {
            let run: EngineeringAnalysisRun
            if planned { run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true) }
            else { run = try session.beginAnalysis(draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true) }
            analysisTaskID = run.id
            analysisTask = Task { @MainActor in
                defer {
                    if analysisTaskID == run.id { analysisTask = nil; analysisTaskID = nil }
                }
                var receipt: EngineeringLocalReviewReceipt?
                do {
                    let result = try await reviewer.review(run, model: model, valid: {
                        guard available, projectID == draft.binding.projectID, selectedModel() == model else { return false }
                        return planned ? workflow.current(session: session, run: run, modelID: model.rawValue) :
                            session.analysisCurrent(run, modelID: model.rawValue)
                    }, authorizeDispatch: {
                        guard available, projectID == draft.binding.projectID, selectedModel() == model else { return false }
                        return planned ? workflow.claim(session: session, run: run, modelID: model.rawValue) :
                            session.claimAnalysis(run, modelID: model.rawValue)
                    })
                    receipt = reviewer.takeReceipt(for: run.id)
                    guard !Task.isCancelled, available, projectID == draft.binding.projectID,
                          selectedModel() == model else { throw EngineeringAnalysisIssue.cancelled }
                    if planned {
                        try workflow.complete(session: session, run: run, modelID: model.rawValue, result: result, receipt: receipt)
                    } else { try session.completeAnalysis(run, modelID: model.rawValue, result: result) }
                    if analysisTaskID == run.id { issue = nil }
                } catch {
                    if receipt == nil { receipt = reviewer.takeReceipt(for: run.id) }
                    if planned {
                        let safe = error as? EngineeringAnalysisIssue
                        let status: EngineeringAdvisoryStepStatus = Task.isCancelled || safe == .cancelled ? .cancelled :
                            (safe == .stale || safe == .changedSource ? .stale : .failed)
                        workflow.fail(session: session, run: run, status: status, receipt: receipt)
                    } else { session.failAnalysis(run) }
                    if analysisTaskID == run.id, !Task.isCancelled { issue = message(error) }
                }
            }
        } catch { issue = message(error) }
    }

    private func cancelAnalysis() {
        workflow.cancelCurrent(session: session)
        analysisTask?.cancel()
        analysisTask = nil
        analysisTaskID = nil
        session.clearAnalysis()
    }
    private func closeAnalysis() {
        cancelAnalysis()
        analysisOpen = false
    }

    private func clearDraft() {
        session.invalidatePatch()
        replacement = ""
        drafting = false
    }
    private func revoke() {
        closeAnalysis()
        workflow.revoke()
        clearDraft()
        session.revoke()
        filter = ""
        newName = ""; newText = ""; creating = false; createReceipt = nil; createEpoch = nil; createProjectRevision = nil
        issue = nil
        pickerProject = nil; pickerProfile = nil
    }
    private func message(_ error: Error) -> String {
        if let create = error as? EngineeringCreateIssue {
            return switch create {
            case .denied, .stale: "Предпросмотр устарел или запись не разрешена. Подготовь новый."
            case .invalidName: "Разрешено новое простое имя документа .md или .txt в корне папки."
            case .invalidText: "Текст пуст, слишком велик, содержит запрещённые знаки или признаки секретов."
            case .exists: "Такое имя уже существует. Ничего не перезаписано."
            case .changed: "Папка изменилась или недоступна. Новый файл не открыт; проверь выбор."
            case .uncertain: "Создание началось, но результат не подтверждён. Возможен неполный файл. Проверь папку вручную; повторов и удаления нет."
            }
        }
        if let workflowError = error as? EngineeringAdvisoryIssue {
            switch workflowError {
            case .denied, .wrongScope: return "План больше не относится к текущему проекту или сеансу."
            case .wrongModel: return "Модель плана изменилась. Автоматической замены модели нет."
            case .duplicate: return "Этот фрагмент с такой же целью уже в плане."
            case .full, .sealed: return "План ограничен тремя шагами и фиксируется после начала."
            case .changedExcerpt: return "Фрагмент изменился или недоступен. Шаг не отправлен."
            case .missingReceipt: return "Локальный ответ не имеет подтверждённой квитанции этого шага."
            case .wrongState: return "Сейчас этот шаг нельзя запустить."
            }
        }
        if let analysis = error as? EngineeringAnalysisIssue {
            switch analysis {
            case .denied, .stale: return "Сеанс, выбранная модель или подтверждение запроса устарели."
            case .changedSource: return "Исходник изменился. Анализ не выполнен или результат отброшен; открой файл снова."
            case .invalidRange: return "Выбран некорректный диапазон строк."
            case .tooLarge: return "Фрагмент или полный JSON-запрос превышает безопасный предел; выбери меньше строк."
            case .busy: return "Локальная модель уже занята анализом."
            case .unavailable: return "Запусти уже установленную локальную модель в MAIN и проверь её доступность. Ничего не скачано, облако не использовалось."
            case .invalidResponse: return "Модель не вернула полный безопасный совет. Автоматического повтора нет."
            case .cancelled: return "Локальный анализ отменён."
            }
        }
        if let patch = error as? EngineeringPatchIssue {
            switch patch {
            case .denied, .stalePreview: return "Сеанс, проект или исходный предпросмотр устарел. Открой файл снова."
            case .changedBase: return "Исходный файл изменился. Черновик diff недействителен; обнови список и открой файл снова."
            case .executable: return "Черновики правок исполняемых файлов и файлов со специальными правами заблокированы."
            case .noChanges: return "Текст замены совпадает с исходником."
            case .tooComplex: return "Для полного безопасного diff файл или отдельная строка слишком велики."
            case .unsupportedLineEnding: return "Формат окончаний строк нельзя отобразить без потерь; diff не построен."
            case .changedReplacement: return "Черновик изменился после построения diff. Построй новый."
            case .unsafeHandoffPath: return "Экспорт .patch поддерживает только однозначные ASCII-имена без пробелов. Diff можно просмотреть вручную."
            }
        }
        return switch error as? EngineeringReadIssue {
        case .unsafeRoot: "Небезопасная или слишком широкая папка, путь со ссылкой либо недоступным предком. Выбери непосредственно каталог проекта."
        case .unsafePath, .denied: "Доступ к этому имени или действию не разрешён."
        case .staleSelection: "Снимок или выбор проекта устарел. Обнови список."
        case .changed: "Файл изменился после получения списка или заменён. Текст не прочитан; обнови список."
        case .tooLarge: "Файл превысил ограничение безопасного просмотра."
        case .unsupportedText: "Содержимое не является допустимым текстом UTF-8."
        case .sensitiveText: "В тексте обнаружены признаки конфиденциальных данных. Предпросмотр заблокирован."
        default: "Файл или папка недоступны. Содержимое не сохранено."
        }
    }
}
