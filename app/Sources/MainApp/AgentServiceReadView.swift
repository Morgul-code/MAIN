import SwiftUI
import MainCore
import MainDomain

/// Agent read tool: permission, exact read review, then local results.
struct AgentServiceReadView: View {
    let main: Client
    let space: Workspace
    let request: AgentServiceReadRequest?
    let storedGrants: (@MainActor () -> [AgentServiceStoredGrant])?
    let changeGrant: (@MainActor (AgentServiceSource, AgentServiceStoredGrant?) throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var reader = AgentServiceRead()
    @State private var source: AgentServiceSource
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var checked = Set<UUID>()
    @State private var question = "Выдели важное из выбранных строк. Не делай выводов сверх данных."
    @State private var answer: String?
    @State private var notice: String?
    @State private var sessionGrants: [AgentServiceSource: AgentServiceStoredGrant] = [:]
    @State private var invalidGrants = Set<AgentServiceSource>()
    @State private var didLoad = false
    @State private var ownerRequestConsumed = false
    @State private var resultBinding: String?

    init(main: Client, space: Workspace, request: AgentServiceReadRequest? = nil,
         storedGrants: (@MainActor () -> [AgentServiceStoredGrant])? = nil,
         changeGrant: (@MainActor (AgentServiceSource, AgentServiceStoredGrant?) throws -> Void)? = nil) {
        self.main = main; self.space = space; self.request = request
        self.storedGrants = storedGrants; self.changeGrant = changeGrant
        _source = State(initialValue: request?.source ?? .gmail)
    }

    private var adapter: AgentServiceReadAdapter { .init(main: main, space: space) }
    private var allowed: Bool { adapter.allowed }
    private var busy: Bool { task != nil || reader.busy }
    private var persistsGrants: Bool { storedGrants != nil && changeGrant != nil }
    private var retainedSnapshot: [AgentServiceStoredGrant] {
        let grants = persistsGrants ? storedGrants?() ?? [] : []
        return AgentServiceStoredGrant.valid(grants) ? grants : []
    }
    private func grant(_ source: AgentServiceSource) -> AgentServiceStoredGrant? {
        guard !invalidGrants.contains(source) else { return nil }
        return persistsGrants ? retainedSnapshot.first { $0.source == source } : sessionGrants[source]
    }
    private func permissionCurrent(_ source: AgentServiceSource, binding: String) -> Bool {
        allowed && grant(source)?.matches(source, binding: binding) == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                DashboardTitle(title: "Сервисы агента", subtitle: "Чтение по твоему разрешению", icon: "link.badge.plus")
                Spacer(minLength: 0)
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть сервисы агента")
            }
            if !allowed {
                DashboardEmpty(title: "Сервисы агента недоступны", subtitle: "Закрой приватный режим, диагностику или текущую операцию.", icon: "lock")
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        permissionCard
                        if let result = reader.result { resultCard(result) }
                        if let review = reader.localPreview { analysisCard(review) }
                        if let answer {
                            DashboardCard {
                                Text("Анализ Qwen · только на Mac").font(.headline)
                                Text("Ответ модели может быть ошибочным. Никаких действий не выполнено.").font(.caption).foregroundStyle(Theme.secondary)
                                Text(verbatim: answer).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(20).frame(minWidth: 480, idealWidth: 780, minHeight: 420, idealHeight: 680)
        .background(Theme.background)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            if request?.explicitOwnerCommand == true {
                if grant(source) != nil { beginRead() }
                else { notice = "Сначала разреши чтение этого источника. После разрешения явная команда выполнится без второй модалки." }
            }
        }
        .onChange(of: allowed) { if !allowed { terminate() } }
        .onChange(of: source) {
            clearDisplay(); reader.cancelPending(); reader.clearResult()
            if source != request?.source { ownerRequestConsumed = true }
        }
        .onChange(of: retainedSnapshot) {
            if let result = reader.result, let binding = resultBinding,
               !permissionCurrent(result.source, binding: binding) {
                cancelWork(); reader.allow(result.source, enabled: false, permitted: allowed)
                clearDisplay()
            }
            for item in reader.grants where grant(item) == nil {
                reader.allow(item, enabled: false, permitted: allowed)
            }
        }
        .onDisappear { terminate() }
    }

    private var permissionCard: some View {
        DashboardCard {
            Picker("Сервис", selection: $source) {
                ForEach(AgentServiceSource.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(busy)
            Text(source.scope).font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Text(connectionHint).font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Разрешить агенту чтение " + source.rawValue, isOn: Binding(
                get: { grant(source) != nil },
                set: { changePermission($0) }
            ))
            Text(persistsGrants
                 ? "Разрешение сохраняется только для этого профиля и подключения. Явная команда читает без повторного подтверждения. Отозвать можно здесь."
                 : "Разрешение действует до закрытия окна. Явная команда читает без повторного подтверждения.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            if persistsGrants {
                Toggle("При явном запросе в чате разрешить анализ первых 6 строк локальной Qwen", isOn: Binding(
                    get: { space.agentChatServiceAnalysisGrants.contains(where: { $0.source == source }) },
                    set: { enabled in
                        do {
                            if enabled {
                                guard let current = grant(source), try adapter.binding(source) == current.binding else {
                                    throw AgentServiceReadIssue.changed
                                }
                            }
                            try space.setAgentChatServiceAnalysis(source, enabled: enabled)
                        } catch { notice = "Не удалось изменить разрешение для анализа в чате." }
                    }
                )).disabled(busy || grant(source) == nil)
                Text("Только локальная модель, до шести строк по указанной выше области. Без автоматических записей и без передачи в Gemini/GPT.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(source == .calendar && persistsGrants
                 ? "Без фонового чтения и записи. Для плана дня GPT или Gemini могут получить свободные интервалы только с отдельного разрешения в чате."
                 : "Нет фоновых чтений или записи в сервис. Данные не отправляются облачным моделям.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Прочитать " + source.rawValue) { beginRead() }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(busy || grant(source) == nil)
                Spacer(minLength: 0)
                if busy {
                    ProgressView().controlSize(.small)
                    Button("Отмена") { cancelWork(); notice = "Операция отменена." }.buttonStyle(PlanActionStyle())
                }
            }
        }
    }

    private var connectionHint: String {
        switch source {
        case .gmail:
            if main.gmailSession.needsReauth { return "Сессия Gmail истекла: подключись заново в разделе Gmail." }
            if main.gmailSession.hasFreshInbox() { return "Используем уже загруженные входящие не старше 5 минут; иначе выполняется прямое чтение Gmail API." }
            return "Используем активное подключение Gmail или сохранённый ключ из Связки ключей. Агент сам не начинает OAuth."
        case .todoist: return "Потребуется сохранённый токен из раздела Todoist. Новый токен здесь не запрашивается."
        case .calendar: return space.calendarSelection?.isEmpty == false
            ? "Используем ранее выбранные системные календари. Разрешение macOS проверится при чтении."
            : "Сначала выбери и сохрани нужные календари в разделе «Сервисы → Календарь»."
        }
    }

    private func resultCard(_ result: AgentServiceReadResult) -> some View {
        DashboardCard {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Полученные данные · " + result.source.rawValue).font(.headline)
                    Text(result.origin.rawValue).font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                Text(result.fetched, style: .time).font(.caption).foregroundStyle(Theme.secondary)
            }
            Text("Строк: \(result.rows.count)" + (result.omitted > 0 ? " · не показано ещё \(result.omitted)" : "") +
                 (result.moreUnknown ? " · есть другие письма, не запрашивались" : ""))
                .font(.caption).foregroundStyle(Theme.secondary)
            if result.rows.isEmpty {
                Text("В пределах этого запроса ничего не найдено.").font(.callout).foregroundStyle(Theme.secondary)
            }
            ForEach(result.rows) { row in
                Toggle(isOn: Binding(
                    get: { checked.contains(row.id) },
                    set: { if $0 { if checked.count < 6 { checked.insert(row.id) } } else { checked.remove(row.id) }; reader.cancelPending(); answer = nil }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: row.detail).font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox).disabled(busy || reader.pending != nil || (!checked.contains(row.id) && checked.count >= 6))
                Divider()
            }
            if !result.rows.isEmpty {
                HStack {
                    Text("Для локального Qwen выбрано: \(checked.count)/6").font(.caption).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    Button("Первые 6") {
                        checked = Set(result.rows.prefix(6).map(\.id)); reader.cancelPending(); answer = nil
                    }.buttonStyle(.link)
                    Button("Снять выбор") {
                        checked.removeAll(); reader.cancelPending(); answer = nil
                    }.buttonStyle(.link)
                }.disabled(busy || reader.pending != nil)
                TextField("Что проанализировать", text: $question, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4).disabled(busy)
                    .onChange(of: question) { reader.cancelPending(); answer = nil }
                Button("Проверить данные для Qwen…") {
                    do {
                        _ = try reader.prepareLocalAnalysis(selected: checked, question: question, permitted: allowed)
                        notice = nil; answer = nil
                    } catch { notice = describe(error) }
                }.buttonStyle(PlanActionStyle()).disabled(busy || reader.pending != nil || checked.isEmpty)
                Text("Только выбранные строки увидит закреплённый локальный Qwen. Не добавляются история чата, память, пароли или остальные строки.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func analysisCard(_ preview: AgentServiceLocalPreview) -> some View {
        DashboardCard {
            Text("Проверить локальный запрос").font(.headline)
            Text(verbatim: preview.question).font(.callout).textSelection(.enabled)
            ForEach(preview.rows) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.title).font(.caption.weight(.semibold))
                    Text(verbatim: row.detail).font(.caption).foregroundStyle(Theme.secondary)
                }.fixedSize(horizontal: false, vertical: true)
            }
            Text("Модель: " + space.preferredLocalModel.title + " · только на Mac. Нет облачного fallback и доступа к инструментам. Ответ не будет помещён в основной чат.")
                .font(.caption).foregroundStyle(Theme.secondary)
            HStack {
                Button("Отмена") { reader.cancelPending() }.buttonStyle(PlanActionStyle())
                Spacer(minLength: 0)
                Button("Подтвердить локальный анализ") { analyze(preview) }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(busy)
            }
        }
    }

    private func changePermission(_ enabled: Bool) {
        guard allowed else { return }
        if !enabled {
            cancelWork(); reader.allow(source, enabled: false, permitted: allowed)
            sessionGrants[source] = nil; invalidGrants.insert(source)
            clearDisplay()
            do {
                if persistsGrants { try changeGrant?(source, nil) }
            } catch {
                notice = "Чтение в этой сессии отключено, но отзыв не удалось сохранить. Повтори отзыв после восстановления локальной базы."
            }
            ownerRequestConsumed = true
            return
        }
        guard !busy else { return }
        do {
            let binding = try adapter.binding(source)
            guard let value = AgentServiceStoredGrant(source: source, binding: binding) else { throw AgentServiceReadIssue.invalid }
            if persistsGrants { try changeGrant?(source, value) }
            else { sessionGrants[source] = value }
            invalidGrants.remove(source)
            reader.allow(source, enabled: true, permitted: allowed)
            notice = nil
            if request?.explicitOwnerCommand == true, request?.source == source, !ownerRequestConsumed { beginRead() }
        } catch { notice = describe(error) }
    }

    /// The button itself (or the exact owner's command after retained
    /// permission) is the explicit request. One-use review is internal,
    /// bound to the current connection before any service call.
    private func beginRead() {
        guard allowed, !busy, let permission = grant(source) else { return }
        do {
            let binding = try adapter.binding(source)
            guard permission.matches(source, binding: binding) else {
                invalidGrants.insert(source)
                reader.allow(source, enabled: false, permitted: allowed)
                clearDisplay()
                notice = "Подключение изменилось. Разреши чтение именно текущего аккаунта или выбранных календарей."
                return
            }
            reader.allow(source, enabled: true, permitted: allowed)
            let review = try reader.prepare(.init(source: source), permitted: allowed)
            ownerRequestConsumed = true
            execute(review, binding: binding)
        } catch { notice = describe(error) }
    }

    private func execute(_ review: AgentServiceReadReview, binding: String) {
        guard allowed, !busy else { return }
        clearDisplay()
        let current = UUID(); generation = current
        task = Task { @MainActor in
            defer { if generation == current { task = nil } }
            do {
                _ = try await reader.confirm(review, permitted: { permissionCurrent(review.source, binding: binding) }, read: { source in
                    try await adapter.read(source, binding: binding)
                })
                try Task.checkCancellation()
                guard generation == current else { return }
                resultBinding = binding
            } catch {
                if generation == current && !Task.isCancelled { notice = describe(error) }
            }
        }
    }

    private func analyze(_ preview: AgentServiceLocalPreview) {
        guard allowed, !busy, let binding = resultBinding, permissionCurrent(preview.source, binding: binding) else { return }
        notice = nil; answer = nil
        let current = UUID(); generation = current
        let model = space.preferredLocalModel
        task = Task { @MainActor in
            defer { if generation == current { task = nil } }
            do {
                // Use only MAIN's already-running pinned Ollama service.
                // No download, no automatic startup, no external model.
                guard Runtime.shared.running else { throw Failure.localMissing }
                let provider = LocalProvider()
                provider.choose(model)
                try await provider.check()
                try Task.checkCancellation()
                guard Runtime.shared.running, allowed else { throw AgentServiceReadIssue.changed }
                let output = try await reader.analyze(preview, provider: provider,
                                                      permitted: { permissionCurrent(preview.source, binding: binding) && Runtime.shared.running })
                try Task.checkCancellation()
                guard generation == current, allowed else { return }
                answer = output
            } catch {
                if generation == current && !Task.isCancelled { notice = describe(error) }
            }
        }
    }

    private func cancelWork() {
        generation = UUID(); task?.cancel(); task = nil; reader.cancel()
    }
    private func clearDisplay() { checked.removeAll(); answer = nil; notice = nil; resultBinding = nil }
    private func terminate() { cancelWork(); reader.close(); clearDisplay(); sessionGrants.removeAll() }

    private func describe(_ error: Error) -> String {
        if let issue = error as? AgentServiceReadIssue { return issue.errorDescription ?? "Чтение отменено." }
        if error is GmailIssue { return GmailIssue.safe(error) }
        if let issue = error as? TodoistIssue { return issue.errorDescription ?? "Todoist недоступен." }
        if let issue = error as? Failure {
            if issue == .localMissing { return "Сначала запусти выбранную локальную модель в MAIN. Другой runtime и облако не используются." }
            return issue.message
        }
        return "Не удалось выполнить локальное чтение. Никаких изменений в сервисе не подтверждено."
    }
}
