import SwiftUI
import MainCore
import MainDomain

/// The planner may propose titles using explicitly requested local Qwen.
/// The executor never runs a generated shell command, sends a network action,
/// or allows a model to mint its own approval.
struct AgentMissionView: View {
    let main: Client
    let space: Workspace
    let request: AgentMissionRequest
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""
    @State private var steps: [AgentMissionStep] = []
    @State private var projectID: UUID?
    @State private var newProjectTitle = ""
    @State private var review: Workspace.AgentBatchReview?
    @State private var outcome: Workspace.AgentBatchOutcome?
    @State private var error: String?
    @State private var status: String?
    @State private var planning: Task<Void, Never>?
    @State private var planningGeneration = UUID()
    @State private var contextOpen = false
    @State private var includeLocalContext = false
    @State private var confirmedCloudGoal = false
    @State private var localContext: Workspace.AgentLocalContext?
    @State private var memoryOpen = false
    @State private var memoryWords = ""
    @State private var memoryPreview: Workspace.AgentMemoryPreview?
    @State private var memorySelection: Set<AgentMemoryTool.Selection> = []
    @State private var memoryOnce = false
    @State private var memoryDerived = false
    @State private var didLoad = false

    private var allowed: Bool {
        main.workspace === space && !main.confidential && !main.inLab && main.mode != .demo && !space.networked
    }
    private var blocked: Bool { !allowed || main.locked || space.approval != nil || planning != nil }
    private var projects: [ProjectItem] { allowed ? space.projects(confidential: false) : [] }
    private var selectedProject: ProjectItem? { projects.first { $0.id == projectID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                DashboardTitle(title: "Поручения", subtitle: "Сформировать план, проверить шаги, выполнить вместе", icon: "checklist.checked")
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть поручение")
            }
            if !allowed {
                DashboardEmpty(title: "Поручения недоступны", subtitle: "Нужен обычный локальный профиль MAIN.", icon: "lock")
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let outcome { finished(outcome) }
                        else if let review { reviewCard(review) }
                        else { editor }
                        if let status { Text(verbatim: status).font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
                        if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(22).frame(minWidth: 480, idealWidth: 760, minHeight: 420, idealHeight: 680)
        .background(Theme.background)
        .onAppear {
            guard !didLoad else { return }; didLoad = true
            goal = request.goal
            includeLocalContext = space.agentUseLocalContext
            localContext = includeLocalContext ? space.agentLocalContext(confidential: main.confidential) : nil
            if !goal.isEmpty {
                if parseLiteral(showError: false) {
                    if request.executeRequested && space.agentAutoLocalCreation { prepare(autoRequested: true) }
                } else if request.executeRequested && space.agentAutoLocalCreation {
                    generate(autoRequested: true)
                }
            }
        }
        .onChange(of: goal) { _, _ in confirmedCloudGoal = false; clearMemoryPreview() }
        .onChange(of: main.mode) { _, _ in confirmedCloudGoal = false; clearMemoryPreview() }
        .onDisappear {
            planning?.cancel(); planning = nil; planningGeneration = UUID()
            if let review { space.cancelAgentBatch(review) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 13) {
            DisclosureGroup("Проверить текущие задачи и план", isExpanded: $contextOpen) {
                Text(verbatim: space.dayBrief(confidential: false).text)
                    .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                Text("Эта сводка только для тебя. Она не отправляется модели при составлении поручения.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 10))
            Text("Что поручить MAIN?").font(.headline)
            TextEditor(text: $goal).scrollContentBackground(.hidden).font(.callout)
                .frame(minHeight: 64, idealHeight: 92, maxHeight: 135).padding(8)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Цель поручения")
                .disabled(planning != nil)
            HStack {
                Button("Разобрать команды") { _ = parseLiteral(showError: true) }
                    .buttonStyle(PlanActionStyle()).disabled(blocked || goal.isEmpty)
                Button { generate(autoRequested: request.executeRequested && space.agentAutoLocalCreation) } label: { Label("Составить план · Qwen", systemImage: "sparkles") }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(blocked || goal.count < 3)
                Spacer(minLength: 0)
                if planning != nil {
                    ProgressView().controlSize(.small)
                    Button("Отмена") { planning?.cancel(); planning = nil; planningGeneration = UUID(); status = "Составление плана отменено." }
                }
            }
            Text("Прямые команды разделяй точкой с запятой или словом «затем». Qwen предлагает до 6 задач и, по явной просьбе, проект без облака.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            if main.mode == .cloud || main.mode == .gemini {
                DisclosureGroup("План через выбранную облачную модель") {
                    Text("За пределы Mac будет отправлена только написанная выше обезличенная цель. Ни память, ни чаты, ни файлы, ни локальные сводки не передаются. Используй только допустимый для твоего аккаунта запрос; Gemini Free не предназначен для отправки личных данных.")
                        .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    Toggle("Цель обезличена; разрешаю один запрос", isOn: $confirmedCloudGoal)
                        .disabled(blocked || includeLocalContext || !memorySelection.isEmpty)
                    Button { generateCloud() } label: { Label("Предложить через " + main.chat.provider.capabilities.model, systemImage: "cloud") }
                        .buttonStyle(PlanActionStyle()).disabled(blocked || !confirmedCloudGoal || includeLocalContext || !memorySelection.isEmpty || !main.chat.provider.capabilities.ready)
                    Text("Облачное предложение всегда показывается для проверки; оно не выполняется автоматически.")
                        .font(.caption2).foregroundStyle(Theme.secondary)
                }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 10))
            }
            Toggle("Автовыполнение явных поручений: создавать задачи и проекты", isOn: Binding(
                get: { space.agentAutoLocalCreation },
                set: { enabled in
                    do { try space.setAgentPreferences(autoCreate: enabled, localContext: space.agentUseLocalContext) }
                    catch { self.error = describe(error) }
                })).disabled(blocked)
            Text("По команде «Выполни поручение: …» MAIN сможет сохранить предложенные задачи и явно запрошенный проект без повторного подтверждения. События, заметки и внешние действия требуют отдельного решения. Настройку можно отключить в любой момент.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Разрешить агенту локально учитывать доступные задачи и цели", isOn: $includeLocalContext)
                .disabled(blocked)
                .onChange(of: includeLocalContext) { _, enabled in
                    if enabled != space.agentUseLocalContext {
                        do { try space.setAgentPreferences(autoCreate: space.agentAutoLocalCreation, localContext: enabled) }
                        catch { self.error = describe(error); includeLocalContext = space.agentUseLocalContext }
                    }
                    localContext = includeLocalContext ? space.agentLocalContext(confidential: main.confidential) : nil
                }
            if includeLocalContext, let context = localContext {
                DashboardCard {
                    Text("Этот текст увидит только Qwen на Mac").font(.caption.weight(.semibold))
                    if context.items.isEmpty { Text("Нет доступных записей с разрешением локального контекста.").font(.caption) }
                    ForEach(context.items) { item in
                        Text(verbatim: item.text).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if !space.isAgentLocalContextCurrent(context, confidential: main.confidential) {
                        Button("Обновить контекст") {
                            localContext = space.agentLocalContext(confidential: main.confidential)
                        }.buttonStyle(PlanActionStyle()).disabled(blocked)
                    }
                }
            }
            memoryPanel
            HStack {
                Text("Шаги · \(steps.count)/\(AgentMissionDraft.maximum)").font(.headline)
                Spacer()
                Menu {
                    Button("Задача") { add(.task) }
                    Button("Заметка") { add(.note) }
                    Button("Событие") { add(.event) }
                } label: { Label("Добавить", systemImage: "plus") }
                    .disabled(blocked || steps.count >= AgentMissionDraft.maximum)
            }
            ForEach($steps) { $step in
                MissionStepCard(step: $step, remove: { steps.removeAll { $0.id == step.id } }).disabled(blocked)
            }
            TextField("Название нового проекта (необязательно)", text: $newProjectTitle)
                .textFieldStyle(.roundedBorder).disabled(blocked || projectID != nil)
            if !projects.isEmpty {
                Picker("Привязать к проекту", selection: $projectID) {
                    Text("Без проекта").tag(UUID?.none)
                    ForEach(projects) { item in Text(verbatim: item.title).tag(Optional(item.id)) }
                }.disabled(blocked || !newProjectTitle.isEmpty)
            }
            Button { prepare() } label: { Label("Проверить весь план", systemImage: "checkmark.shield") }
                .buttonStyle(PlanActionStyle(primary: true)).disabled(blocked || (steps.isEmpty && newProjectTitle.isEmpty))
            Text("Только локальные записи: задачи, заметки и события в плане MAIN. Никаких внешних отправок, удаления, системных команд или автозапуска.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var memoryPanel: some View {
        DisclosureGroup("Память · локальный поиск", isExpanded: $memoryOpen) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Ищи факты, предпочтения и решения, доступные локальной Qwen. Записи в выбранном контексте — возможные совпадения, не установленная истина.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Разрешать выбранные карточки для локального агента", isOn: Binding(
                    get: { space.agentMemoryStanding },
                    set: { enabled in
                        do {
                            try space.setAgentMemoryStanding(enabled)
                            clearMemoryPreview()
                            localContext = includeLocalContext ? space.agentLocalContext(confidential: main.confidential) : nil
                        } catch { self.error = describe(error) }
                    })).disabled(blocked)
                HStack {
                    TextField("Слова для поиска памяти", text: $memoryWords).textFieldStyle(.roundedBorder)
                    Button("Найти") { searchMemory() }.buttonStyle(PlanActionStyle()).disabled(blocked || memoryWords.isEmpty || goal.isEmpty)
                    Button("По цели · Qwen") { proposeMemoryQuery() }.buttonStyle(PlanActionStyle()).disabled(blocked || goal.count < 3)
                }.onChange(of: memoryWords) { _, _ in clearMemoryPreview() }
                if let preview = memoryPreview {
                    Text("Поиск: " + preview.query.words).font(.caption.weight(.semibold))
                    Text(preview.results.explanation).font(.caption).foregroundStyle(Theme.secondary)
                    ForEach(preview.results.cards) { card in
                        let picked = memorySelection.contains(card.selection)
                        Button {
                            if picked { memorySelection.remove(card.selection) }
                            else if memorySelection.count < AgentMemoryTool.maximumSelected { memorySelection.insert(card.selection) }
                            memoryOnce = false
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked ? Theme.accent : Theme.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: card.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                                    Text(card.kind.rawValue + " · " + card.category.rawValue + " · " + card.confidence.rawValue)
                                        .font(.caption2).foregroundStyle(Theme.secondary)
                                    if let reason = card.status.explanation { Text(reason).font(.caption).foregroundStyle(Theme.warning) }
                                }
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                         .disabled(blocked || card.status != .selectable || (!picked && memorySelection.count >= AgentMemoryTool.maximumSelected))
                    }
                    if !memorySelection.isEmpty && !space.agentMemoryStanding {
                        Toggle("Разрешаю использовать выбранные карточки один раз", isOn: $memoryOnce).disabled(blocked)
                    } else if !memorySelection.isEmpty {
                        Text("Выбрано \(memorySelection.count) · только локальная Qwen, исполнение плана после проверки.").font(.caption).foregroundStyle(Theme.accent)
                    }
                }
            }.padding(.top, 4)
        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 10))
    }

    private func clearMemoryPreview() {
        memoryPreview = nil; memorySelection = []; memoryOnce = false
    }

    @discardableResult private func searchMemory(query: AgentMemoryTool.Query? = nil, selectMatching: Bool = false) -> Bool {
        do {
            let query = try query ?? AgentMemoryTool.Query(requestID: request.id, goal: goal, words: memoryWords)
            let preview = try space.agentMemorySearch(query, confidential: main.confidential)
            memoryPreview = preview
            memorySelection = selectMatching ? Set(preview.results.cards.filter { $0.status == .selectable }.prefix(AgentMemoryTool.maximumSelected).map(\.selection)) : []
            memoryOnce = false; error = nil
            return true
        } catch { self.error = describe(error); return false }
    }

    private func proposeMemoryQuery() {
        guard !blocked else { return }
        let source = goal
        let generation = UUID(); planningGeneration = generation
        planning = Task { @MainActor in
            defer { if planningGeneration == generation { planning = nil } }
            do {
                try await main.connectLocal()
                try Task.checkCancellation()
                let raw = try await main.local.proposeAgentMemoryQuery(source) {
                    allowed && goal == source && planningGeneration == generation
                }
                try Task.checkCancellation()
                guard allowed, goal == source, planningGeneration == generation else { return }
                if let query = try AgentMemoryTool.proposedQuery(raw, requestID: request.id, goal: source) {
                    // Show the exact proposed words before the owner runs the search.
                    memoryWords = query.words
                    clearMemoryPreview()
                    status = "Тема поиска предложена. Нажми «Найти»."
                } else { status = "Модель не предложила тему для поиска памяти." }
            } catch is CancellationError { }
            catch { if planningGeneration == generation { self.error = describe(error) } }
        }
    }

    private func reviewCard(_ prepared: Workspace.AgentBatchReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Готово к подтверждению").font(.title2.bold())
            Text("Проверено \(prepared.operations.count) шагов. Все изменения сохранятся вместе или ни одно. Подтверждение действует 2 минуты.")
                .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            if let project = prepared.newProjectTitle { Label("Создать проект: " + project, systemImage: "folder.badge.plus").foregroundStyle(Theme.accent) }
            else if let selectedProject { Label("Проект: " + selectedProject.title, systemImage: "folder").foregroundStyle(Theme.accent) }
            ForEach(prepared.operations) { op in
                if let d = op.data {
                    DashboardCard {
                        Text(verbatim: d.text).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text(d.kind.rawValue + " · " + d.category.rawValue + " · только на Mac").font(.caption).foregroundStyle(Theme.secondary)
                        if let due = d.due { Text("Срок: " + Intent.dateText(due)).font(.callout) }
                        if let booking = d.booking {
                            Text((booking.start.map { "Начало: " + Intent.dateText($0) + " · " } ?? "") + "\(booking.minutes) мин").font(.callout)
                        }
                        if d.source.contains("предложение модели") { Text("Предложение модели · проверено владельцем").font(.caption).foregroundStyle(Theme.secondary) }
                    }
                }
            }
            HStack {
                Button("Вернуться к редактированию") { space.cancelAgentBatch(prepared); review = nil; error = nil }
                    .buttonStyle(PlanActionStyle())
                Spacer()
                Button(prepared.newProjectTitle != nil ? "Создать проект и записи" : "Сохранить \(prepared.operations.count) записей") { confirm(prepared) }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(blocked)
            }
        }
    }

