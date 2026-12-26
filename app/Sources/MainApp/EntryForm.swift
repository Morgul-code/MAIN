import SwiftUI
import MainCore
import MainDomain

struct EntryForm: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var discard = false
    private var allowCloud: Bool {
        !main.confidential && main.plan.permitted && main.plan.audience != nil && main.mode == .cloud &&
        panel.draft.sensitivity == .ordinary && !space.grants.blockedContext.contains(panel.draft.category) &&
        panel.draft.booking?.related == nil && panel.draft.rules == nil && panel.draft.training == nil &&
        panel.draft.derivedFrom.isEmpty && ![.finance,.feelings,.relationships].contains(panel.draft.category)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DashboardTitle(title: formTitle, subtitle: panel.current == nil ? "Новая запись останется в черновике до проверки." : "Обновление существующей записи.", icon: formIcon)
                    DashboardCard {
                        DashboardSection(panel.draft.isTask ? "Что сделать" : "Основное")
                        TextField(panel.draft.isTask ? "Название задачи" : panel.draft.kind.structured ? "Название" : "Текст воспоминания", text: $panel.draft.text, axis: .vertical)
                            .lineLimit(2...6).textFieldStyle(.roundedBorder)
                    }
                    DashboardCard {
                        DashboardSection(panel.draft.kind.structured ? "Сведения" : panel.draft.isTask ? "Приоритет и категория" : "Тип и достоверность")
                        if panel.draft.kind.structured {
                            ActivityForm(draft: $panel.draft)
                        } else {
                            if !panel.draft.isTask { memoryFields }
                            Picker("Категория", selection: $panel.draft.category) {
                                ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.disabled(panel.draft.booking?.related != nil)
                            if panel.draft.isTask { taskFields }
                        }
                    }
                    if panel.draft.isTask {
                        DashboardCard {
                            DashboardSection("Время и расписание")
                            BookingForm(draft: $panel.draft, locked: panel.current?.current?.booking?.fixed == true,
                                        options: space.records.filter { $0.id != panel.current?.id &&
                                            $0.current?.isTask == true && $0.current?.sensitivity == panel.draft.sensitivity })
                        }
                    }
                    DashboardCard {
                        DashboardSection("Происхождение")
                        TextField("Источник", text: $panel.draft.source)
                            .textFieldStyle(.roundedBorder)
                        DatePicker("Дата сведений", selection: $panel.draft.observed, displayedComponents: [.date, .hourAndMinute])
                    }
                    if panel.draft.rules == nil {
                        DashboardCard {
                            DashboardSection("Приватность и доступ")
                            privacy
                        }
                    }
                }.padding(16).textFieldStyle(.roundedBorder)
            }
            Divider()
            HStack {
                Button("Отмена") { discard = true }
                    .alert("Удалить черновик?", isPresented: $discard) {
                        Button("Продолжить", role: .cancel) {}
                        Button("Удалить", role: .destructive) { panel.select(panel.current) }
                    }
                Spacer()
                Button("Проверить изменения…") { panel.propose(in: space) }
                    .disabled(panel.draft.text.isEmpty || panel.draft.source.isEmpty)
                    .buttonStyle(.borderedProminent).tint(Theme.control)
            }.padding(16).background(Theme.rail)
        }.environment(\.timeZone, Intent.zone)
        .onChange(of: panel.draft.sensitivity) { if !allowCloud { panel.draft.audience = nil } }
        .onChange(of: panel.draft.category) { if !allowCloud { panel.draft.audience = nil } }
    }

    private var formTitle: String {
        if panel.current != nil { return "Редактирование" }
        switch panel.draft.kind {
        case .task: return "Новая задача"
        case .course: return "Новый предмет"
        case .job: return "Новая вакансия"
        case .workout: return "Тренировка"
        default: return "Новая запись"
        }
    }

    private var formIcon: String {
        switch panel.draft.kind {
        case .task: return "checklist"
        case .course: return "graduationcap"
        case .job: return "briefcase"
        case .workout: return "figure.wrestling"
        default: return "bookmark"
        }
    }

    private var memoryFields: some View {
        Group {
            Picker("Тип", selection: $panel.draft.kind) {
                ForEach(Kind.allCases.filter { $0 != .task && !$0.structured }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: panel.draft.kind) {
                panel.draft.confidence = panel.draft.kind == .hypothesis ? .tentative : .reported
                panel.draft.verification = ""
            }
            TextField("Тема для сопоставления фактов", text: $panel.draft.topic)
                .textFieldStyle(.roundedBorder)
            Picker("Достоверность", selection: $panel.draft.confidence) {
                ForEach(Confidence.allCases.filter { status in
                    panel.draft.kind == .hypothesis ? [.tentative, .disputed, .outdated].contains(status) : status != .tentative
                }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if panel.draft.kind == .hypothesis {
                TextField("Как проверить предположение?", text: $panel.draft.verification, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
            }
            Toggle("Назначить пересмотр", isOn: Binding(get: { panel.draft.review != nil }, set: {
                panel.draft.review = $0 ? Date.now.addingTimeInterval(7 * 86400) : nil
            }))
            if panel.draft.review != nil {
                DatePicker("Пересмотреть", selection: Binding(get: { panel.draft.review ?? Date() },
                                                            set: { panel.draft.review = $0 }))
            }
        }
    }

    private var taskFields: some View {
        Group {
            Picker("Приоритет", selection: $panel.draft.priority) {
                ForEach(Priority.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Задача выполнена", isOn: $panel.draft.done)
            Toggle("Указать срок", isOn: Binding(get: { panel.draft.due != nil }, set: {
                panel.draft.due = $0 ? Date.now.addingTimeInterval(86400) : nil
            }))
            if panel.draft.due != nil {
                DatePicker("Срок · МСК", selection: Binding(get: { panel.draft.due ?? Date() }, set: { panel.draft.due = $0 }))
            }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Чувствительность", selection: $panel.draft.sensitivity) {
                ForEach(Sensitivity.allCases.filter { s in
                    if panel.draft.training != nil && s == .ordinary { return false }
                    guard let d = panel.current?.current else { return !main.confidential || s == .device }
                    return (d.sensitivity == .device) == (s == .device)
                }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if panel.current?.current?.audience != nil {
                Text("Для новой версии разрешение ChatGPT нужно дать заново.").font(.caption)
            }
            if space.grants.blockedContext.contains(panel.draft.category) {
                Text("Категория исключена из контекста моделей.").foregroundStyle(Theme.warning)
            } else if panel.draft.sensitivity != .sensitive {
                Toggle("Использовать в локальной модели", isOn: $panel.draft.localContext)
            }
            if allowCloud, let registration = main.plan.audience {
                Toggle("Разрешить для текущего аккаунта ChatGPT", isOn: Binding(
                    get: { panel.draft.audience == registration },
                    set: { panel.draft.audience = $0 ? registration : nil }))
            } else if panel.draft.audience != nil {
                Button("Отозвать доступ ChatGPT к записи") { panel.draft.audience = nil }
            }
            Text(panel.draft.sensitivity == .device ? "Только клиент. В сервер разработки и ChatGPT запись не передаётся." :
                    panel.draft.sensitivity == .sensitive ? "Зашифрованная база на Mac. Запись исключена из контекста обеих моделей." :
                    "Для облака требуется явное разрешение в режиме ChatGPT. Источник и предыдущие версии не передаются.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReviewView: View {
    @Bindable var main: Client
    let space: Workspace
    let approval: Approval

    var body: some View {
        let op = approval.operation
        let prior = space.record(op.target)?.current
        VStack(alignment: .leading, spacing: 16) {
            Text(op.verb.rawValue + "?").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if op.origin == .model, let source = main.pendingPrompt {
                        Text("Предложение модели · сверьте с исходной репликой").foregroundStyle(Theme.warning)
                        Text(verbatim: source)
                    }
                    if let prior {
                        Text("Текущая версия · \(op.expected)").foregroundStyle(Theme.secondary)
                        Text(verbatim: prior.text)
                        if prior.kind.structured || prior.booking != nil {
                            Text(verbatim: Modules.detail(prior)).foregroundStyle(Theme.secondary)
                        }
                    }
                    if let draft = op.data {
                        Text(draft.kind.rawValue + " · " + draft.category.rawValue).foregroundStyle(Theme.accent)
                        Text(verbatim: draft.text).font(.title3.bold())
                        if draft.kind.structured || draft.booking != nil {
                            Text(verbatim: Modules.detail(draft)).lineSpacing(4)
                        }
                        Text("Источник · " + draft.source)
                        Text("Дата сведений · " + Intent.dateText(draft.observed))
                        if draft.isTask {
                            Text(draft.done ? "Выполнена" : "Открыта")
                            Text("Приоритет · " + draft.priority.rawValue)
                            Text(draft.due.map(Intent.dateText) ?? "Без срока")
                        } else {
                            Text(draft.confidence.rawValue)
                            if !draft.topic.isEmpty { Text("Тема · " + draft.topic) }
                            if !draft.verification.isEmpty { Text("Проверка · " + draft.verification) }
                            if let review = draft.review { Text("Пересмотр · " + Intent.dateText(review)) }
                        }
                        Text(draft.sensitivity.rawValue)
                        Text(draft.localContext && draft.sensitivity != .sensitive ? "Доступно локальной модели" : "Локальная модель исключена")
                        Text(draft.audience == nil ? "Без отправки в ChatGPT" : "Можно включать в контекст одной регистрации ChatGPT")
                    } else {
                        Text("Исчезнут текущая запись и все её версии. Прежние резервные копии и экспорт останутся.")
                            .foregroundStyle(Theme.warning)
                    }
                    if approval.dependentCount > 0 {
                        Text("Будут удалены зависимые записи и связанные задачи · \(approval.dependentCount)").foregroundStyle(Theme.warning)
                        ForEach(space.records.filter { approval.dependents[$0.id.uuidString] != nil }) { item in
                            Text(verbatim: Intent.reference(item) + " · " + (item.current?.text ?? ""))
                                .foregroundStyle(Theme.warning)
                        }
                    }
                    Divider()
                    Text("Команда · " + op.origin.rawValue + " · 0 ₽")
                    Text((op.data ?? prior)?.sensitivity == .device ? "Хранилище клиента на этом Mac" :
                            space.connected ? "Локальный сервер на этом Mac" : "Очередь на Mac до синхронизации")
                    Text("Одноразовое подтверждение действует 60 секунд.").foregroundStyle(Theme.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Отменить") { main.cancelProposal() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(op.verb.deleting ? "Удалить" : "Подтвердить", role: op.verb.deleting ? .destructive : nil) {
                    Task { await main.commit(approval) }
                }.buttonStyle(.borderedProminent).tint(op.verb.deleting ? .red : Theme.control)
            }
        }
        .padding(18).frame(width: 444, height: 455).background(Theme.background)
        .interactiveDismissDisabled().disabled(space.busy)
    }
}
