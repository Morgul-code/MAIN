import Foundation
import MainCore
import SwiftUI

/// The daily and monthly limits control application dispatch, not provider
/// account limits. Embedded by Settings; parent must disable on a locked or
/// confidential session. All changes are explicit and encrypted locally.
@MainActor struct ModelBudgetSettingsView: View {
    @Bindable var workspace: Workspace
    @State private var contour: IntelligenceContour = .personal
    @State private var enabled = true
    @State private var values = ["50", "500000", "0", "1000", "10000000", "0"]
    @State private var expected: ModelBudgetPolicy?
    @State private var loadedContour: IntelligenceContour?
    @State private var loadedProfile: UUID?
    @State private var notice: String?
    @State private var editorOpen = false
    @State private var moduleOpen = false
    @State private var diagnosticsOpen = false
    @State private var monetaryOpen = false

    private var draft: ModelBudgetPolicy? {
        let numbers = values.compactMap { text -> Int64? in
            guard !text.isEmpty, text.utf8.count <= 19,
                  text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int64(text) else { return nil }
            return value
        }
        guard numbers.count == 6 else { return nil }
        return .init(cloudEnabled: enabled,
            limits: .init(daily: .init(requests: numbers[0], tokens: numbers[1], costMicros: numbers[2]),
                          monthly: .init(requests: numbers[3], tokens: numbers[4], costMicros: numbers[5])))
    }

    private var ready: Bool {
        loadedContour == contour && loadedProfile == workspace.navigationIdentity &&
            expected == workspace.modelBudgetState.policy(contour)
    }

    private func load() {
        let policy = workspace.modelBudgetState.policy(contour)
        expected = policy
        loadedContour = contour; loadedProfile = workspace.navigationIdentity
        enabled = policy.cloudEnabled
        let day = policy.limits.daily, month = policy.limits.monthly
        values = [day.requests, day.tokens, day.costMicros, month.requests, month.tokens, month.costMicros]
            .map { $0.map(String.init) ?? "" }
        notice = nil
    }

    private func save() {
        guard let draft, ready else {
            notice = "Настройки изменились или введены некорректно. Верни действующие значения перед сохранением."
            return
        }
        do {
            try workspace.setModelBudgetPolicy(draft, contour: contour)
            load()
            notice = "Бюджет сохранён. История расхода не сброшена."
        } catch { notice = "Не удалось сохранить. Действуют прежние настройки." }
    }

    private func applyPreset(_ preset: ModelBudgetPreset) {
        guard ready, let expected else { return }
        let suggested = preset.draft(from: expected, contour: contour).limits
        // Only populate these four fields in the unsaved form. Preserve the
        // owner's enabled toggle and any monetary fields being edited.
        values[0] = suggested.daily.requests.map(String.init) ?? ""
        values[1] = suggested.daily.tokens.map(String.init) ?? ""
        values[3] = suggested.monthly.requests.map(String.init) ?? ""
        values[4] = suggested.monthly.tokens.map(String.init) ?? ""
        notice = "Шаблон подставлен. Применится после сохранения."
    }

    private func statusLabel(_ status: ModelBudgetDashboardStatus) -> (String, String, Color) {
        switch status {
        case .open: ("Бюджет открыт", "checkmark.circle.fill", Theme.accent)
        case .disabled: ("Облачные запросы отключены", "pause.circle", Theme.secondary)
        case .exhausted: ("Лимит контура исчерпан", "exclamationmark.circle.fill", Theme.warning)
        case .billingBlocked: ("Неожиданная стоимость · блокировка", "exclamationmark.shield.fill", Theme.warning)
        case .unavailable: ("Проверь журнал или часы", "exclamationmark.triangle.fill", Theme.warning)
        }
    }

