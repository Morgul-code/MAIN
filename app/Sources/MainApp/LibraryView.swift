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
    @State private var scope: TaskScope = .open
    @State private var filtersOpen = false
    @State private var metadataOpen = false
    @State private var historyOpen = false
    @FocusState private var searchFocused: Bool

    private enum TaskScope: String, CaseIterable {
        case open = "Открытые", today = "Сегодня", completed = "Готовые", all = "Все"
    }

    private enum TaskGroup: String, CaseIterable {
        case overdue = "Просрочено", today = "Сегодня", next = "Предстоящие"
        case unscheduled = "Без срока", completed = "Выполнено"
        var icon: String {
            switch self {
            case .overdue: "exclamationmark.circle"
            case .today: "sun.max"
            case .next: "calendar"
            case .unscheduled: "tray"
            case .completed: "checkmark.circle"
            }
        }
        @MainActor var tint: Color {
            switch self {
            case .overdue: Theme.warning
            case .today: Theme.signal
            default: Theme.secondary
            }
        }
    }

    private var isTaskList: Bool { panel.section == .tasks }
    private var showSideDetail: Bool { panel.current != nil }
    private var sectionSubtitle: String {
        switch panel.section {
        case .tasks: "Ваши дела"
        case .study: "Предметы и оценки"
        case .sport: "Тренировки"
        case .jobs: "Вакансии"
        default: "Личные записи"
        }
    }

    private var listSection: Bool {
        [.memories, .tasks, .study, .jobs, .sport].contains(panel.section)
    }
    private var newTitle: String {
        switch panel.section {
        case .tasks: "Новая задача"
        case .study: "Добавить предмет"
        case .jobs: "Добавить вакансию"
        case .sport: "Записать тренировку"
        default: "Новая запись"
        }
    }

    private var headerLead: some View {
        HStack(spacing: 9) {
            Button { back() } label: {
                Label(panel.editing || panel.current != nil || summary ? "Назад" : "Чат", systemImage: "chevron.left")
                    .font(.callout.weight(.medium))
            }.buttonStyle(PlanActionStyle()).keyboardShortcut(.cancelAction).help("Назад · Esc")
            Text(panel.section.rawValue).font(.callout.weight(.semibold))
                .foregroundStyle(Theme.secondary)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var overviewControl: some View {
        HStack(spacing: 3) {
            Button { summary = false } label: {
                Label("Список", systemImage: "list.bullet")
            }.buttonStyle(PlanActionStyle(selected: !summary))
                .accessibilityAddTraits(!summary ? .isSelected : [])
            Button { panel.select(nil); summary = true; panel.message = nil } label: {
                Label(isTaskList ? "Приоритеты" : "Обзор", systemImage: "chart.bar.xaxis")
            }.buttonStyle(PlanActionStyle(selected: summary))
                .accessibilityAddTraits(summary ? .isSelected : [])
        }
    }

    @ViewBuilder private var baseStatus: some View {
        if panel.section != .sync {
            Button { panel.switchTo(.sync) } label: {
                Label(space.connected ? "На Mac" : "Офлайн", systemImage: "internaldrive")
                    .font(.caption)
            }.disabled(panel.editing).buttonStyle(.plain).foregroundStyle(Theme.secondary)
        }
    }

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
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            headerLead.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            if listSection && !panel.editing && panel.current == nil {
                                overviewControl.fixedSize(horizontal: true, vertical: false)
                            }
                            baseStatus.fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                headerLead
                                Spacer(minLength: 0)
                                baseStatus
                            }
                            if listSection && !panel.editing && panel.current == nil { overviewControl }
                        }
                    }.frame(minHeight: 46).padding(.horizontal, 20).padding(.vertical, 7)
                        .background(Theme.background.opacity(0.92))
                    Divider()
                    switch panel.section {
                    case .memories, .tasks, .study, .jobs, .sport:
                        if panel.editing {
                            EntryForm(main: main, panel: panel, space: space)
                        } else if summary {
                            detail
                        } else if showSideDetail && geo.size.width >= 940 {
                            HStack(spacing: 0) {
                                list.frame(width: min(390, geo.size.width * 0.39))
                                Rectangle().fill(Theme.stroke).frame(width: 1)
                                detail
                            }
                        } else if showSideDetail {
                            detail
                        } else {
                            list
                        }
                    case .today:
                        MorningBriefingView(space: space, confidential: main.confidential,
                            gmail: !main.confidential && !main.inLab && main.gmailSession.hasFreshInbox() ? main.gmailSession.inbox : nil,
                            mailEnabled: !main.confidential && !main.inLab && main.mode != .demo,
                            openRecord: { id, revision in
                                guard main.workspace === space,
                                      let record = space.operationalRecords(confidential: main.confidential)
                                        .first(where: { $0.id == id && $0.revision == revision }),
                                      let data = record.current else {
                                    panel.message = "Запись изменилась или недоступна."; return
                                }
                                let section: LibraryModel.Section = data.isTask ? .tasks :
                                    data.course != nil ? .study : data.vacancy != nil ? .jobs :
                                    data.training != nil ? .sport : .memories
                                panel.switchTo(section); panel.select(record)
                            }, openTasks: { panel.switchTo(.tasks) },
                            openPlan: { panel.switchTo(.plan); panel.date = .now; panel.days = 1 },
                            openMail: {
                                guard !main.confidential, !main.inLab, main.mode != .demo else { return }
                                main.gmailDirectOpen = true
                            })
                    case .projects: ProjectCenterView(main: main, space: space)
                    case .automations: AutomationView(main: main, space: space, embedded: true)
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
        .background { CyberBackdrop() }
        .sheet(isPresented: $memoryImportOpen) { MemoryImportView(main: main, space: space) }
        .onChange(of: panel.section) {
            summary = false; scope = .open; filtersOpen = false
        }
        .onChange(of: panel.current?.id) {
            metadataOpen = false; historyOpen = false
        }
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

    private var hasAdvancedFilters: Bool {
        panel.category != nil || panel.filterPrivate != nil || panel.filterKind != nil ||
        !panel.stack.isEmpty || !panel.level.isEmpty || panel.format != nil || panel.stage != nil
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    listHeading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    newRecordButton
                }
                VStack(alignment: .leading, spacing: 10) { listHeading; newRecordButton }
            }
            .padding(.bottom, 14)
            HStack(spacing: 9) {
                HStack(spacing: 8) {
                    Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                        .keyboardShortcut("f", modifiers: [.command])
                        .help("Поиск · ⌘F").accessibilityLabel("Перейти к поиску")
                    TextField(isTaskList ? "Найти задачу" : "Найти запись", text: $panel.search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityLabel("Поиск")
                    if !panel.search.isEmpty {
                        Button { panel.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Theme.secondary).accessibilityLabel("Очистить поиск")
                    }
                }.padding(9)
                    .background(Theme.rail, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.stroke) }
                Button { filtersOpen.toggle() } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Фильтры", systemImage: hasAdvancedFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .font(.callout)
                        Image(systemName: hasAdvancedFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .font(.title3)
                    }.foregroundStyle(hasAdvancedFilters ? Theme.accent : Theme.secondary)
                }.buttonStyle(PlanActionStyle(selected: hasAdvancedFilters)).help("Фильтры и настройки")
                    .accessibilityLabel("Фильтры и настройки")
                    .popover(isPresented: $filtersOpen, arrowEdge: .bottom) { filterPopover }
                if panel.current != nil {
                    Button { panel.select(nil); summary = true; panel.message = nil } label: {
                        Image(systemName: "chart.bar.xaxis")
                    }.buttonStyle(PlanActionStyle()).accessibilityLabel("Обзор").help("Обзор")
                }
            }
            if panel.section == .memories {
                Button { memoryImportOpen = true } label: { Label("Импорт из ChatGPT…", systemImage: "square.and.arrow.down") }
                    .buttonStyle(PlanActionStyle()).disabled(main.confidential || space.networked)
                    .padding(.top, 8)
            }
            if isTaskList {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { taskScopes }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 4)], spacing: 4) { taskScopes }
                }.padding(.top, 10)
            }
            if hasAdvancedFilters {
                HStack {
                    Label("Применены дополнительные фильтры", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    Button("Сбросить", action: clearFilters).buttonStyle(.link)
                }.padding(.top, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if isTaskList { groupedTasks }
                    else {
                        ForEach(results) { item in
                            if let d = item.current { recordRow(item, d) }
                        }
                        if results.isEmpty { emptyList }
                    }
                }.padding(.top, 14).padding(.bottom, 20)
            }
        }.workspacePage().frame(maxHeight: .infinity, alignment: .top)
    }

    private var listHeading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(sectionSubtitle).font(.system(size: 26, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(isTaskList ? "\(results.filter { $0.current?.done == false }.count) открытых в выборке" : "\(results.count) записей в выборке")
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    private var newRecordButton: some View {
        Button { panel.start(nil, confidential: main.confidential) } label: {
            Label(newTitle, systemImage: "plus").fixedSize()
        }.buttonStyle(PlanActionStyle(primary: true))
            .keyboardShortcut("n", modifiers: [.command]).help("Создать запись · ⌘N")
    }

    @ViewBuilder private var taskScopes: some View {
        ForEach(TaskScope.allCases, id: \.self) { option in
            Button { scope = option } label: {
                HStack(spacing: 5) {
                    Text(option.rawValue).font(.callout.weight(scope == option ? .semibold : .regular))
                    Text(String(taskCount(option))).font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                }.fixedSize().padding(.horizontal, 8).padding(.vertical, 8)
                    .foregroundStyle(scope == option ? Theme.accent : Theme.secondary)
                    .overlay(alignment: .bottom) {
                        if scope == option { Capsule().fill(Theme.signal).frame(height: 2) }
                    }
            }.buttonStyle(.plain)
                .accessibilityAddTraits(scope == option ? .isSelected : [])
        }
    }

    private func taskCount(_ option: TaskScope) -> Int {
        let now = Date()
        return results.filter { item in
            guard let draft = item.current else { return false }
            let group = taskGroup(draft, now: now)
            switch option {
            case .open: return group != .completed
            case .today: return group == .today || group == .overdue
            case .completed: return group == .completed
            case .all: return true
            }
        }.count
    }

    private func clearFilters() {
        panel.category = nil; panel.filterPrivate = nil; panel.filterKind = nil
        panel.stack = ""; panel.level = ""; panel.format = nil; panel.stage = nil
    }

    private var filterPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Фильтры").font(.headline)
                Spacer()
                Button("Сбросить", action: clearFilters).buttonStyle(.link)
            }
            if panel.section == .jobs {
                CareerFilters(panel: panel)
            } else if panel.section.kind?.structured != true {
                Picker("Категория", selection: $panel.category) {
                    Text("Все").tag(MemoryCategory?.none)
                    ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                if panel.section == .memories {
                    Picker("Тип", selection: $panel.filterKind) {
                        Text("Все").tag(Kind?.none)
                        ForEach(Kind.allCases.filter { $0 != .task }, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                }
            }
            Picker("Доступ", selection: $panel.filterPrivate) {
                Text("Любая чувствительность").tag(Sensitivity?.none)
                ForEach(Sensitivity.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            if isTaskList {
                Divider()
                Text("Автоматизация").font(.headline)
                Toggle("Создавать простые задачи сразу", isOn: Binding(
                    get: { space.autoCreateSimpleTasks }, set: { enabled in
                        do { try space.setAutoCreateSimpleTasks(enabled) }
                        catch { panel.message = Client.describe(error) }
                    }
                )).disabled(main.confidential || space.networked)
                Text("Одна явно названная задача, в том числе с точным сроком, сохраняется только на Mac. Неясные даты, изменения и удаления проверяются.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if panel.section == .memories {
                Divider()
                Text("Память").font(.headline)
                Toggle("Автопамять · только Mac", isOn: Binding(
                    get: { space.autoRememberOrdinary }, set: { enabled in
                        do { try space.setAutoRememberOrdinary(enabled) }
                        catch { panel.message = Client.describe(error) }
                    }
                )).disabled(main.confidential || space.networked)
                Text("Только явные факты, цели и предпочтения из новых завершённых диалогов.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Button("Импорт из ChatGPT…") { filtersOpen = false; memoryImportOpen = true }
                    .disabled(main.confidential || space.networked)
                Button("Показать автозаписи") { panel.search = "Автопамять"; filtersOpen = false }.buttonStyle(.link)
            }
            HStack { Spacer(); Button("Готово") { filtersOpen = false }.keyboardShortcut(.defaultAction) }
        }.padding(18).frame(width: 320)
    }

    private func taskGroup(_ d: Draft, now: Date) -> TaskGroup {
        if d.done { return .completed }
        if let due = d.due, due < now { return .overdue }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Intent.zone
        if let due = d.due, calendar.isDate(now, inSameDayAs: due) { return .today }
        if let start = d.booking?.start, calendar.isDate(now, inSameDayAs: start) { return .today }
        if d.due != nil || ((d.booking?.start).map { $0 > now } ?? false) { return .next }
        return .unscheduled
    }

    private func allowed(_ group: TaskGroup) -> Bool {
        switch scope {
        case .open: group != .completed
        case .today: group == .today || group == .overdue
        case .completed: group == .completed
        case .all: true
        }
    }

    @ViewBuilder private var groupedTasks: some View {
        let now = Date()
        let rows = results.filter { item in
            item.current.map { allowed(taskGroup($0, now: now)) } ?? false
        }
        let riskByID = Dictionary(uniqueKeysWithValues: space.taskTriage(confidential: main.confidential).items
            .map { ($0.id, $0) })
        if rows.isEmpty { emptyList }
        ForEach(TaskGroup.allCases, id: \.self) { group in
            let items = rows.filter { item in item.current.map { taskGroup($0, now: now) == group } ?? false }
                .sorted(by: taskOrder)
            if !items.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: group.icon).foregroundStyle(group.tint)
                    Text(group.rawValue).font(.headline)
                    Text(String(items.count)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                    Spacer()
                }.padding(.top, 15).padding(.bottom, 7)
                    .accessibilityAddTraits(.isHeader)
                ForEach(items) { record in
                    if let d = record.current {
                        taskRow(record, d, group: group, blocked: riskByID[record.id]?.blocked == true)
                    }
                }
            }
        }
    }

    private func taskOrder(_ a: Record, _ b: Record) -> Bool {
        guard let first = a.current, let second = b.current else { return false }
        let left = first.due ?? first.booking?.start ?? Date.distantFuture
        let right = second.due ?? second.booking?.start ?? Date.distantFuture
        if left != right { return left < right }
        func rank(_ p: Priority) -> Int { switch p { case .high: 0; case .normal: 1; case .low: 2 } }
        if first.priority != second.priority { return rank(first.priority) < rank(second.priority) }
        if first.observed != second.observed { return first.observed > second.observed }
        return a.id.uuidString < b.id.uuidString
    }

    private var emptyList: some View {
        VStack(alignment: .center, spacing: 12) {
            Image(systemName: isTaskList ? "checkmark.circle" : "tray").font(.system(size: 30))
                .foregroundStyle(Theme.secondary)
            Text(panel.search.isEmpty && !hasAdvancedFilters ? "Здесь пока пусто" : "Ничего не найдено")
                .font(.title3.weight(.semibold))
            Text(panel.search.isEmpty && !hasAdvancedFilters ? "Новые записи появятся здесь." : "Попробуйте другой запрос или сбросьте фильтры.")
                .font(.callout).foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
            if panel.search.isEmpty && !hasAdvancedFilters {
                if isTaskList && scope != .open && scope != .all {
                    Button("Все открытые задачи") { scope = .open }
                        .buttonStyle(.bordered).tint(Theme.accent)
                } else {
                    Button(isTaskList ? "Создать задачу" : "Добавить запись") {
                        panel.start(nil, confidential: main.confidential)
                    }.buttonStyle(.borderedProminent).tint(Theme.control)
                }
            } else {
                Button("Сбросить поиск и фильтры") { panel.search = ""; clearFilters() }.buttonStyle(.link)
            }
        }.padding(28).frame(maxWidth: .infinity)
    }

    private func selectRecord(_ record: Record) {
        panel.select(record); panel.message = nil; summary = false
    }

    private func changeTaskCompletion(_ record: Record) {
        guard let live = space.records.first(where: { $0.id == record.id && $0.revision == record.revision }),
              var data = live.current, data.isTask, !space.isQueued(live.id),
              !main.confidential || data.sensitivity == .device else {
            panel.message = "Задача изменилась или недоступна."; return
        }
        guard data.done || !taskBlocked(live) else {
            panel.message = "Проверьте зависимость или связанный источник."; return
        }
        panel.select(live)
        data.audience = nil
        data.done.toggle()
        panel.draft = data
        panel.propose(in: space)
        panel.draft = live.current ?? data
    }

    private func taskRow(_ record: Record, _ d: Draft, group: TaskGroup, blocked: Bool) -> some View {
        let selected = panel.current?.id == record.id
        return HStack(alignment: .top, spacing: 12) {
            Button { changeTaskCompletion(record) } label: {
                Image(systemName: d.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .light))
                    .foregroundStyle(d.done ? Theme.accent : group == .overdue ? Theme.warning : Theme.secondary)
                    .frame(width: 30, height: 30)
            }.buttonStyle(.plain)
                .accessibilityLabel(d.done ? "Вернуть в работу" : "Завершить")
                .help(d.done ? "Вернуть в работу…" : "Завершить…")
                .disabled(space.isQueued(record.id) || blocked || (main.confidential && d.sensitivity != .device))
            Button { selectRecord(record) } label: {
                HStack(alignment: .top, spacing: 9) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: d.text).font(.system(size: 15, weight: .medium))
                            .foregroundStyle(d.done ? Theme.secondary : Color.primary)
                            .strikethrough(d.done).multilineTextAlignment(.leading)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { taskMetadata(d, group: group, blocked: blocked, queued: space.isQueued(record.id)) }
                            VStack(alignment: .leading, spacing: 5) { taskMetadata(d, group: group, blocked: blocked, queued: space.isQueued(record.id)) }
                        }.font(.caption)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                        .padding(.top, 4)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(WorkspaceRowButtonStyle(selected: selected)).accessibilityAddTraits(selected ? .isSelected : [])
        }.padding(.horizontal, 9).padding(.vertical, 10)
            .background(selected ? Theme.accent.opacity(0.09) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    @ViewBuilder private func taskMetadata(_ d: Draft, group: TaskGroup, blocked: Bool, queued: Bool) -> some View {
        if let due = d.due {
            Label(compactDate(due), systemImage: "calendar")
                .foregroundStyle(group == .overdue ? Theme.warning : group == .today ? Theme.signal : Theme.secondary)
        } else if let start = d.booking?.start {
            Label(compactDate(start), systemImage: "clock").foregroundStyle(Theme.secondary)
        }
        if d.category != .general { Text(d.category.rawValue).foregroundStyle(Theme.secondary) }
        if d.priority == .high { Label("Важно", systemImage: "flag.fill").foregroundStyle(Theme.signal) }
        if d.priority == .low { Label("Низкий", systemImage: "flag").foregroundStyle(Theme.secondary) }
        if queued { Label("Ожидает", systemImage: "clock").foregroundStyle(Theme.warning) }
        if blocked { Label("Зависимость", systemImage: "lock").foregroundStyle(Theme.warning) }
    }

    private func compactDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Intent.zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = Intent.zone
        formatter.dateFormat = "HH:mm"
        if calendar.isDateInToday(date) { return "Сегодня, " + formatter.string(from: date) }
        if calendar.isDateInTomorrow(date) { return "Завтра, " + formatter.string(from: date) }
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        formatter.dateFormat = sameYear ? "d MMM, HH:mm" : "dd.MM.yyyy, HH:mm"
        return formatter.string(from: date)
    }

    private func recordRow(_ record: Record, _ d: Draft) -> some View {
        let icon: String = switch panel.section {
        case .study: "graduationcap"
        case .jobs: "briefcase"
        case .sport: "figure.mixed.cardio"
        default: "bookmark"
        }
        let selected = panel.current?.id == record.id
        return Button { selectRecord(record) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accent).font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32).background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: d.text).font(.system(size: 15, weight: .medium))
                        .multilineTextAlignment(.leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Text(subtitle(d)).font(.callout).foregroundStyle(Theme.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if space.isQueued(record.id) { Image(systemName: "clock").foregroundStyle(Theme.warning) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                    .padding(.top, 4)
            }.padding(11).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .background(selected ? Theme.accent.opacity(0.12) : Theme.rail.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(WorkspaceRowButtonStyle(selected: selected)).accessibilityAddTraits(selected ? .isSelected : [])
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
            VStack(alignment: .leading, spacing: 20) {
                Text(d.isTask ? (d.done ? "Выполнено" : "Открытая задача") : d.kind.rawValue)
                    .font(.callout.weight(.medium)).foregroundStyle(Theme.accent)
                Text(verbatim: d.text).font(.system(size: 25, weight: .semibold))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if space.isQueued(item.id) {
                    Label("Операция ожидает подтверждения", systemImage: "clock")
                        .foregroundStyle(Theme.warning).font(.callout)
                }
                if d.isTask {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { detailTaskTags(d) }
                        VStack(alignment: .leading, spacing: 8) { detailTaskTags(d) }
                    }
                    if let start = d.booking?.start {
                        Label("Начало: " + Intent.dateText(start), systemImage: "clock")
                            .font(.callout).foregroundStyle(Theme.secondary)
                    }
                }
                if d.kind.structured || (!d.isTask && d.booking != nil) || d.kind == .goal {
                    DashboardCard {
                        Text(verbatim: Modules.detail(d)).textSelection(.enabled).lineSpacing(4)
                    }
                }
                if (d.kind.structured && d.rules == nil) || d.kind == .goal {
                    ModuleActions(main: main, panel: panel, space: space, item: item, data: d)
                }
                HStack(spacing: 10) {
                    if d.isTask {
                        Button { changeTaskCompletion(item) } label: {
                            Label(d.done ? "Вернуть в работу" : "Завершить", systemImage: d.done ? "arrow.uturn.backward" : "checkmark")
                        }.buttonStyle(.borderedProminent).tint(Theme.control)
                            .disabled(taskBlocked(item) && !d.done)
                    }
                    Button { panel.start(item, confidential: main.confidential) } label: {
                        Label("Изменить", systemImage: "pencil")
                    }.buttonStyle(.bordered)
                    Spacer(minLength: 0)
                    Menu {
                        Button("Удалить…", role: .destructive) { panel.propose(in: space, deleting: true) }
                    } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).frame(width: 34)
                    .help("Другие действия").accessibilityLabel("Другие действия")
                }.disabled(space.isQueued(item.id) || (main.confidential && d.sensitivity != .device))
                if main.confidential && d.sensitivity != .device {
                    Text("В конфиденциальном режиме доступны правки записей «Только на Mac».")
                        .foregroundStyle(Theme.secondary).font(.caption)
                }
                if d.isTask && taskBlocked(item) && !d.done {
                    Label("Проверьте зависимость или связанный источник.", systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(Theme.warning)
                }
                Divider().overlay(Theme.stroke)
                DisclosureGroup(isExpanded: $metadataOpen) {
                    VStack(alignment: .leading, spacing: 10) {
                        metadata("Категория", d.category.rawValue)
                        metadata("Источник", d.source)
                        metadata("Дата сведений", Intent.dateText(d.observed))
                        if !d.topic.isEmpty { metadata("Тема", d.topic) }
                        if !d.isTask { metadata("Достоверность", d.confidence.rawValue) }
                        if !d.verification.isEmpty { metadata("Проверка", d.verification) }
                        if let review = d.review { metadata("Пересмотреть", Intent.dateText(review)) }
                        if let due = d.due { metadata("Срок", Intent.dateText(due)) }
                        metadata("Чувствительность", d.sensitivity.rawValue)
                        metadata("Облачный доступ", d.audience == nil ? "Выключен" : "Одна регистрация ChatGPT")
                        if d.isTask, d.booking != nil { metadata("Планирование", Modules.detail(d)) }
                        metadata("Версия", String(item.revision))
                        metadata("Номер", Intent.reference(item))
                    }.padding(.top, 10)
                } label: {
                    Label("Подробнее о записи", systemImage: "info.circle").font(.headline)
                }
                DisclosureGroup(isExpanded: $historyOpen) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(item.history.reversed(), id: \.number) { v in
                            DashboardCard {
                                Text("v\(v.number) · \(Intent.dateText(v.saved)) · \(v.origin.rawValue)")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                Text(verbatim: v.data.text).textSelection(.enabled)
                                if v.data.kind.structured || v.data.booking != nil {
                                    Text(verbatim: Modules.detail(v.data)).font(.caption).foregroundStyle(Theme.secondary)
                                }
                                Text(v.data.kind.rawValue + " · " + v.data.category.rawValue + " · " + v.data.sensitivity.rawValue)
                                    .font(.caption)
                                Text(v.data.source + " · " + v.data.confidence.rawValue).font(.caption)
                                if let due = v.data.due { Text(Intent.dateText(due)).font(.caption) }
                                if v.data.isTask { Text(v.data.done ? "Выполнена" : "Открыта").font(.caption) }
                                if !v.data.verification.isEmpty { Text(v.data.verification).textSelection(.enabled) }
                            }
                        }
                    }.padding(.top, 10)
                } label: {
                    Label("История изменений (\(item.history.count))", systemImage: "clock.arrow.circlepath").font(.headline)
                }
            }.frame(maxWidth: 700, alignment: .leading).padding(24)
                .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func taskBlocked(_ item: Record) -> Bool {
        space.taskTriage(confidential: main.confidential).items.first(where: { $0.id == item.id })?.blocked == true
    }

    @ViewBuilder private func detailTaskTags(_ d: Draft) -> some View {
        DashboardTag(title: d.priority.rawValue, icon: "flag", tint: d.priority == .high ? Theme.signal : Theme.secondary)
        DashboardTag(title: d.due.map(compactDate) ?? "Без срока", icon: "calendar",
                     tint: d.due.map { $0 < Date() && !d.done } == true ? Theme.warning : Theme.accent)
    }

    private func metadata(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Theme.secondary)
            Text(verbatim: value).font(.callout).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
                    }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 14))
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
