import SwiftUI
import MainCore
import MainDomain

/// Explicit external-write workbench. Model input can prefill a proposal,
/// never a target ID, permission or dispatch. Only the owner confirms the
/// exact destination and operation.
struct AgentServiceWriteView: View {
    let main: Client
    let space: Workspace
    let request: AgentServiceWriteRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var broker = AgentServiceWrite()
    @State private var kind: AgentServiceWriteKind
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var search: String
    @State private var choices: [AgentCalendarWriteTarget] = []
    @State private var selectedCalendar = ""
    @State private var calendarBinding: String?
    @State private var candidates: AgentTodoistWriteCandidates?
    @State private var inspected: AgentTodoistCompletionTarget?
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var pendingMark: Bool?
    @State private var reconcile = false
    @State private var notice: String?

    init(main: Client, space: Workspace, request: AgentServiceWriteRequest? = nil) {
        self.main = main; self.space = space; self.request = request
        let date = request?.start ?? Date().addingTimeInterval(3600)
        _kind = State(initialValue: request?.kind ?? .todoistCreate)
        _title = State(initialValue: request?.kind == .todoistComplete ? "" : request?.title ?? "")
        _start = State(initialValue: date)
        _end = State(initialValue: request?.end ?? date.addingTimeInterval(3600))
        _search = State(initialValue: request?.kind == .todoistComplete ? request?.title ?? "" : "")
    }

