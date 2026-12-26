import SwiftUI
import MainCore
import MainDomain

struct IntegrationView: View {
    let main: Client
    let space: Workspace
    @Bindable var hub: Integrations
    @State private var todoistOpen = false
    @State private var calendarReadOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Сервисы").font(.title2.bold())
                Button { todoistOpen = true } label: { Label("Todoist · реальные задачи…", systemImage: "checklist") }
                    .buttonStyle(.borderedProminent).disabled(main.inLab || main.confidential)
                Button { calendarReadOpen = true } label: { Label("Календарь Mac · реальные события…", systemImage: "calendar.badge.clock") }
                    .buttonStyle(.bordered).disabled(main.inLab || main.confidential)
                Text("Todoist и события из выбранного календаря Mac доступны на чтение. Calendar и Gmail ниже — симуляторы. Их тестовые разрешения действуют до выхода из MAIN.")
                    .foregroundStyle(Theme.secondary)
                if let preview = hub.pending {
                    review(preview)
                } else {
                    calendar
                    mail
                }
                if let latest = hub.audit.first {
                    Text(latest.result.rawValue).foregroundStyle(latest.result == .simulated ? Theme.accent : Theme.warning)
                    DisclosureGroup("Журнал симулятора · \(hub.audit.count)") {
                        ForEach(hub.audit) { entry in
                            HStack {
                                Text(entry.at, style: .time)
                                Text(String(entry.operation.uuidString.prefix(8))).monospaced()
                                Text(entry.result.rawValue)
                                Spacer()
                            }.font(.caption).padding(.top, 4)
                        }
                    }
                }
            }.padding(.horizontal, 24).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        }.sheet(isPresented: $todoistOpen) { TodoistView(main: main, space: space) }
            .sheet(isPresented: $calendarReadOpen) { CalendarReadView() }
            .onDisappear { hub.cancel() }
    }

    private func option(_ scope: Capability) -> some View {
        Toggle(scope.rawValue, isOn: Binding(get: { hub.scopes.contains(scope) }, set: {
            hub.allow(scope, $0)
            main.panel.message = nil
        }))
    }

    private func title(_ text: String, _ symbol: String, _ health: ConnectorHealth) -> some View {
        HStack {
            Label(text, systemImage: symbol).font(.headline)
            Spacer()
            Text(health.rawValue).font(.callout).foregroundStyle(health == .fixture ? Theme.accent : Theme.secondary)
        }
    }

    private var calendar: some View {
        VStack(alignment: .leading, spacing: 9) {
            title("Calendar", "calendar", hub.calendarHealth)
            HStack {
                option(.calendar)
                Button("Показать событие") { run { try hub.readCalendar() } }.disabled(hub.calendarHealth != .fixture)
            }
            if let event = hub.event {
                HStack {
                    Text(verbatim: event.title)
                    Text("\(Intent.dateText(event.start)) · \(event.minutes) мин").foregroundStyle(Theme.secondary)
                    Spacer()
                    if space.record(event.id) != nil { Text(space.isQueued(event.id) ? "В очереди" : "Уже в плане") }
                    else { Button("Добавить в план…") { run { try hub.proposeEvent(in: space) } } }
                }
            }
        }.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var mail: some View {
        VStack(alignment: .leading, spacing: 9) {
            title("Gmail", "envelope", hub.mailHealth)
            HStack(spacing: 16) {
                option(.mail)
                option(.draft).disabled(!hub.scopes.contains(.mail))
                option(.send).disabled(!hub.scopes.contains(.draft))
            }
            HStack {
                Button("Показать письмо") { run { try hub.readMail() } }.disabled(hub.mailHealth != .fixture)
                if hub.uncertain != nil {
                    Button("Проверить статус") {
                        Task {
                            do { main.panel.message = try await hub.reconcile().rawValue }
                            catch { main.panel.message = Client.describe(error) }
                        }
                    }.disabled(hub.mailHealth != .fixture)
                } else if hub.message != nil && hub.draft == nil {
                    Button("Создать черновик") { run { try hub.prepare() } }.disabled(!hub.scopes.contains(.draft))
                }
            }
            if let message = hub.message {
                Text(verbatim: message.subject + " · " + message.sender).fontWeight(.medium)
                Text(verbatim: message.excerpt).foregroundStyle(Theme.secondary)
            }
            if hub.draft != nil && hub.uncertain == nil {
                TextField("Ответ", text: Binding(get: { hub.draft ?? "" }, set: { hub.edit($0) }), axis: .vertical)
                    .lineLimit(2...5)
                Button("Проверить ответ…") { run { try hub.review() } }
                    .disabled(!hub.scopes.contains(.send) || !space.connected)
            }
        }.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func review(_ preview: MailPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Пробная отправка · Gmail").font(.headline)
            Text(verbatim: "Кому · " + preview.source.sender)
            Text(verbatim: "Тема · " + preview.source.subject)
            Text(verbatim: preview.body).textSelection(.enabled)
            Text("Подтверждение действует 60 секунд. Письмо останется в симуляторе.").foregroundStyle(Theme.secondary)
            HStack {
                Button("Отмена") { hub.cancel() }
                Button("Подтвердить имитацию") {
                    Task {
                        await space.sync()
                        main.chat.invalidatePersonalContext()
                        do {
                            main.panel.message = try await hub.confirm(preview, online: space.connected && !main.confidential).rawValue
                        } catch { main.panel.message = Client.describe(error) }
                    }
                }.disabled(!space.connected)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); main.panel.message = nil } catch { main.panel.message = Client.describe(error) }
    }
}
