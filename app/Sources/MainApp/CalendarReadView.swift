import SwiftUI
import Observation
@preconcurrency import EventKit
import MainCore

/// EventKit uses the calendars already configured in macOS Calendar. Nothing
/// is copied to MAIN memory, the server, or the model. The only event operation
/// is events(matching:), scoped to one explicitly picked calendar and 8 days.
@MainActor
struct CalendarReadView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var reader = CalendarReadModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Календарь macOS").font(.title2.bold())
                    Text("Реальные события · только просмотр").foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            Text("Можно открыть и Google Calendar, если он уже добавлен в приложение «Календарь» на этом Mac. Прямого подключения к Google здесь нет.")
                .font(.callout)
            Text("macOS требует полный доступ к календарям для чтения. MAIN не создает, не меняет и не удаляет события. Данные не сохраняются в памяти MAIN и не передаются модели.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(reader.connected ? "Обновить список календарей" : "Подключить календарь") {
                    reader.beginConnection()
                }.buttonStyle(.borderedProminent).disabled(reader.connecting)
                if reader.connecting { ProgressView().controlSize(.small) }
                Spacer()
            }
            if reader.connected {
                HStack {
                    Picker("Календарь", selection: Binding(get: { reader.selection }, set: { reader.select($0) })) {
                        Text("Выберите календарь").tag(String?.none)
                        ForEach(reader.calendars) { item in
                            Text(verbatim: item.label).tag(Optional(item.id))
                        }
                    }
                    Button("Показать события") { reader.load() }
                        .disabled(reader.selection == nil)
                }
                Text("Сегодня и следующие 7 дней · местное время Mac")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = reader.message { Text(verbatim: message).font(.callout).foregroundStyle(.secondary) }
            if let page = reader.page {
                if page.rows.isEmpty {
                    Spacer()
                    Text("Нет событий за этот период.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(page.rows) { row in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: row.title).fontWeight(.medium)
                                    Text(verbatim: period(row)).foregroundStyle(.secondary).font(.callout)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Divider()
                            }
                            if page.additional > 0 {
                                Text("Показаны первые 200 событий. Ещё \(page.additional) не отображаются.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else { Spacer() }
        }
        .padding(22).frame(minWidth: 620, idealWidth: 720, minHeight: 470, idealHeight: 580)
        .onDisappear { reader.close() }
    }

    private func period(_ row: CalendarReadRow) -> String {
        if row.allDay {
            let start = row.start.formatted(date: .abbreviated, time: .omitted)
            // All-day EventKit end dates are exclusive (the following midnight).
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
    }
    private var store: EKEventStore?
    private var active = true
    private(set) var connecting = false
    private(set) var connected = false
    private(set) var calendars: [Choice] = []
    private(set) var selection: String?
    private(set) var page: CalendarReadPage?
    private(set) var message: String?

    func beginConnection() {
        guard active && !connecting else { return }
        connecting = true
        page = nil; selection = nil; calendars = []; connected = false; message = nil
        let eventStore = store ?? EKEventStore()
        store = eventStore
        Task { @MainActor in
            defer { connecting = false }
            do {
                // Permission is requested only after this explicit UI action.
                let status = EKEventStore.authorizationStatus(for: .event)
                guard status != .denied && status != .restricted else {
                    if active { denied() }
                    return
                }
                if status != .fullAccess {
                    let allowed = try await eventStore.requestFullAccessToEvents()
                    guard active else { return }
                    guard allowed else { denied(); return }
                }
                guard active, EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                    if active { denied() }
                    return
                }
                calendars = eventStore.calendars(for: .event).map { calendar in
                    Choice(id: calendar.calendarIdentifier, label: calendar.title + " · " + calendar.source.title)
                }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
                connected = true
                if calendars.isEmpty { message = "На этом Mac нет доступных календарей." }
            } catch {
                if active { denied() }
            }
        }
    }

    func select(_ id: String?) {
        selection = id.flatMap { value in calendars.contains { $0.id == value } ? value : nil }
        page = nil; message = nil
    }

    func load() {
        guard active, connected, let store, let selection else { return }
        page = nil; message = nil
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { denied(); return }
        guard let calendar = store.calendar(withIdentifier: selection),
              let window = CalendarReadWindow(now: Date()) else {
            message = "Календарь недоступен. Обновите список календарей и выберите нужный снова."
            return
        }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: [calendar])
        let rows: [CalendarReadRow] = store.events(matching: predicate).compactMap { event in
            guard event.calendar.calendarIdentifier == selection,
                  event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
            return .init(title: event.title, start: start, end: end, allDay: event.isAllDay)
        }
        page = CalendarReadPage.preview(rows, in: window)
    }

    private func denied() {
        connected = false; calendars = []; selection = nil; page = nil; store = nil
        message = "Доступ к календарям не предоставлен. Его можно изменить в Системных настройках → Конфиденциальность и безопасность → Календари."
    }

    func close() {
        active = false; store = nil; calendars = []; selection = nil; page = nil; message = nil; connected = false
    }
}
