import SwiftUI
import Observation
@preconcurrency import EventKit
import CryptoKit
import MainCore
import MainDomain

/// The selected calendars are stored encrypted in this MAIN profile, separately
/// from the global macOS permission. Event snapshots are never archived or sent
/// to models. Only specific reviewed local copies and manually confirmed writes.
@MainActor
struct CalendarReadView: View {
    let main: Client
    let space: Workspace
    let chatRequest: CalendarChatRequest?
    init(main: Client, space: Workspace, chatRequest: CalendarChatRequest? = nil) {
        self.main = main; self.space = space; self.chatRequest = chatRequest
    }
    @Environment(\.dismiss) private var dismiss
    @State private var reader = CalendarReadModel()
    private enum Presentation: String, CaseIterable { case week = "Календарь", list = "Список" }
    @State private var presentation: Presentation = .week
    @State private var selectedDay: Date?
    @State private var connectionDetails = false
    @State private var selected = Set<UUID>()
    @State private var confirmingImport = false
    @State private var creating = false
    @State private var createTitle = ""
    @State private var createCalendar = ""
    @State private var createStart = Date().addingTimeInterval(3600)
    @State private var createEnd = Date().addingTimeInterval(7200)
    @State private var proposal: CalendarCreateDraft?
    @State private var chatReviewResolved = false
    private var allowed: Bool { !main.inLab && !main.confidential }

