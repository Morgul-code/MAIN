import SwiftUI
import MainCore
import MainDomain

struct IntegrationView: View {
    let main: Client
    let space: Workspace
    @Bindable var hub: Integrations
    @State private var todoistOpen = false
    @State private var calendarReadOpen = false
    @State private var gmailOpen = false
    @State private var githubOpen = false
    @State private var publicSearchOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DashboardTitle(title: "Сервисы", subtitle: "Открывайте нужный сервис. Доступ и действия подтверждаются отдельно.", icon: "link")
                DashboardSection("Доступные подключения")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 10, alignment: .top)], spacing: 10) {
                service("Todoist", subtitle: "Сегодня и просроченные. Импорт и создание задач по вашей команде.", icon: "checklist", scope: "Задачи", action: "Открыть Todoist") { todoistOpen = true }
                service("Календарь", subtitle: "Календари macOS, включая синхронизированные Google. События после проверки.", icon: "calendar.badge.clock", scope: space.calendarSelection == nil ? "Выбрать календари" : "Выбор сохранён", action: space.calendarSelection == nil ? "Подключить" : "Открыть календарь") { calendarReadOpen = true }
                service("Gmail", subtitle: "Входящие и черновики с отдельным доступом. Без отправки писем и передачи текста модели.", icon: "envelope", scope: "Письма и черновики", action: "Открыть Gmail") { gmailOpen = true }
                service("Веб-поиск", subtitle: "Публичные источники через Tavily. Без платного переключения; выбор источников вручную.", icon: "magnifyingglass", scope: "Бесплатный · с лимитом", action: "Открыть поиск") { publicSearchOpen = true }
                service("GitHub", subtitle: "Задачи и PR публичных репозиториев. Без токена и изменений GitHub.", icon: "chevron.left.forwardslash.chevron.right", scope: "Только публичные", action: "Открыть GitHub") { githubOpen = true }
                }
                DashboardSection("Инструменты разработчика")
                DisclosureGroup("Диагностика · только симуляторы Calendar и Gmail") {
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
                }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel))
            }.workspacePage(maxWidth: 960)
        }.sheet(isPresented: $todoistOpen) { TodoistView(main: main, space: space) }
            .sheet(isPresented: $calendarReadOpen) { CalendarReadView(main: main, space: space) }
            .sheet(isPresented: $gmailOpen) { GmailView(main: main) }
            .sheet(isPresented: $publicSearchOpen) {
                PublicWebSearchView(controller: PublicWebSearchController(main: main, space: space))
            }
            .sheet(isPresented: $githubOpen) {
                VStack(alignment: .leading) {
                    HStack {
                        Spacer()
                        Button("Готово") { githubOpen = false }.keyboardShortcut(.cancelAction)
                    }.padding()
                    GitHubObservationView(space: space, confidential: main.confidential || main.inLab)
                }.frame(width: 780, height: 660).background(Theme.background)
            }
            .onDisappear { hub.cancel() }
    }

    private func service(_ title: String, subtitle: String, icon: String, scope: String, action: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            DashboardCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: icon).font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                            .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        Text(title).font(.headline)
                        Spacer(minLength: 0)
                    }
                    Text(scope).font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                    Text(subtitle).font(.callout).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HStack {
                        Text(action).font(.callout.weight(.semibold))
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                    }.foregroundStyle(Theme.accent)
                }.frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            }.contentShape(Rectangle())
        }.buttonStyle(WorkspaceRowButtonStyle())
            .accessibilityLabel(action).accessibilityHint(scope + ". " + subtitle)
            .disabled(main.inLab || main.confidential)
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
            title("Calendar · симулятор", "calendar", hub.calendarHealth)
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
