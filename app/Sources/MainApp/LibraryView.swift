import SwiftUI
import MainCore
import MainDomain

struct LibraryView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var autoJournalOnly = false
    @State private var memoryImportOpen = false

    @State private var leaveEditor = false
    @State private var summary = false

    private func back() {
        if panel.editing { leaveEditor = true }
        else if panel.current != nil || summary { panel.select(nil); summary = false }
        else { main.libraryOpen = false }
    }

    var body: some View {
        GeometryReader { geo in
            if let approval = space.approval {
                ReviewView(main: main, space: space, approval: approval)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button { back() } label: {
                            Label(panel.editing || panel.current != nil || summary ? "Назад" : "В чат", systemImage: "chevron.left")
                        }.keyboardShortcut(.cancelAction).help("Назад · Esc")
                        Text(panel.section == .integrations ? "Сервисы" : panel.section.rawValue)
                            .font(.title2.bold()).padding(.leading, 6)
                        Spacer()
                        if panel.section != .sync {
                            Button { panel.switchTo(.sync) } label: {
                                Label(space.connected ? "На Mac" : "Офлайн", systemImage: "internaldrive")
                            }.disabled(panel.editing).buttonStyle(.plain).foregroundStyle(Theme.secondary)
                        }
                    }.frame(height: 62).padding(.horizontal, 18)
                    Divider()
                    switch panel.section {
                    case .memories, .tasks, .study, .jobs, .sport:
                        if panel.editing {
                            EntryForm(main: main, panel: panel, space: space)
                        } else if geo.size.width < 745 {
                            if panel.current != nil || summary { detail }
                            else { list.frame(maxWidth: .infinity) }
                        } else {
                            HStack(spacing: 0) {
                                list.frame(width: 298)
                                Divider()
                                detail
                            }
                        }
                    case .plan: PlanView(main: main, panel: panel, space: space)
                    case .journal: journal
                    case .sync: SyncView(main: main, space: space, panel: panel)
                    case .integrations:
                        if main.confidential {
                            Text("В приватном режиме сервисы отключены.").frame(maxHeight: .infinity)
                        } else {
                            IntegrationView(main: main, space: space, hub: main.integrations)
                        }
                    }
                    if space.busy || panel.message != nil {
                        HStack {
                            if space.busy { ProgressView().controlSize(.small) }
                            if let message = panel.message {
                                Text(verbatim: message).lineLimit(3).help(message).textSelection(.enabled)
                                Spacer()
                                Button { panel.message = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Закрыть")
                            }
                        }.foregroundStyle(Theme.secondary).padding(10).background(Theme.rail)
                    }
                }.disabled(space.busy || main.integrations.busy)
            }
        }
        .sheet(isPresented: $memoryImportOpen) { MemoryImportView(space: space) }
        .onChange(of: panel.section) { summary = false }
        .alert("Закрыть редактор?", isPresented: $leaveEditor) {
            Button("Продолжить редактирование", role: .cancel) {}
            Button("Удалить черновик", role: .destructive) { panel.select(panel.current) }
        } message: { Text("Несохранённые изменения пропадут.") }
        .onDisappear { main.integrations.cancel() }
    }

    private var results: [Record] {
        space.records.filter { item in
            guard let d = item.current, d.isTask == (panel.section == .tasks),
                  panel.section.kind == nil || panel.section.kind == d.kind,
                  panel.category == nil || panel.category == d.category,
                  panel.filterPrivate == nil || panel.filterPrivate == d.sensitivity,
                  panel.filterKind == nil || panel.filterKind == d.kind else { return false }
            if panel.section == .jobs, d.vacancy?.matches(stack: panel.stack, level: panel.level,
                    format: panel.format, stage: panel.stage) != true { return false }
            return panel.search.isEmpty || [d.text, d.source, d.topic, Modules.detail(d), Intent.reference(item)]
                .joined(separator: " ").localizedCaseInsensitiveContains(panel.search)
        }
    }

    private var list: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("Поиск по тексту и источнику", text: $panel.search)
                        .textFieldStyle(.roundedBorder)
                    Button { panel.start(nil, confidential: main.confidential) } label: { Image(systemName: "plus") }
                        .help("Добавить запись").accessibilityLabel("Добавить")
                }
                if panel.section == .memories {
                    Toggle("Автопамять · только Mac", isOn: Binding(
                        get: { space.autoRememberOrdinary }, set: { enabled in
                            do { try space.setAutoRememberOrdinary(enabled) }
                            catch { panel.message = Client.describe(error) }
                        }
                    )).disabled(main.confidential || space.networked)
                    .help("Сохраняет только явные факты, цели и предпочтения из новых завершённых диалогов. Без отправки записей в облако и без подтверждения каждой записи.")
                    Button("Импорт из ChatGPT…") { memoryImportOpen = true }
                        .buttonStyle(.bordered).disabled(main.confidential || space.networked)
                    Button("Показать автозаписи") { panel.search = "Автопамять" }.buttonStyle(.link)
                }
                if panel.section == .jobs {
                    CareerFilters(panel: panel)
                } else if panel.section.kind?.structured != true {
                HStack {
                    Picker("Категория", selection: $panel.category) {
                        Text("Все категории").tag(MemoryCategory?.none)
                        ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.labelsHidden()
                    if panel.section == .memories {
                        Picker("Тип", selection: $panel.filterKind) {
                            Text("Все типы").tag(Kind?.none)
                            ForEach(Kind.allCases.filter { $0 != .task }, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }.labelsHidden()
                    }
                }
                }
                Picker("Приватность", selection: $panel.filterPrivate) {
                    Text("Любая чувствительность").tag(Sensitivity?.none)
                    ForEach(Sensitivity.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden()
                if panel.section == .tasks {
                    Toggle("Простые задачи без подтверждения", isOn: Binding(
                        get: { space.autoCreateSimpleTasks }, set: { enabled in
                            do { try space.setAutoCreateSimpleTasks(enabled) }
                            catch { panel.message = Client.describe(error) }
                        }
                    )).disabled(main.confidential || space.networked)
                    .help("Создание одной явно названной задачи без даты или времени сохраняется только на Mac. Планы, изменения и удаления по-прежнему проверяются.")
                    Button("Разбор задач") { panel.select(nil); summary = true; panel.message = nil }
                        .buttonStyle(.bordered)
                }
                if [.jobs,.sport,.study,.memories].contains(panel.section) {
                    Button("Сводка") { panel.select(nil); summary = true; panel.message = nil }
                        .buttonStyle(.bordered)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(results) { record in
                            if let d = record.current {
                                Button { panel.select(record); panel.message = nil } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(d.isTask ? (d.done ? "Выполнена" : "Открыта") : d.kind.rawValue)
                                            Spacer()
                                            if space.isQueued(record.id) { Image(systemName: "clock") }
                                            if d.sensitivity != .ordinary { Image(systemName: "lock") }
                                            Text(Intent.reference(record))
                                        }.font(.caption).foregroundStyle(Theme.accent)
                                        Text(verbatim: d.text).multilineTextAlignment(.leading).lineLimit(2)
                                        Text(subtitle(d))
                                            .foregroundStyle(Theme.secondary).font(.caption)
                                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(panel.current?.id == record.id ? Theme.accent.opacity(0.13) : Theme.panel,
                                                    in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain)
                            }
                        }
                        if results.isEmpty { Text(panel.search.isEmpty ? "Нет записей. Нажмите +, чтобы добавить первую." : "Ничего не найдено. Проверьте фильтры.").foregroundStyle(Theme.secondary).padding(.top, 12) }
                    }
                }
            }.padding(16)
    }

    @ViewBuilder private var detail: some View {
            if let record = panel.current, let d = record.current {
                details(record, d)
            } else if panel.section == .tasks {
                TaskTriageView(main: main, panel: panel, space: space)
            } else if panel.section == .jobs || panel.section == .sport {
                ModuleReviewView(main: main, panel: panel, space: space)
            } else if panel.section == .study {
                StudyOverviewView(main: main, panel: panel, space: space)
            } else if panel.section == .memories {
                MemoryOverviewView(main: main, panel: panel, space: space)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: panel.section == .tasks ? "checklist" : "books.vertical")
                        .font(.system(size: 32)).foregroundStyle(Theme.accent)
                    Text(panel.section.kind?.structured == true ? panel.section.rawValue :
                            panel.section == .tasks ? "Личные задачи" : "Долговременная память").font(.title2.bold())
                    Text(intro)
                        .foregroundStyle(Theme.secondary).multilineTextAlignment(.center).frame(width: 310)
                    Button(panel.section == .tasks ? "Создать задачу" : "Добавить запись") {
                        panel.start(nil, confidential: main.confidential)
                    }.controlSize(.large)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
    }

    private func subtitle(_ d: Draft) -> String {
        if let c = d.course { return c.result.message }
        if let v = d.vacancy { return v.stage.rawValue + " · " + v.format.rawValue }
        if d.training != nil { return Intent.dateText(d.observed) }
        return (d.booking?.start ?? d.due).map(Intent.dateText) ?? d.category.rawValue
    }

    private var intro: String {
        switch panel.section {
        case .study: "Добавьте предмет, формулу и срок. MAIN рассчитает балл и предложит план подготовки."
        case .jobs: "Добавьте вакансию вручную. Сравните стек и подготовьте черновик отклика без отправки."
        case .sport: "Запишите приёмы, трудности и самочувствие после тренировки."
        case .tasks: "Создайте задачу здесь или в диалоге."
        default: "Сохраните запись с источником. Для гипотезы укажите способ проверки."
        }
    }

    private func details(_ item: Record, _ d: Draft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(d.kind.rawValue + " · " + d.category.rawValue).foregroundStyle(Theme.accent)
                    Spacer()
                    Text("Версия \(item.revision)").foregroundStyle(Theme.secondary)
                }
                Text(verbatim: d.text).font(.title3.bold()).textSelection(.enabled)
                if d.kind.structured || d.booking != nil || d.kind == .goal {
                    Text(verbatim: Modules.detail(d)).textSelection(.enabled).lineSpacing(4)
                    if (d.kind.structured && d.rules == nil) || d.kind == .goal {
                        ModuleActions(main: main, panel: panel, space: space, item: item, data: d)
                    }
                }
                Label(d.source, systemImage: "link")
                Text("Дата сведений · " + Intent.dateText(d.observed))
                if !d.topic.isEmpty { Text("Тема · " + d.topic) }
                if !d.isTask { Text(d.confidence.rawValue) }
                if !d.verification.isEmpty { Text("Проверка · " + d.verification) }
                if let review = d.review { Text("Пересмотреть · " + Intent.dateText(review)) }
                if d.isTask { Text("Приоритет · " + d.priority.rawValue) }
                if let due = d.due { Text("Срок · " + Intent.dateText(due)) }
                Text(d.sensitivity.rawValue + (d.audience == nil ? " · облако выключено" : " · доступ одной регистрации ChatGPT"))
                    .foregroundStyle(Theme.secondary)
                HStack {
                    Button("Изменить") { panel.start(item, confidential: main.confidential) }
                    if d.isTask {
                        Button(d.done ? "Вернуть в работу" : "Завершить") {
                            panel.draft = d
                            panel.draft.audience = nil
                            panel.draft.done.toggle()
                            panel.propose(in: space)
                            panel.draft = d
                        }
                    }
                    Spacer()
                    Button("Удалить…", role: .destructive) { panel.propose(in: space, deleting: true) }
                }.disabled(space.isQueued(item.id) || (main.confidential && d.sensitivity != .device))
                if main.confidential && d.sensitivity != .device {
                    Text("В конфиденциальном режиме доступны правки записей «Только на Mac».")
                        .foregroundStyle(Theme.secondary).font(.caption)
                }
                Divider()
                Text("История изменений").font(.headline)
                ForEach(item.history.reversed(), id: \.number) { v in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("v\(v.number) · \(Intent.dateText(v.saved)) · \(v.origin.rawValue)").font(.caption)
                            .foregroundStyle(Theme.secondary)
                        Text(verbatim: v.data.text)
                        if v.data.kind.structured || v.data.booking != nil {
                            Text(verbatim: Modules.detail(v.data)).font(.caption).foregroundStyle(Theme.secondary)
                        }
                        Text(v.data.kind.rawValue + " · " + v.data.category.rawValue + " · " + v.data.sensitivity.rawValue)
                            .font(.caption)
                        Text(v.data.source + " · " + v.data.confidence.rawValue).font(.caption)
                        if let due = v.data.due { Text(Intent.dateText(due)).font(.caption) }
                        if v.data.isTask { Text(v.data.done ? "Выполнена" : "Открыта").font(.caption) }
                        if !v.data.verification.isEmpty { Text(v.data.verification) }
                    }.padding(.vertical, 4)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
    }

    private var journal: some View {
        let groups = JournalGroup.rows(space.journal, queue: Set(space.queue.map(\.id)))
            .filter { !autoJournalOnly || $0.latest.origin == .automaticMemory }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Toggle("Только автопамять", isOn: $autoJournalOnly)
                Text("Последние 200 событий сгруппированы по операциям. Раскройте строку для сверки.")
                    .foregroundStyle(Theme.secondary)
                if groups.isEmpty { Text("Пока нет операций по этому фильтру.").font(.headline) }
                ForEach(groups) { group in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group.id.uuidString).monospaced().textSelection(.enabled)
                            ForEach(group.events) { event in
                                HStack {
                                    Text(event.timestamp, format: .dateTime.day().month().hour().minute().second())
                                    Text(event.origin.rawValue)
                                    Spacer()
                                    Text(event.result.rawValue)
                                }
                            }
                        }.font(.callout).padding(.top, 8).foregroundStyle(Theme.secondary)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.latest.verb.rawValue).font(.headline)
                                Text(Intent.dateText(group.latest.timestamp) + " · " + group.id.uuidString.prefix(8))
                                    .font(.caption).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Text(group.title).foregroundStyle(group.outcome == .committed ? Theme.accent : Theme.signal)
                        }
                    }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(18)
        }
    }
}

struct JournalGroup: Identifiable {
    let events: [Audit]
    let outcome: Outcome?
    var latest: Audit { events[0] }
    var id: UUID { latest.operation }
    var title: String { outcome?.rawValue ?? "Нужна сверка" }

    static func rows(_ journal: [Audit], queue: Set<UUID>) -> [Self] {
        Dictionary(grouping: journal, by: \.operation).map { id, entries in
            let events = entries.sorted { $0.timestamp > $1.timestamp }
            let terminal = events.filter { $0.result != .pending }
            let result: Outcome?
            if queue.contains(id) { result = .pending }
            else if terminal.contains(where: { $0.result == .committed }) &&
                        terminal.contains(where: { $0.result != .committed }) { result = nil }
            else if let last = terminal.first,
                    !terminal.contains(where: { $0.timestamp == last.timestamp && $0.result != last.result }) {
                result = last.result
            } else { result = nil }
            return Self(events: events, outcome: result)
        }.sorted { $0.latest.timestamp > $1.latest.timestamp }
    }
}