    private func finished(_ result: Workspace.AgentBatchOutcome) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardTitle(title: "Поручение выполнено", subtitle: "Сохранено \(result.receipts.count) записей на этом Mac", icon: "checkmark.seal", tint: Theme.accent)
            if let id = result.projectID, let project = space.projects(confidential: false).first(where: { $0.id == id }) {
                DashboardCard {
                    Label(project.title, systemImage: result.projectCreated ? "folder.badge.plus" : "folder")
                    Text(result.projectCreated ? "Новый проект создан" : "Записи привязаны к проекту").font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            ForEach(result.receipts, id: \.operation) { receipt in
                DashboardCard {
                    Text(verbatim: space.record(receipt.target)?.current?.text ?? receipt.verb.rawValue).font(.headline)
                    Text(verbatim: receipt.label).font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            HStack {
                Button(result.projectID == nil ? "Открыть задачи" : "Открыть проекты") {
                    dismiss(); main.openLibrary(result.projectID == nil ? .tasks : .projects)
                }.buttonStyle(PlanActionStyle(primary: true))
                Button("Новое поручение") { outcome = nil; steps = []; goal = ""; projectID = nil; newProjectTitle = ""; status = nil; error = nil }
                    .buttonStyle(PlanActionStyle())
            }
        }
    }

    private func describe(_ error: Error) -> String {
        if let issue = error as? AgentMissionIssue { return issue.rawValue }
        if let issue = error as? ThoughtInboxIssue { return issue.rawValue }
        if let issue = error as? AgentMemoryTool.Issue { return issue.rawValue }
        return Client.describe(error)
    }

    private func add(_ destination: ThoughtDestination) {
        guard !blocked, steps.count < AgentMissionDraft.maximum else { return }
        steps.append(.init(destination: destination))
        error = nil
    }
    @discardableResult private func parseLiteral(showError: Bool) -> Bool {
        guard !blocked else { return false }
        do {
            let plan = try AgentMissionDraft.literalPlan(goal)
            steps = plan.steps; newProjectTitle = plan.projectTitle ?? ""; memoryDerived = false
            if !newProjectTitle.isEmpty { projectID = nil }
            error = nil; status = "Разобраны точные команды. Пока ничего не сохранено."
            return true
        } catch { if showError { self.error = error.localizedDescription }; return false }
    }
    private func generate(autoRequested: Bool = false) {
        guard !blocked, (3...1200).contains(goal.count), !AgentMissionDraft.suspect(goal) else { error = AgentMissionIssue.secret.localizedDescription; return }
        let source = goal
        let context = includeLocalContext ? localContext : nil
        if includeLocalContext && (context == nil || !space.isAgentLocalContextCurrent(context!, confidential: main.confidential)) {
            error = "Локальный контекст изменился. Обнови его и повтори запрос."; return
        }
        let generation = UUID()
        planningGeneration = generation
        status = "Локальная Qwen составляет черновик…"; error = nil
        planning = Task { @MainActor in
            var read: Workspace.AgentMemoryRead?
            defer {
                if let read { space.finishAgentMemoryRead(read) }
                if planningGeneration == generation { planning = nil }
            }
            do {
                try await main.connectLocal()
                try Task.checkCancellation()
                let explicitMemory = source.range(of: #"(?i)\b(?:учти|используй|посмотри|найди|возьми)\b[^\n]{0,40}\bпамят\w*"#, options: .regularExpression) != nil
                // A standing local memory grant plus the owner's explicit
                // memory request enables a bounded model-proposed search.
                if explicitMemory && space.agentMemoryStanding && memorySelection.isEmpty {
                    let proposed = try await main.local.proposeAgentMemoryQuery(source) {
                        allowed && goal == source && planningGeneration == generation && space.agentMemoryStanding
                    }
                    if let query = try AgentMemoryTool.proposedQuery(proposed, requestID: request.id, goal: source) {
                        // Do not change the search field here: its onChange clears selections.
                        guard searchMemory(query: query, selectMatching: true) else { throw AgentMemoryTool.Issue.unavailable }
                        memoryOpen = true
                    } else { throw AgentMemoryTool.Issue.query }
                }
                if explicitMemory && memorySelection.isEmpty {
                    throw AgentMemoryTool.Issue.selection
                }
                if !memorySelection.isEmpty {
                    guard let preview = memoryPreview, space.agentMemoryStanding || memoryOnce else { throw AgentMemoryTool.Issue.consent }
                    let selected = preview.results.cards.filter { memorySelection.contains($0.selection) }.map(\.selection)
                    read = try space.prepareAgentMemoryRead(preview, selected: selected,
                        consent: space.agentMemoryStanding ? .standing : .oneTimeConfirmed,
                        requestID: request.id, goal: source, confidential: main.confidential)
                    memoryOnce = false
                }
                let memoryLines = read?.lines ?? []
                let combined = Array((context?.lines ?? []).prefix(6 - memoryLines.count)) + memoryLines
                let raw = try await main.local.proposeAgentMission(source, context: combined, valid: {
                    allowed && planningGeneration == generation &&
                    (context.map { space.isAgentLocalContextCurrent($0, confidential: main.confidential) } ?? true) &&
                    (read.map { space.isAgentMemoryReadCurrent($0, requestID: request.id, goal: source, confidential: main.confidential) } ?? true)
                }, authorizeDispatch: {
                    read.map { space.consumeAgentMemoryDispatch($0, requestID: request.id, goal: source, confidential: main.confidential) } ?? true
                })
                try Task.checkCancellation()
                guard allowed, goal == source, planningGeneration == generation else { return }
                let proposal = try AgentMissionDraft.generatedPlan(raw)
                steps = proposal.steps; newProjectTitle = proposal.projectTitle ?? ""; memoryDerived = read != nil || explicitMemory
                if !newProjectTitle.isEmpty { projectID = nil }
                planning = nil
                status = memoryDerived ? "Учтены выбранные записи памяти. Проверь предложенный план: найденная память не даёт агенту право выполнять действия автоматически." :
                    "Предложения готовы. Измени или исключи ненужные шаги перед сохранением."
                if autoRequested && space.agentAutoLocalCreation && !memoryDerived { prepare(autoRequested: true) }
            } catch is CancellationError { }
            catch { if planningGeneration == generation { self.error = describe(error); status = nil } }
        }
    }
    private func generateCloud() {
        guard !blocked, confirmedCloudGoal, !includeLocalContext, memorySelection.isEmpty,
              let source = AgentMissionModelContract.remoteInput(goal),
              main.mode == .gemini || main.mode == .cloud else {
            error = "Для облачной модели нужна обезличенная цель и явное разрешение."; return
        }
        let mode = main.mode, providerID = ObjectIdentifier(main.chat.provider)
        let generation = UUID()
        planningGeneration = generation
        confirmedCloudGoal = false
        status = "Составляю предложение через выбранную модель…"; error = nil
        planning = Task { @MainActor in
            defer { if planningGeneration == generation { planning = nil } }
            do {
                let raw: String
                guard main.mode == mode, ObjectIdentifier(main.chat.provider) == providerID else { throw Failure.cancelled }
                if mode == .gemini { raw = try await main.gemini.proposeAgentMission(source, confirmedNonPersonal: true) }
                else { raw = try await main.plan.proposeAgentMission(source, confirmedNonPersonal: true) }
                try Task.checkCancellation()
                guard allowed, goal == source, planningGeneration == generation,
                      main.mode == mode, ObjectIdentifier(main.chat.provider) == providerID else { return }
                let suggestion = try AgentMissionDraft.generatedPlan(raw)
                steps = suggestion.steps; newProjectTitle = suggestion.projectTitle ?? ""; memoryDerived = false
                if !newProjectTitle.isEmpty { projectID = nil }
                status = "Облачные предложения готовы. Проверь каждое действие; автоматического выполнения нет."
            } catch is CancellationError { }
            catch { if planningGeneration == generation { self.error = describe(error); status = nil } }
        }
    }
    private func prepare(autoRequested: Bool = false) {
        guard !blocked else { return }
        do {
            let target = selectedProject.map { AgentProjectTarget(id: $0.id, revision: $0.revision) }
            if projectID != nil && target == nil { throw DomainError.conflict }
            let title = newProjectTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let prepared = try space.prepareAgentBatch(steps, project: target,
                    newProjectTitle: title.isEmpty ? nil : title, confidential: main.confidential)
            review = prepared; error = nil; status = nil
            // Standing opt-in applies only to explicit owner execution requests,
            // simple local task creations, and an explicitly requested project.
            // New timings/notes/events/externals still require the review card.
            let safe = steps.allSatisfy { $0.destination == .task && $0.start.isEmpty && (!$0.fromModel || ($0.deadline.isEmpty && $0.duration.isEmpty)) }
                && (title.isEmpty || AgentMissionDraft.explicitlyRequestsProject(goal))
            if autoRequested && request.executeRequested && space.agentAutoLocalCreation && safe && !memoryDerived {
                confirm(prepared, automatically: true)
            } else if autoRequested {
                status = "Этот план требует твоей проверки перед сохранением."
            }
        } catch { self.error = describe(error) }
    }
    private func confirm(_ prepared: Workspace.AgentBatchReview, automatically: Bool = false) {
        guard !blocked else { return }
        do {
            let result = try automatically
                ? space.confirmAutomaticAgentMission(prepared, request: AgentMissionRequest(goal: goal, executeRequested: request.executeRequested), confidential: main.confidential)
                : space.confirmAgentMission(prepared, confidential: main.confidential)
            outcome = result
            main.chat.invalidatePersonalContext()
            main.localTaskNavigation = nil
            review = nil; status = nil; error = nil
            if automatically {
                var lines = ["Поручение выполнено на Mac."]
                if let id = result.projectID, let project = space.projects(confidential: false).first(where: { $0.id == id }) {
                    lines.append((result.projectCreated ? "Создан проект: " : "Проект: ") + project.title)
                }
                for receipt in result.receipts {
                    if let saved = space.record(receipt.target)?.current {
                        lines.append("✓ " + saved.text + " · " + receipt.label)
                    }
                }
                lines.append("Внешние сервисы не изменялись.")
                main.chat.localReply("Поручение MAIN", lines.joined(separator: "\n"))
                dismiss()
            }
        } catch { review = nil; self.error = describe(error) + " Ничего не сохранено; проверь план ещё раз." }
    }
}

private struct MissionStepCard: View {
    @Binding var step: AgentMissionStep
    let remove: () -> Void
    var body: some View {
        DashboardCard {
            HStack {
                Picker("Тип", selection: $step.destination) {
                    ForEach(ThoughtDestination.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden()
                Spacer()
                Picker("Категория", selection: $step.category) {
                    ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden()
                Button(action: remove) { Image(systemName: "xmark.circle") }.buttonStyle(.plain).accessibilityLabel("Убрать шаг")
            }
            TextField("Название или текст заметки", text: $step.title).textFieldStyle(.roundedBorder)
            if step.destination == .task {
                TextField("Срок (необязательно), например завтра 17:00", text: $step.deadline).textFieldStyle(.roundedBorder)
                TextField("Длительность, минуты (необязательно)", text: $step.duration).textFieldStyle(.roundedBorder)
            } else if step.destination == .event {
                TextField("Дата и начало, например завтра в 15:00", text: $step.start).textFieldStyle(.roundedBorder)
                TextField("Длительность, минуты", text: $step.duration).textFieldStyle(.roundedBorder)
            }
            if step.fromModel { Text("Предложено моделью").font(.caption).foregroundStyle(Theme.secondary) }
        }
    }
}