    private func rows(_ caption: String, start: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(caption).font(.subheadline.bold()).foregroundStyle(Theme.secondary)
            HStack {
                VStack(alignment: .leading) {
                    Text("Запросы").font(.caption)
                    TextField("0", text: $values[start]).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading) {
                    Text("Токены").font(.caption)
                    TextField("0", text: $values[start+1]).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func presetLabel(_ preset: ModelBudgetPreset) -> String {
        switch preset {
        case .light: "Экономный"
        case .balanced: "Обычный"
        case .intensive: "Интенсивный"
        }
    }

    var body: some View {
        let dashboard = ModelBudgetDashboard.make(state: workspace.modelBudgetState, contour: contour)
        let status = statusLabel(dashboard.status)
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Бюджет OpenRouter").font(.title2.bold())
                    Text("Действующие лимиты MAIN · UTC").font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Text("FREE · $0")
                    .font(.caption.bold().monospaced()).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.control.opacity(0.35), in: Capsule())
            }
            Picker("Контур", selection: $contour) {
                Text("Личный помощник").tag(IntelligenceContour.personal)
                Text("Инженерный агент").tag(IntelligenceContour.engineering)
            }.pickerStyle(.segmented)
            Label(status.0, systemImage: status.1).font(.subheadline.bold()).foregroundStyle(status.2)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                ModelBudgetPeriodCard(title: "Сегодня", caption: "Суточный лимит", period: dashboard.today)
                ModelBudgetPeriodCard(title: "Этот месяц", caption: "Месячный лимит", period: dashboard.month)
            }
            Text("Сейчас по контуру: \(ModelBudgetFormat.count(dashboard.effectiveRemainingRequests)) запросов, \(ModelBudgetFormat.count(dashboard.effectiveRemainingTokens)) токенов. Учитывается меньшее из суточного и месячного остатка.")
                .font(.subheadline.weight(.semibold))
            if dashboard.today.totals.pendingRequests > 0 || dashboard.today.totals.unknownTokenRequests > 0 {
                Text("Сегодня: открытых резервов — \(dashboard.today.totals.pendingRequests), запросов без точных токенов — \(dashboard.today.totals.unknownTokenRequests)")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if !editorOpen, draft != expected {
                Label("Есть несохранённые изменения бюджета", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            Text("Остаток по лимиту приложения, не остаток внешней квоты OpenRouter; модуль может ограничить его дополнительно. Токены учитывают резервы. FREE · $0 — правило разрешённой цены, а не отчёт о фактическом счёте.")
                .font(.caption).foregroundStyle(Theme.secondary)

            DisclosureGroup("Изменить бюджет контура", isExpanded: $editorOpen) {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle("Разрешить бесплатное облако", isOn: $enabled)
                    HStack(spacing: 6) {
                        ForEach(ModelBudgetPreset.allCases, id: \.self) { preset in
                            Button(presetLabel(preset)) { applyPreset(preset) }.buttonStyle(.bordered)
                        }
                    }.disabled(!ready)
                    Text("Шаблоны — примеры внутренних лимитов MAIN, не тарифы OpenRouter. Они не включают облако автоматически и не сбрасывают расход.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    rows("В сутки", start: 0)
                    rows("В месяц", start: 3)
                    DisclosureGroup("Денежные потолки · для будущих настроек", isExpanded: $monetaryOpen) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("В сутки · микро-USD").font(.caption)
                                TextField("0", text: $values[2]).textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading) {
                                Text("В месяц · микро-USD").font(.caption)
                                TextField("0", text: $values[5]).textFieldStyle(.roundedBorder)
                            }
                        }
                        Text("1 000 000 микро-USD = $1. Платные запросы всё равно запрещены, даже если здесь указан ненулевой потолок.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                    HStack {
                        Button("Сохранить") { save() }.buttonStyle(.borderedProminent)
                            .disabled(!ready || draft == nil || draft == expected)
                        Button("Вернуть действующие") { load() }.buttonStyle(.bordered)
                        Spacer()
                        if draft != expected { Text("Не сохранено").font(.caption).foregroundStyle(Theme.warning) }
                    }
                    if !ready { Text("Действующий бюджет изменился. Верни текущие значения, прежде чем сохранять.")
                        .font(.caption).foregroundStyle(Theme.warning) }
                    if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                }.padding(.top, 9)
            }.padding(11).background(Theme.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))

            DisclosureGroup("Лимиты по модулям · дополнительно", isExpanded: $moduleOpen) {
                ModelModuleBudgetSettingsView(workspace: workspace, contour: contour).padding(.top, 8)
            }.padding(11).background(Theme.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))

            DisclosureGroup("Фактические данные и резервы", isExpanded: $diagnosticsOpen) {
                VStack(alignment: .leading, spacing: 10) {
                    ModelBudgetPeriodDiagnostics(title: "Сегодня", totals: dashboard.today.totals)
                    ModelBudgetPeriodDiagnostics(title: "Этот месяц", totals: dashboard.month.totals)
                    Text("При ошибке или ответе без отчёта резерв сохраняется до подтверждённого учёта. Неизвестные значения не равны нулю; число ошибок отдельного сеанса смотри в диагностике OpenRouter.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }.padding(.top, 8)
            }.padding(11).background(Theme.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
            if dashboard.status == .billingBlocked {
                Label("Обнаружена неожиданная стоимость. Облачные запросы этого профиля заблокированы.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning).font(.caption)
            }
        }.onAppear { load() }
            .onChange(of: contour) { _, _ in load() }
            .onChange(of: workspace.navigationIdentity) { _, _ in load() }
    }
}

/// Reusable paired metrics for contour and module views.
struct ModelBudgetPeriodCard: View {
    let title: String
    let caption: String
    let period: ModelBudgetPeriodPresentation

    private func meter(_ name: String, _ metric: ModelBudgetMeter) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(ModelBudgetFormat.count(metric.remaining))
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(metric.remaining == 0 ? Theme.warning : Theme.accent)
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(name).font(.caption).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
            }
            if let fraction = metric.fraction {
                ProgressView(value: fraction).tint(metric.remaining == 0 ? Theme.warning : Theme.accent)
                Text("Учтено \(ModelBudgetFormat.count(metric.used)) / \(ModelBudgetFormat.count(metric.limit))")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            } else {
                Text("Учтено \(ModelBudgetFormat.count(metric.used)) · общий лимит")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(caption).font(.caption2).foregroundStyle(Theme.secondary)
            meter("запросов осталось", period.requests)
            meter("токенов осталось", period.tokens)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ModelBudgetPeriodDiagnostics: View {
    let title: String
    let totals: ModelBudgetTotals
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.bold())
            Text("Известный вход: \(ModelBudgetFormat.count(totals.knownInputTokens)); ответ: \(ModelBudgetFormat.count(totals.knownOutputTokens))")
            Text("Запросов без точных токенов: \(totals.unknownTokenRequests); открытых резервов: \(totals.pendingRequests)")
            Text("Учтённая стоимость: \(ModelBudgetFormat.dollars(totals.chargedMicros)); без отчёта о цене: \(totals.unknownCostRequests) запросов")
            if totals.saturated { Text("Достигнут технический предел счётчика; новые запросы остановлены.").foregroundStyle(Theme.warning) }
        }.font(.caption)
    }
}