    private var allowed: Bool {
        main.workspace === space && !main.confidential && !main.inLab && !main.locked &&
            main.mode != .demo && !space.networked && !space.busy && space.approval == nil
    }
    private var busy: Bool { task != nil || broker.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                DashboardTitle(title: "Действия с сервисами", subtitle: "Одно явно подтверждённое изменение", icon: "checkmark.shield")
                Spacer(minLength: 0)
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть")
                    .disabled(busy)
            }
            if !allowed {
                DashboardEmpty(title: "Инструмент недоступен", subtitle: "Нужен обычный профиль MAIN без другой активной операции.", icon: "lock")
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        DashboardCard {
                            Picker("Действие", selection: $kind) {
                                ForEach(AgentServiceWriteKind.allCases) { Text($0.title).tag($0) }
                            }.pickerStyle(.menu).disabled(busy || broker.pending != nil)
                            Text("Подключения и права меняются только вручную в «Сервисы». Модель не имеет права подключаться, удалять данные, выбирать чужой аккаунт или выполнять запись без этого экрана.")
                                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let review = broker.pending {
                            reviewCard(review)
                        } else if let result = broker.receipt {
                            receiptCard(result)
                        } else {
                            switch kind {
                            case .todoistCreate: todoistCreateForm
                            case .todoistComplete: todoistCompletionForm
                            case .calendarCreate: calendarForm
                            }
                            Button("Проверить точное действие…") { prepare() }
                                .buttonStyle(PlanActionStyle(primary: true))
                                .disabled(busy || pendingMark == true || !formReady)
                        }
                        lockCard
                        if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
                        if busy {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(broker.busy ? "Жду подтверждения сервиса. Отмена не гарантирует отмену уже начатой записи." : "Проверяю состояние…")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                Spacer(minLength: 0)
                                Button("Отмена") { cancelWork() }.buttonStyle(PlanActionStyle())
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(22).frame(minWidth: 470, idealWidth: 790, minHeight: 450, idealHeight: 700)
        .background(Theme.background)
        .interactiveDismissDisabled(busy)
        .onChange(of: kind) {
            invalidatePreview(); candidates = nil; inspected = nil
            choices = []; selectedCalendar = ""; calendarBinding = nil; pendingMark = nil
            broker.clearReceipt(); notice = nil; search = ""
        }
        .onChange(of: title) { invalidatePreview() }
        .onChange(of: start) { invalidatePreview() }
        .onChange(of: end) { invalidatePreview() }
        .onChange(of: selectedCalendar) { invalidatePreview() }
        .onChange(of: allowed) { if !allowed { cancelWork(); invalidatePreview() } }
        .onDisappear { task?.cancel(); broker.cancel() }
        .confirmationDialog("Снять блокировку после сверки?", isPresented: $reconcile, titleVisibility: .visible) {
            Button("Проверил результат в сервисе; снять блокировку", role: .destructive) { resolveLock() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Проверь Входящие или историю завершённых задач Todoist либо системный Calendar. Снятие блокировки ничего не изменяет в сервисе и не повторяет предыдущий запрос.")
        }
    }

    private var formReady: Bool {
        switch kind {
        case .todoistCreate: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .todoistComplete: inspected != nil && candidates != nil
        case .calendarCreate: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            choices.contains { $0.id == selectedCalendar } && calendarBinding != nil
        }
    }

    private var todoistCreateForm: some View {
        DashboardCard {
            Text("Создать в «Входящих» Todoist").font(.headline)
            TextField("Название одной задачи", text: $title).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Название задачи Todoist").disabled(busy)
            Text("Без даты, метки, исполнителя, комментариев и вложений. Нужно ранее явно разрешить создание задач в настройках Todoist; здесь это разрешение не выдаётся.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var todoistCompletionForm: some View {
        DashboardCard {
            Text("Выбрать активную задачу").font(.headline)
            Text("Загружаются только сегодняшние и просроченные задачи из уже подключённого Todoist. Повторяющиеся исключены. Будет завершена только выбранная задача без активных подзадач.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Получить список") { loadCandidates() }
                    .buttonStyle(PlanActionStyle()).disabled(busy)
                if let candidates {
                    Text("Доступных строк: \(candidates.tasks.count)").font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            if let candidates {
                TextField("Поиск по названию", text: $search).textFieldStyle(.roundedBorder).disabled(busy)
                let matches = candidates.tasks.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                if matches.isEmpty { Text("В этом списке совпадений нет.").font(.caption).foregroundStyle(Theme.secondary) }
                ForEach(Array(matches.prefix(40))) { item in
                    Button { inspect(item, in: candidates) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: inspected?.id == item.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(inspected?.id == item.id ? Theme.accent : Theme.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                                Text((item.overdue ? "Просрочено" : "Сегодня") + " · ID …" + String(item.id.suffix(6))).font(.caption).foregroundStyle(Theme.secondary)
                                if let due = item.due { Text(verbatim: "Срок: " + due).font(.caption2).foregroundStyle(Theme.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 4)
                    }.buttonStyle(.plain).disabled(busy)
                    Divider()
                }
                if matches.count > 40 { Text("Показано 40 строк из \(matches.count). Уточни поиск.").font(.caption).foregroundStyle(Theme.secondary) }
            }
            if let inspected {
                Label("Текущая версия задачи проверена", systemImage: "checkmark.shield")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                Text(verbatim: inspected.title).font(.callout)
            }
        }
    }

    private var calendarForm: some View {
        DashboardCard {
            Text("Новое событие Calendar").font(.headline)
            Button("Показать выбранные календари") { loadCalendars() }
                .buttonStyle(PlanActionStyle()).disabled(busy)
            if !choices.isEmpty {
                Picker("Конкретный календарь", selection: $selectedCalendar) {
                    Text("Выбери календарь").tag("")
                    ForEach(choices) { calendar in
                        Text(verbatim: calendar.title + " · " + calendar.sourceTitle).tag(calendar.id)
                    }
                }.disabled(busy)
            }
            TextField("Название события", text: $title).textFieldStyle(.roundedBorder).disabled(busy)
            DatePicker("Начало", selection: $start).disabled(busy)
            DatePicker("Окончание", selection: $end).disabled(busy)
            Text("Одно событие на 5–720 минут, без приглашений, участников, повторов и напоминаний. Используются только уже выбранные доступные для записи календари. Синхронизация выбранного календаря зависит от macOS и не подтверждается этим инструментом.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reviewCard(_ review: AgentServiceWritePreview) -> some View {
        DashboardCard {
            Text("Проверка · " + review.payload.kind.title).font(.headline)
            Text(verbatim: review.payload.title).font(.title3.bold()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            switch review.payload {
            case .todoistCreate:
                Text("Назначение: «Входящие» текущего подключённого Todoist.").font(.callout)
            case .todoistComplete(let task):
                Text(verbatim: "ID: " + task.id + " · проект: " + task.projectID).font(.caption).textSelection(.enabled)
                Text(verbatim: "Проверенная версия: " + task.revision).font(.caption)
                if let due = task.due { Text(verbatim: "Срок: " + due).font(.caption) }
                Text("Перед записью версия и отсутствие активных подзадач проверятся снова. Todoist не поддерживает условные записи: одновременно изменённая задача всё ещё возможна в коротком промежутке между проверкой и запросом.")
                    .font(.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            case .calendarCreate(let target, _, let start, let end):
                Text(verbatim: target.title + " · " + target.sourceTitle)
                Text(verbatim: start.formatted(date: .abbreviated, time: .shortened) + " — " + end.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout)
            }
            Text("Подтверждение действует 60 секунд один раз. Если ответ неизвестен, MAIN блокирует повтор до ручной сверки.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Отмена") { broker.cancel() }.buttonStyle(PlanActionStyle())
                Spacer()
                Button("Подтверждаю · " + review.payload.kind.title) { confirm(review) }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(busy)
            }
        }
    }

    private func receiptCard(_ value: AgentServiceWriteReceipt) -> some View {
        DashboardCard {
            Label(value.status.rawValue, systemImage: value.status == .confirmed ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.headline).foregroundStyle(value.status == .confirmed ? Theme.accent : Theme.warning)
            Text(verbatim: value.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let reference = value.reference { Text(verbatim: "ID: " + reference).font(.caption).textSelection(.enabled) }
            if value.lockRetained {
                Text("Блокировка осталась до ручной сверки.").font(.caption).foregroundStyle(Theme.warning)
            }
            Button("Закончить") {
                broker.clearReceipt(); inspected = nil
                if value.status == .confirmed { title = ""; candidates = nil }
            }.buttonStyle(PlanActionStyle()).disabled(busy)
        }
    }

    private var lockCard: some View {
        DashboardCard {
            HStack {
                Button("Проверить блокировку записи") { checkLock() }.buttonStyle(PlanActionStyle())
                    .disabled(busy)
                Spacer(minLength: 0)
                if pendingMark == true {
                    Button("Снять после сверки…") { reconcile = true }.buttonStyle(PlanActionStyle()).disabled(busy)
                }
            }
            if let pendingMark {
                Text(pendingMark ? "Есть несверенная запись. Проверь сервис вручную." : "Блокировки нет.")
                    .font(.caption).foregroundStyle(pendingMark ? Theme.warning : Theme.secondary)
            }
        }
    }

    private func binding(_ operation: AgentServiceWriteKind) throws -> String {
        guard allowed else { throw AgentServiceWriteIssue.disabled }
        switch operation {
        case .todoistCreate, .todoistComplete:
            return try AgentServiceTodoistWrites.binding(operation, namespace: main.profileNamespace)
        case .calendarCreate:
            return try AgentServiceCalendarWrites.binding(selection: space.calendarSelection, namespace: main.profileNamespace)
        }
    }

    private func invalidatePreview() { if broker.pending != nil { broker.cancel() } }

    private func loadCandidates() {
        guard allowed, !busy else { return }
        candidates = nil; inspected = nil; notice = nil
        let current = UUID(); generation = current
        task = Task { @MainActor in
            defer { if generation == current { task = nil } }
            do {
                let list = try await AgentServiceTodoistWrites.candidates(namespace: main.profileNamespace, permitted: { allowed })
                try Task.checkCancellation()
                guard generation == current, allowed else { return }
                candidates = list
            } catch { if generation == current, !Task.isCancelled { notice = describe(error) } }
        }
    }

    private func inspect(_ candidate: TodoistTask, in list: AgentTodoistWriteCandidates) {
        guard allowed, !busy, candidates?.binding == list.binding else { return }
        inspected = nil; notice = nil
        let current = UUID(); generation = current
        task = Task { @MainActor in
            defer { if generation == current { task = nil } }
            do {
                let value = try await AgentServiceTodoistWrites.inspect(candidate, list: list, namespace: main.profileNamespace, permitted: { allowed })
                try Task.checkCancellation()
                guard generation == current, allowed else { return }
                inspected = value
            } catch { if generation == current, !Task.isCancelled { notice = describe(error) } }
        }
    }

    private func loadCalendars() {
        guard allowed, !busy else { return }
        do {
            let value = try binding(.calendarCreate)
            choices = try AgentServiceCalendarWrites.targets(selection: space.calendarSelection, namespace: main.profileNamespace)
            calendarBinding = value
            selectedCalendar = choices.count == 1 ? choices[0].id : ""
            if choices.isEmpty { notice = "Нет выбранных доступных для записи календарей." } else { notice = nil }
        } catch { choices = []; calendarBinding = nil; notice = describe(error) }
    }

    private func prepare() {
        guard allowed, !busy, formReady else { return }
        do {
            let value = try binding(kind)
            let payload: AgentServiceWritePayload
            switch kind {
            case .todoistCreate:
                payload = .todoistCreate(title: title.trimmingCharacters(in: .whitespacesAndNewlines))
            case .todoistComplete:
                guard let inspected, candidates?.binding == value else { throw AgentServiceWriteIssue.changed }
                payload = .todoistComplete(inspected)
            case .calendarCreate:
                guard calendarBinding == value, let calendar = choices.first(where: { $0.id == selectedCalendar }) else {
                    throw AgentServiceWriteIssue.changed
                }
                payload = .calendarCreate(target: calendar, title: title.trimmingCharacters(in: .whitespacesAndNewlines), start: start, end: end)
            }
            _ = try broker.prepare(payload, binding: value, permitted: allowed)
            notice = nil
        } catch { notice = describe(error) }
    }

    private func confirm(_ review: AgentServiceWritePreview) {
        guard allowed, !busy else { return }
        notice = nil
        let current = UUID(); generation = current
        task = Task { @MainActor in
            defer { if generation == current { task = nil } }
            do {
                let value = try await broker.confirm(review, permitted: { allowed },
                    binding: { try binding(review.payload.kind) }) { checked in
                        switch checked.preview.payload.kind {
                        case .todoistCreate, .todoistComplete:
                            return await AgentServiceTodoistWrites.execute(checked, namespace: main.profileNamespace, permitted: { allowed })
                        case .calendarCreate:
                            return AgentServiceCalendarWrites.execute(checked, namespace: main.profileNamespace,
                                                                      selection: { space.calendarSelection }, permitted: { allowed })
                        }
                    }
                // Do not discard a confirmed receipt merely because Cancel
                // was requested after dispatch.
                if generation == current { pendingMark = value.lockRetained ? true : nil }
            } catch {
                if generation == current { notice = error is CancellationError ? "Отмена до начала записи; запрос не отправлен." : describe(error) }
            }
        }
    }

    private func cancelWork() {
        // Keep the task/receipt until a potentially dispatched write returns.
        broker.cancel(); task?.cancel()
        if !broker.busy { generation = UUID(); task = nil }
    }

    private func checkLock() {
        guard allowed, !busy else { return }
        do { pendingMark = try AgentServiceTodoistWrites.pending(kind, namespace: main.profileNamespace); notice = nil }
        catch { notice = describe(error) }
    }

    private func resolveLock() {
        guard allowed, !busy, pendingMark == true else { return }
        do {
            try AgentServiceTodoistWrites.resolvePending(kind, namespace: main.profileNamespace)
            pendingMark = false; notice = "Локальная блокировка снята. Никаких запросов к сервису."
        } catch { notice = describe(error) }
    }

    private func describe(_ error: Error) -> String {
        if let issue = error as? AgentServiceWriteIssue { return issue.errorDescription ?? "Действие недоступно." }
        if let issue = error as? TodoistWriteIssue { return issue.errorDescription ?? "Todoist недоступен." }
        if let issue = error as? TodoistIssue { return issue.errorDescription ?? "Todoist недоступен." }
        return "Не удалось выполнить подготовку операции. Запрос записи не отправлен."
    }
}