    @ViewBuilder private var observationPanel: some View {
        if allowed, main.mode != .demo, main.workspace === space, !space.networked {
            let binding = reader.canRead && reader.applied(space: space) ?
                space.calendarSelection.flatMap { AgentServiceBinding.calendar($0, profile: main.profileNamespace.scope) } : nil
            let cache = reader.page.flatMap { page in reader.fetched.map { ObservationCache.calendar(page, fetched: $0) } }
            ObservationCachePanel(source: .calendar, space: space, binding: binding,
                cache: binding != nil ? cache : nil, confidential: main.confidential)
                .disabled(reader.connecting || main.locked)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            connectionControls
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if reader.connected {
                        DisclosureGroup("Как подключён календарь и какие есть права", isExpanded: $connectionDetails) {
                            permissionDetails.padding(.top, 5)
                        }.font(.caption).foregroundStyle(Theme.secondary)
                    } else { permissionDetails.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10)) }
                    if let chatRequest, !chatReviewResolved {
                        Label("Черновик из чата: " + chatRequest.title + " · " + chatRequest.start.formatted(date: .abbreviated, time: .shortened) + " (" + chatRequest.timeZone + "). Выберите календарь. Ничего ещё не записано.", systemImage: "calendar.badge.plus")
                            .font(.callout).foregroundStyle(Theme.accent)
                    }
                    if reader.connected {
                        calendarChoices
                        if creating { createForm }
                    }
                    if let message = reader.message {
                        Text(verbatim: message).font(.callout).foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if reader.connected {
                        DisclosureGroup("Наблюдение за календарём") { observationPanel }
                            .disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 8))
                    } else { observationPanel }
                    if let page = reader.page { eventContent(page) }
                    else if reader.connected && !creating {
                        Label("Сохраните выбор календарей, чтобы увидеть события.", systemImage: "calendar")
                            .font(.callout).foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 100)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if reader.page != nil { importFooter }
        }
        .padding(16).frame(minWidth: 620, idealWidth: 920, minHeight: 490, idealHeight: 690)
        .background(Theme.background)
        .onAppear {
            reader.activate()
            if let request = chatRequest {
                creating = true; createTitle = request.title; createStart = request.start; createEnd = request.end
                createCalendar = ""; proposal = nil
            }
            if allowed && space.calendarSelection != nil { reader.connect(space: space, prompt: false) }
        }
        .onDisappear { reader.close(); selected.removeAll(); proposal = nil; createTitle = "" }
        .onChange(of: reader.fetched) { _, _ in selected.removeAll() }
        .onChange(of: allowed) { _, enabled in
            if !enabled { reader.close(); selected.removeAll(); proposal = nil; creating = false }
            else { reader.activate() }
        }
        .confirmationDialog("Сохранить \(selected.count) фиксированных событий в локальном плане?", isPresented: $confirmingImport, titleVisibility: .visible) {
            Button("Сохранить только на Mac") { importSelected() }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Копируются только выбранные заголовки и время. Конфликты и повторы будут пропущены. Исходные события останутся без изменений.") }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar")
                .font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 42, height: 42).background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text("Календарь").font(.title2.bold())
                HStack(spacing: 5) {
                    Circle().fill(reader.connected ? Color(red: 0.38, green: 0.87, blue: 0.70) : Theme.secondary).frame(width: 6, height: 6)
                    Text(reader.connected ? "macOS · подключён" : "macOS · не подключён").font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.secondary) }
                .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
        }
    }

    private var permissionDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Календари iCloud, Google и других аккаунтов, уже подключённых к приложению «Календарь» на Mac. Это не прямой Google OAuth.")
                .font(.callout)
            Text("Для чтения macOS требует полный доступ. MAIN запоминает выбор календарей только в этом профиле. Данные не отправляются моделям автоматически; запись в календарь — только после отдельного подтверждения.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private var connectionControls: some View {
        HStack(spacing: 8) {
            Button {
                selected.removeAll()
                if allowed { reader.connect(space: space, prompt: true) }
            } label: {
                Label(reader.connected ? "Обновить" : "Подключить", systemImage: reader.connected ? "arrow.clockwise" : "link")
            }.buttonStyle(PlanActionStyle(primary: !reader.connected)).disabled(reader.connecting || !allowed)
            if space.calendarSelection != nil {
                Button("Отключить MAIN") {
                    selected.removeAll(); proposal = nil; creating = chatRequest != nil && !chatReviewResolved
                    do { try space.setCalendarSelection(nil); reader.disconnect() }
                    catch { reader.notice(Client.describe(error)) }
                }.buttonStyle(PlanActionStyle()).disabled(reader.connecting || space.busy)
            }
            if reader.connected {
                Button {
                    creating.toggle(); proposal = nil
                    if creating, let request = chatRequest, !chatReviewResolved {
                        createTitle = request.title; createStart = request.start; createEnd = request.end; createCalendar = ""
                    } else if creating {
                        createCalendar = reader.writableChoices.first?.id ?? ""
                        createTitle = ""
                        createStart = Date(timeIntervalSince1970: floor(Date().addingTimeInterval(3600).timeIntervalSince1970 / 60) * 60)
                        createEnd = createStart.addingTimeInterval(3600)
                    }
                } label: { Label(creating ? "Скрыть форму" : "Новое событие", systemImage: creating ? "chevron.up" : "plus") }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(!allowed || reader.writableChoices.isEmpty || !reader.applied(space: space))
            }
            Spacer(minLength: 0)
            if reader.connecting { ProgressView().controlSize(.small) }
            if let fetched = reader.fetched { Text(fetched, style: .time).font(.caption).foregroundStyle(Theme.secondary) }
        }
    }

    private var calendarChoices: some View {
        DisclosureGroup("Календари · \(reader.selection.count) выбрано", isExpanded: $reader.choicesOpen) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(reader.calendars) { item in
                        Toggle(isOn: Binding(get: { reader.selection.contains(item.id) }, set: { enabled in
                            reader.toggle(item.id, enabled: enabled); selected.removeAll()
                            creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = ""
                        })) {
                            HStack(spacing: 6) {
                                Circle().fill(CalendarDisplayText.color(item.label)).frame(width: 7, height: 7)
                                Text(verbatim: item.label + (item.writable ? "" : " · только чтение"))
                            }
                        }.toggleStyle(.checkbox)
                    }
                }.padding(.top, 5)
            }.frame(maxHeight: 105)
            HStack {
                Button("Выбрать все") { reader.chooseAll(); selected.removeAll(); creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = "" }
                Button("Снять выбор") { reader.clearChoice(); selected.removeAll(); creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = "" }
                Spacer(minLength: 0)
                Button("Сохранить выбор и показать") {
                    guard allowed else { return }
                    do { try reader.applySelection(space: space); selected.removeAll() }
                    catch { reader.notice(Client.describe(error)) }
                }.disabled(!allowed || space.busy || reader.selection.count > 256)
            }
        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.rail, cardPadding: 9, cornerRadius: 9))
    }

    @ViewBuilder private func eventContent(_ page: CalendarReadPage) -> some View {
        let calendar = page.window.calendar
        let days = CalendarWeekProjection.days(page)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let first = days.first, let last = days.last {
                    Text(verbatim: CalendarDisplayText.date(first.start, pattern: "d MMM", calendar: calendar) + " — " + CalendarDisplayText.date(last.start, pattern: "d MMM yyyy", calendar: calendar))
                        .font(.headline)
                }
                Text("Сегодня и следующие 7 дней · \(page.rows.count + page.additional) событий").font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Picker("Вид", selection: $presentation) {
                Label("Календарь", systemImage: "calendar").tag(Presentation.week)
                Label("Список", systemImage: "list.bullet").tag(Presentation.list)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
        }
        Text("Время событий: \(calendar.timeZone.identifier) · план MAIN: \(Schedule.calendar.timeZone.identifier)")
            .font(.caption2).foregroundStyle(Theme.secondary)
        if presentation == .week, let activeDay = days.first(where: { $0.start == selectedDay }) ?? days.first {
            CalendarWeekGrid(page: page, selectedDay: activeDay.start) { selectedDay = $0 }
            HStack {
                Text(verbatim: CalendarDisplayText.date(activeDay.start, pattern: "EEEE, d MMMM", calendar: calendar).capitalized)
                    .font(.headline)
                if calendar.isDate(activeDay.start, inSameDayAs: Date()) {
                    Text("СЕГОДНЯ").font(.caption2.bold()).foregroundStyle(Theme.signal)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(Theme.signal.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 0)
                Text("\(activeDay.events.count) событий").font(.caption).foregroundStyle(Theme.secondary)
            }.padding(.top, 4)
            if activeDay.events.isEmpty {
                emptyAgenda(page.additional > 0 ? "В показанной части сводки нет событий." : "В выбранных календарях на этот день событий нет.")
            } else {
                ForEach(activeDay.events) { slice in eventRow(slice.row, calendar: calendar, slice: slice) }
            }
        } else {
            if page.rows.isEmpty { emptyAgenda("В выбранных календарях за этот период событий нет.") }
            else { ForEach(page.rows) { row in eventRow(row, calendar: calendar) } }
            if page.additional > 0 {
                Text("Первые 200 событий. Ещё \(page.additional) не отображаются.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }

    private func emptyAgenda(_ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar.badge.checkmark").font(.title3).foregroundStyle(Theme.accent)
            Text(verbatim: text).font(.callout).foregroundStyle(Theme.secondary)
        }.frame(maxWidth: .infinity, minHeight: 80).background(Theme.rail, in: RoundedRectangle(cornerRadius: 10))
    }

    private var importFooter: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Выбрано для плана: \(selected.count)").font(.callout.weight(.medium))
                Text("Копии независимы от источника; начавшиеся, длинные и целодневные события — только просмотр.")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Button("В план (\(selected.count))…") { confirmingImport = true }
                .buttonStyle(.borderedProminent).disabled(!allowed || selected.isEmpty || space.networked || space.busy || !reader.applied(space: space))
        }.padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func eventRow(_ row: CalendarReadRow, calendar: Calendar, slice: CalendarDaySlice? = nil) -> some View {
        let duplicate = row.copySource.map { source in space.records.contains { $0.current?.source == source } } ?? false
        let eligible = row.copyMinutes(now: Date()) != nil && !duplicate
        let checked = selected.contains(row.id)
        let color = CalendarDisplayText.color(row.calendarLabel)
        return HStack(alignment: .top, spacing: 10) {
            Capsule().fill(color).frame(width: 4, height: 40)
            VStack(alignment: .leading, spacing: 4) {
                if let slice {
                    Text(verbatim: CalendarDisplayText.shortTime(slice, calendar: calendar)).font(.caption.weight(.semibold)).foregroundStyle(color)
                }
                Text(verbatim: row.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: period(row, calendar: calendar)).foregroundStyle(Theme.secondary).font(.callout)
                HStack(spacing: 5) {
                    Text(verbatim: row.calendarLabel ?? "Календарь").font(.caption).foregroundStyle(color)
                    if duplicate { Text("· уже в плане").font(.caption).foregroundStyle(Theme.secondary) }
                    else if !eligible { Text("· только просмотр").font(.caption).foregroundStyle(Theme.secondary) }
                }
            }
            Spacer(minLength: 0)
            Toggle(isOn: Binding(get: { checked }, set: { enabled in
                if enabled { selected.insert(row.id) } else { selected.remove(row.id) }
            })) { Text("В план") }.toggleStyle(.checkbox).labelsHidden()
                .disabled(!eligible || !allowed).accessibilityLabel(Text(verbatim: "Выбрать в план: " + row.title))
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(checked ? color.opacity(0.12) : Theme.rail, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(checked ? color.opacity(0.7) : Theme.stroke, lineWidth: 1))
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let proposal {
                Text("Проверка нового события").font(.headline)
                Text(verbatim: proposal.title)
                Text(verbatim: proposal.start.formatted(date: .abbreviated, time: .shortened) + " — " + proposal.end.formatted(date: .abbreviated, time: .shortened))
                Text(verbatim: reader.writableChoices.first(where: { $0.id == proposal.calendarID })?.label ?? "Календарь недоступен")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Будет создано только новое событие без приглашений. Если календарь синхронизируется с Google или iCloud, оно появится и там средствами macOS.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Изменить") { self.proposal = nil }
                    Button("Создать одно событие") {
                        guard allowed, reader.applied(space: space) else { self.proposal = nil; return }
                        let created = reader.create(proposal)
                        if chatRequest != nil { chatReviewResolved = true }
                        self.proposal = nil; creating = false; createTitle = ""
                        selected.removeAll()
                        if created && chatRequest != nil {
                            main.chat.localReply("Подтверждённое событие календаря", "Создано одно новое событие в выбранном системном календаре. Локальный план не изменён.")
                        }
                    }.buttonStyle(.borderedProminent)
                }
            } else {
                Picker("Календарь для записи", selection: $createCalendar) {
                    Text("Выберите").tag("")
                    ForEach(reader.writableChoices) { item in Text(verbatim: item.label).tag(item.id) }
                }
                TextField("Название события", text: $createTitle)
                DatePicker("Начало", selection: $createStart)
                DatePicker("Окончание", selection: $createEnd)
                Button("Проверить событие…") {
                    let draft = CalendarCreateDraft(calendarID: createCalendar, title: createTitle, start: createStart, end: createEnd, now: Date())
                    if let draft, reader.writableChoices.contains(where: { $0.id == draft.calendarID }) { proposal = draft }
                    else { reader.notice("Укажите название, доступный календарь и будущий интервал от 5 минут до 12 часов.") }
                }.disabled(!allowed || !reader.applied(space: space) || createCalendar.isEmpty || createTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(9).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func importSelected() {
        guard allowed, reader.applied(space: space), reader.canRead else { reader.notice("Нет действующего подключения."); return }
        do {
            let report = try space.copyCalendarEvents(reader.page?.rows.filter { selected.contains($0.id) } ?? [])
            selected.removeAll()
            reader.notice("Добавлено: \(report.saved); повторы: \(report.duplicates); конфликты плана: \(report.conflicts); неподдерживаемые: \(report.unsupported). Исходный календарь не изменён.")
        } catch { reader.notice(Client.describe(error)) }
    }

    private func period(_ row: CalendarReadRow, calendar: Calendar) -> String {
        if row.allDay {
            let start = CalendarDisplayText.date(row.start, pattern: "d MMM", calendar: calendar)
            let last = calendar.date(byAdding: .day, value: -1, to: row.end) ?? row.start
            if last <= row.start { return "\(start) · весь день" }
            return "\(start) — \(CalendarDisplayText.date(last, pattern: "d MMM", calendar: calendar)) · весь день"
        }
        return CalendarDisplayText.date(row.start, pattern: "d MMM, HH:mm", calendar: calendar) + " — " + CalendarDisplayText.date(row.end, pattern: "d MMM, HH:mm", calendar: calendar)
    }
}

@MainActor @Observable
private final class CalendarReadModel {
    struct Choice: Identifiable {
        let id: String
        let label: String
        let writable: Bool
    }
    private var store: EKEventStore?
    private var active = true
    private(set) var connecting = false
    private(set) var connected = false
    private(set) var calendars: [Choice] = []
    private(set) var selection: Set<String> = []
    private(set) var page: CalendarReadPage?
    private(set) var fetched: Date?
    private(set) var message: String?
    var choicesOpen = false
    var writableChoices: [Choice] { calendars.filter { $0.writable && selection.contains($0.id) } }
    var canRead: Bool { active && connected && EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func activate() { active = true }
    func notice(_ value: String) { message = value }
    func applied(space: Workspace) -> Bool { space.calendarSelection.map { Set($0) == selection } ?? false }

    func connect(space: Workspace, prompt: Bool) {
        guard active && !connecting else { return }
        connecting = true; page = nil; calendars = []; connected = false; message = nil; fetched = nil
        let eventStore = store ?? EKEventStore(); store = eventStore
        Task { @MainActor in
            defer { connecting = false }
            do {
                let status = EKEventStore.authorizationStatus(for: .event)
                guard status != .denied && status != .restricted else { if active { denied() }; return }
                if status != .fullAccess {
                    guard prompt else { if active { denied() }; return }
                    let allowed = try await eventStore.requestFullAccessToEvents()
                    guard active else { return }
                    guard allowed else { denied(); return }
                }
                guard active, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { if active { denied() }; return }
                calendars = eventStore.calendars(for: .event).map { calendar in
                    Choice(id: calendar.calendarIdentifier, label: calendar.title + " · " + (calendar.source?.title ?? "Локальный источник"),
                           writable: calendar.allowsContentModifications)
                }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
                let stored = space.calendarSelection
                selection = Set(stored ?? []).intersection(calendars.map(\.id))
                connected = true; choicesOpen = selection.isEmpty
                if stored == nil && prompt { try space.setCalendarSelection([]) }
                if calendars.isEmpty { message = "На этом Mac нет доступных календарей. Добавьте аккаунт в системном приложении «Календарь»." }
                else if !selection.isEmpty { load() }
                else { message = "Выберите один или несколько календарей и сохраните выбор." }
                if let stored, Set(stored) != selection { message = "Некоторые сохранённые календари недоступны. Проверьте и сохраните новый выбор."; choicesOpen = true }
            } catch { if active { message = Client.describe(error) } }
        }
    }

    func toggle(_ id: String, enabled: Bool) {
        guard calendars.contains(where: { $0.id == id }) else { return }
        if enabled { selection.insert(id) } else { selection.remove(id) }
        page = nil; fetched = nil; message = nil
    }
    func chooseAll() { selection = Set(calendars.map(\.id)); page = nil; fetched = nil; message = nil }
    func clearChoice() { selection = []; page = nil; fetched = nil; message = nil }
    func applySelection(space: Workspace) throws {
        guard canRead else { denied(); return }
        try space.setCalendarSelection(Array(selection)); choicesOpen = false; load()
    }

    private func load() {
        page = nil; message = nil; fetched = nil
        guard canRead, let store else { denied(); return }
        guard !selection.isEmpty, let window = CalendarReadWindow(now: Date()) else { message = "Ни один календарь не выбран."; return }
        let chosen = store.calendars(for: .event).filter { selection.contains($0.calendarIdentifier) }
        guard !chosen.isEmpty else { message = "Выбранные календари недоступны."; return }
        let keys = Set(chosen.map(\.calendarIdentifier))
        let labels = Dictionary(calendars.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: chosen)
        let rows: [CalendarReadRow] = store.events(matching: predicate).compactMap { event in
            guard let calendarID = event.calendar?.calendarIdentifier, keys.contains(calendarID), event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
            // External ID is more resilient to a device-side sync refresh. A
            // recurring occurrence is distinct from its series and siblings.
            let external = event.calendarItemExternalIdentifier ?? ""
            let base = external.isEmpty ? event.calendarItemIdentifier : external
            let occurrence = event.occurrenceDate.map { String($0.timeIntervalSinceReferenceDate.bitPattern) }
                ?? (event.hasRecurrenceRules ? String(start.timeIntervalSinceReferenceDate.bitPattern) : "single")
            let fingerprint = base.isEmpty ? nil : SHA256.hash(data: Data((calendarID + "\u{0}" + base + "\u{0}" + occurrence).utf8))
                .map { String(format: "%02x", $0) }.joined()
            return .init(title: event.title, start: start, end: end, allDay: event.isAllDay,
                         calendarLabel: labels[calendarID], fingerprint: fingerprint)
        }
        page = CalendarReadPage.preview(rows, in: window); fetched = Date()
    }

    @discardableResult
    func create(_ draft: CalendarCreateDraft) -> Bool {
        guard canRead, let store, selection.contains(draft.calendarID),
              let calendar = store.calendar(withIdentifier: draft.calendarID), calendar.allowsContentModifications,
              CalendarCreateDraft(calendarID: draft.calendarID, title: draft.title, start: draft.start, end: draft.end, now: Date()) == draft else {
            message = "Событие больше нельзя создать с этими параметрами. Проверьте календарь и время."; return false
        }
        let predicate = store.predicateForEvents(withStart: draft.start, end: draft.end, calendars: [calendar])
        guard !store.events(matching: predicate).contains(where: {
            $0.status != .canceled && $0.title == draft.title && $0.startDate == draft.start && $0.endDate == draft.end
        }) else { message = "Такое событие уже есть в этом календаре. Повтор не создан."; return false }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar; event.title = draft.title; event.startDate = draft.start; event.endDate = draft.end
        do {
            try store.save(event, span: .thisEvent, commit: true)
            load(); message = "Одно новое событие создано в системном календаре."
            return true
        } catch {
            message = "Запись не подтверждена. Обновите список перед любой повторной попыткой."
            return false
        }
    }

    private func denied() {
        disconnect(); message = "Разрешение macOS не предоставлено. Системные настройки → Конфиденциальность и безопасность → Календари; затем нажмите «Подключить»."
    }
    func disconnect() {
        store = nil; calendars = []; selection = []; page = nil; message = nil; connected = false; fetched = nil
    }
    func close() { active = false; disconnect() }
}
