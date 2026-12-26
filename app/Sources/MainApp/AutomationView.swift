import SwiftUI
import MainCore
import MainDomain

/// Attach once to the app's primary Content. A suspended/closed app has no
/// heartbeat; on a wake the Workspace catches up only the current day's slot.
@MainActor struct AutomationHeartbeat: ViewModifier {
    let main: Client

    func body(content: Self.Content) -> some View {
        content.task(priority: .utility) {
            while !Task.isCancelled {
                if !main.inLab, !main.confidential, main.mode != .demo, !main.locked,
                   let space = main.workspace, !space.networked {
                    // A storage error is exposed on the Automation screen.
                    // It must never be treated as a completed run.
                    _ = try? space.runDueAutomations(confidential: main.confidential)
                }
                do { try await Task.sleep(for: .seconds(30)) }
                catch { break }
            }
        }
    }
}

@MainActor struct AutomationView: View {
    let main: Client
    let space: Workspace
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    private var privacyHidden: Bool {
        main.workspace !== space || main.inLab || main.confidential || main.mode == .demo || space.networked
    }
    private var blocked: Bool { privacyHidden || main.locked }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                DashboardTitle(title: "Автоматизации", subtitle: "MAIN сам проверяет данные по выбранному расписанию.", icon: "clock.arrow.circlepath")
                Spacer()
                if !embedded {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть")
                }
            }
            Text("По умолчанию всё выключено. Проверки работают только пока MAIN запущен. После сна или перезапуска выполняется только пропущенный слот сегодняшнего дня; старые дни не повторяются. Время МСК.")
                .font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Требуются разрешения «Задачи» и «Память». Только чтение доступных локальных записей; без моделей, внешних API, автоматических изменений и уведомлений macOS.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.accent) }
            if space.automationIssue != nil {
                Text("Не удалось сохранить результат проверки. Слот не подтверждён; откройте приложение после проверки локального хранилища.")
                    .foregroundStyle(Theme.warning).font(.callout)
            }
            if blocked {
                Text("Автоматизации временно недоступны в текущем режиме или во время другой операции.")
                    .font(.callout).foregroundStyle(Theme.warning)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let enabled = space.automationRules.filter { $0.settings.enabled }.count
                    Text("Включено: \(enabled) из \(space.automationRules.count)")
                        .font(.headline).foregroundStyle(Theme.accent)
                    if !privacyHidden { ForEach(space.automationRules) { rule in
                        AutomationRuleCard(rule: rule, grants: space.grants, confidential: privacyHidden,
                                           blocked: blocked) { settings in
                            guard !blocked else { return }
                            do {
                                try space.configureAutomation(rule.kind, settings: settings)
                                message = settings.enabled ? "Расписание сохранено. Первый новый слот — после включения." : "Расписание сохранено. Проверка выключена."
                            } catch { message = Client.describe(error) }
                        }
                    } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(embedded ? 16 : 24)
        .frame(minWidth: embedded ? 0 : 620, idealWidth: 760, maxWidth: .infinity,
               minHeight: embedded ? 0 : 520, idealHeight: 700, maxHeight: .infinity)
        .onDisappear { message = nil }
    }
}

@MainActor private struct AutomationRuleCard: View {
    let rule: LocalAutomationRule
    let grants: Grants
    let confidential: Bool
    let blocked: Bool
    let save: (LocalAutomationSettings) -> Void
    @State private var draft: LocalAutomationSettings

    init(rule: LocalAutomationRule, grants: Grants, confidential: Bool, blocked: Bool,
         save: @escaping (LocalAutomationSettings) -> Void) {
        self.rule = rule; self.grants = grants; self.confidential = confidential
        self.blocked = blocked; self.save = save
        _draft = State(initialValue: rule.settings)
    }

    private var hour: Binding<Int> {
        .init(get: { draft.minute / 60 }, set: { draft.minute = $0 * 60 + draft.minute % 60 })
    }
    private var minute: Binding<Int> {
        .init(get: { draft.minute % 60 }, set: { draft.minute = draft.minute / 60 * 60 + $0 })
    }
    private let weekdayOrder = [2,3,4,5,6,7,1]
    private let weekdayLabels = [1:"Вс", 2:"Пн", 3:"Вт", 4:"Ср", 5:"Чт", 6:"Пт", 7:"Сб"]

    private var scheduleControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Включить по расписанию", isOn: $draft.enabled)
            Picker("Период", selection: $draft.cadence) {
                ForEach(LocalAutomationCadence.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if draft.cadence == .weekly {
                Picker("День недели", selection: $draft.weekday) {
                    ForEach(weekdayOrder, id: \.self) { day in Text(weekdayLabels[day] ?? "").tag(day) }
                }
            }
            HStack {
                Picker("Часы", selection: hour) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }
                Picker("Минуты", selection: minute) {
                    ForEach(0..<60, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }
                Text("МСК").foregroundStyle(Theme.secondary)
            }
            .pickerStyle(.menu)
            HStack {
                if draft != rule.settings { Text("Есть несохранённые изменения").font(.caption).foregroundStyle(Theme.warning) }
                Spacer()
                Button("Сохранить расписание") { save(draft) }
                    .buttonStyle(.borderedProminent).disabled(draft == rule.settings || blocked)
            }
        }.disabled(blocked)
    }

    var body: some View {
        DashboardCard {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(rule.kind.title).font(.headline)
                    Text(rule.kind.detail).font(.callout).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                DashboardTag(title: rule.settings.enabled ? "Включено" : "Выключено")
            }
            scheduleControls
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let slot = rule.next(now: context.date) {
                    Text((slot <= context.date ? "Ожидает проверки с " : "Следующий слот: ") + Intent.dateText(slot))
                        .font(.caption).foregroundStyle(Theme.secondary)
                } else {
                    Text(rule.settings.enabled ? "Следующего слота нет в ближайшую неделю." : "Автоматический запуск выключен.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            Divider()
            if let last = rule.last {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Последняя проверка · " + last.result.status.rawValue).font(.headline)
                    Text("Слот: " + Intent.dateText(last.slot) + " · Выполнено: " + Intent.dateText(last.performed))
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text(verbatim: last.result.visibleText(grants: grants, confidential: confidential))
                        .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Ещё не запускалась.").font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .onChange(of: rule.settings) { _, value in draft = value }
    }
}
