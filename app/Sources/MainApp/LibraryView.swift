import SwiftUI
import MainCore
import MainDomain

struct LibraryView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var autoJournalOnly = false
    @State private var memoryImportOpen = false

    var body: some View {
        Group {
            if let approval = space.approval {
                ReviewView(main: main, space: space, approval: approval)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        Mark().frame(width: 24)
                        Picker("Раздел", selection: Binding(get: { panel.section }, set: { panel.switchTo($0) })) {
                            ForEach(LibraryModel.Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented)
                        Spacer()
                        Button("Готово") { main.libraryOpen = false }.keyboardShortcut(.cancelAction)
                    }.padding(20)
                    Divider()
                    switch panel.section {
                    case .memories, .tasks, .study, .jobs, .sport: split
                    case .plan: PlanView(main: main, panel: panel, space: space)
                    case .journal: journal
                    case .sync: SyncView(main: main, space: space, panel: panel)
                    case .integrations:
                        if main.confidential {
                            Text("В конфиденциальном режиме сервисы отключены.").frame(maxHeight: .infinity)
                        } else {
                            IntegrationView(main: main, space: space, hub: main.integrations)
                        }
                    }
                    Divider()
                    HStack {
                        if space.busy { ProgressView().controlSize(.small) }
                        Circle().fill(space.connected ? Theme.accent : Theme.warning).frame(width: 7, height: 7)
                        Text(space.connected ? (space.networked ? "HTTPS · стенд" : "База на Mac") : "Офлайн")
                        if let sync = space.lastSync { Text(sync, style: .time) }
                        Spacer()
                        if let message = panel.message {
                            Text(verbatim: message).lineLimit(2).help(message)
                        } else { Text("Тестовый профиль · синтетические данные") }
                    }.font(.callout).foregroundStyle(Theme.secondary).padding(.horizontal, 20).frame(height: 48)
                }.disabled(space.busy || main.integrations.busy)
            }
        }
        .frame(width: 830, height: 550).background(Theme.background).tint(Theme.accent)
        .interactiveDismissDisabled(space.approval != nil || space.busy || main.integrations.busy)
        .sheet(isPresented: $memoryImportOpen) { MemoryImportView(space: space) }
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

    private var split: some View {
        HStack(spacing: 0) {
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
                    Button("Разбор задач") { panel.select(nil); panel.message = nil }
                        .buttonStyle(.bordered)
                }
                if panel.section == .jobs || panel.section == .sport {
                    Button("Сводка") { panel.select(nil); panel.message = nil }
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
                        if results.isEmpty { Text("Здесь пока пусто").foregroundStyle(Theme.secondary).padding(.top, 12) }
                    }
                }
                if panel.section == .tasks {
                    Button("Тестовая задача M0…") {
                        main.libraryOpen = false
                        main.proposeTask()
                    }.buttonStyle(.link)
                }
            }.padding(16).frame(width: 298)
            Divider()
            if panel.editing {
                EntryForm(main: main, panel: panel, space: space)
            } else if let record = panel.current, let d = record.current {
                details(record, d)
            } else if panel.section == .tasks {
                TaskTriageView(main: main, panel: panel, space: space)
            } else if panel.section == .jobs || panel.section == .sport {
                ModuleReviewView(main: main, panel: panel, space: space)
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("Журнал действий").font(.title2.bold())
                Text("До 200 событий. Содержимое записей и переписки здесь не хранится.")
                    .foregroundStyle(Theme.secondary)
                Toggle("Только автопамять", isOn: $autoJournalOnly)
                ForEach(space.journal.filter { !autoJournalOnly || $0.origin == .automaticMemory }) { event in
                    HStack {
                        Text(Intent.dateText(event.timestamp)).font(.caption)
                        Text(event.verb.rawValue).frame(width: 148, alignment: .leading)
                        Text(event.origin.rawValue).foregroundStyle(Theme.secondary)
                        Spacer()
                        Text(event.result.rawValue).foregroundStyle(event.result == .committed ? Theme.accent : Theme.warning)
                        Text(String(event.operation.uuidString.prefix(8))).monospaced().foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }.help(event.operation.uuidString)
                    Divider()
                }
                if space.journal.isEmpty { Text("Операций пока нет.") }
            }.padding(24)
        }
    }
}
