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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Календарь macOS").font(.title2.bold())
                    Text("Реальные события · \(reader.connected ? "подключён" : "не подключён")").foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            Text("Календари iCloud, Google и других аккаунтов, уже подключённых к приложению «Календарь» на Mac. Это не прямой Google OAuth.")
                .font(.callout)
            Text("Для чтения macOS требует полный доступ. MAIN запоминает выбор календарей в этом профиле. События не отправляются моделям автоматически; запись в календарь — только после отдельного подтверждения.")
                .font(.caption).foregroundStyle(.secondary)
            if let chatRequest, !chatReviewResolved {
                Text(verbatim: "Черновик из чата: " + chatRequest.title + " · " + chatRequest.start.formatted(date: .abbreviated, time: .shortened) + " (" + chatRequest.timeZone + "). Выберите календарь. Ничего ещё не записано.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button(reader.connected ? "Обновить" : "Подключить") {
                    selected.removeAll()
                    if allowed { reader.connect(space: space, prompt: true) }
                }.buttonStyle(.borderedProminent).disabled(reader.connecting || !allowed)
                if space.calendarSelection != nil {
                    Button("Отключить MAIN") {
                        selected.removeAll(); proposal = nil; creating = chatRequest != nil && !chatReviewResolved
                        do { try space.setCalendarSelection(nil); reader.disconnect() }
                        catch { reader.notice(Client.describe(error)) }
                    }.disabled(reader.connecting || space.busy)
                }
                if reader.connecting { ProgressView().controlSize(.small) }
                Spacer()
                if let fetched = reader.fetched { Text(fetched, style: .time).font(.caption).foregroundStyle(.secondary) }
            }
            if reader.connected {
                DisclosureGroup("Календари · \(reader.selection.count) выбрано", isExpanded: $reader.choicesOpen) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(reader.calendars) { item in
                                Toggle(isOn: Binding(get: { reader.selection.contains(item.id) }, set: { enabled in
                                    reader.toggle(item.id, enabled: enabled); selected.removeAll(); creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = ""
                                })) {
                                    Text(verbatim: item.label + (item.writable ? "" : " · только чтение"))
                                }.toggleStyle(.checkbox)
                            }
                        }
                    }.frame(maxHeight: 105)
                    HStack {
                        Button("Выбрать все") { reader.chooseAll(); selected.removeAll(); creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = "" }
                        Button("Снять выбор") { reader.clearChoice(); selected.removeAll(); creating = chatRequest != nil && !chatReviewResolved; proposal = nil; createCalendar = "" }
                        Spacer()
                        Button("Сохранить выбор и показать") {
                            guard allowed else { return }
                            do { try reader.applySelection(space: space); selected.removeAll() }
                            catch { reader.notice(Client.describe(error)) }
                        }.disabled(!allowed || space.busy || reader.selection.count > 256)
                    }
                }
                Text("Сегодня и следующие 7 дней · \(TimeZone.current.identifier). План MAIN использует \(Schedule.calendar.timeZone.identifier).")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(creating ? "Скрыть форму" : "Новое событие…") {
                        creating.toggle(); proposal = nil
                        createCalendar = reader.writableChoices.first?.id ?? ""
                        createTitle = ""
                        createStart = Date(timeIntervalSince1970: floor(Date().addingTimeInterval(3600).timeIntervalSince1970 / 60) * 60)
                        createEnd = createStart.addingTimeInterval(3600)
                    }.disabled(!allowed || reader.writableChoices.isEmpty || !reader.applied(space: space))
                    Spacer()
                    if let page = reader.page { Text("События: \(page.rows.count + page.additional)").font(.caption) }
                }
                if creating { createForm }
            }
            if let message = reader.message { Text(verbatim: message).font(.callout).foregroundStyle(.secondary) }
            if let page = reader.page {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(page.rows) { row in
                            eventRow(row)
                            Divider()
                        }
                        if page.rows.isEmpty { Text("Нет событий за этот период.").foregroundStyle(.secondary) }
                        if page.additional > 0 {
                            Text("Первые 200 событий. Ещё \(page.additional) не отображаются.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Text("Копии независимы от исходного календаря; при изменениях не обновляются. Длинные, начавшиеся и целодневные события — только просмотр.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("В план (\(selected.count))…") { confirmingImport = true }
                        .buttonStyle(.borderedProminent).disabled(!allowed || selected.isEmpty || space.networked || space.busy || !reader.applied(space: space))
                }
            } else { Spacer() }
        }
        .padding(22).frame(minWidth: 620, idealWidth: 760, minHeight: 490, idealHeight: 680)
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

    private func eventRow(_ row: CalendarReadRow) -> some View {
        let duplicate = row.copySource.map { source in space.records.contains { $0.current?.source == source } } ?? false
        let eligible = row.copyMinutes(now: Date()) != nil && !duplicate
        return Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { enabled in
            if enabled { selected.insert(row.id) } else { selected.remove(row.id) }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.title).fontWeight(.medium)
                Text(verbatim: period(row)).foregroundStyle(.secondary).font(.callout)
                Text(verbatim: (row.calendarLabel ?? "Календарь") + (duplicate ? " · уже в плане" : eligible ? "" : " · только просмотр"))
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.checkbox).disabled(!eligible || !allowed)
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

    private func period(_ row: CalendarReadRow) -> String {
        if row.allDay {
            let start = row.start.formatted(date: .abbreviated, time: .omitted)
            let last = Calendar.current.date(byAdding: .day, value: -1, to: row.end) ?? row.start
            if last <= row.start { return "\(start) · весь день" }
            return "\(start) — \(last.formatted(date: .abbreviated, time: .omitted)) · весь день"
        }
        return row.start.formatted(date: .abbreviated, time: .shortened) + " — " + row.end.formatted(date: .abbreviated, time: .shortened)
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
