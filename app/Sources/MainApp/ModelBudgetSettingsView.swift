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
    @State private var notice: String?

    private var limits: ModelBudgetLimits? {
        let numbers = values.compactMap { text -> Int64? in
            guard !text.isEmpty, text.utf8.count <= 19,
                  text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int64(text) else { return nil }
            return value
        }
        guard numbers.count == 6 else { return nil }
        return .init(daily: .init(requests: numbers[0], tokens: numbers[1], costMicros: numbers[2]),
                     monthly: .init(requests: numbers[3], tokens: numbers[4], costMicros: numbers[5]))
    }

    private func load() {
        let policy = workspace.modelBudgetState.policy(contour)
        enabled = policy.cloudEnabled
        let day = policy.limits.daily, month = policy.limits.monthly
        values = [day.requests, day.tokens, day.costMicros, month.requests, month.tokens, month.costMicros]
            .map { $0.map(String.init) ?? "" }
        notice = nil
    }

    private func save() {
        guard let limits else { return }
        do {
            try workspace.setModelBudgetPolicy(.init(cloudEnabled: enabled, limits: limits), contour: contour)
            notice = "Лимиты сохранены на Mac."
        } catch { notice = "Не удалось сохранить лимиты. Действуют прежние настройки." }
    }

    private func rows(_ caption: String, start: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(caption).font(.subheadline.bold())
            HStack {
                VStack(alignment: .leading) {
                    Text("Запросы").font(.caption)
                    TextField("0", text: $values[start]).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading) {
                    Text("Токены").font(.caption)
                    TextField("0", text: $values[start+1]).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading) {
                    Text("Микро-USD").font(.caption)
                    TextField("0", text: $values[start+2]).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func summary(_ caption: String, monthly: Bool) -> some View {
        let ledger = workspace.modelBudgetState.ledger
        let totals = ledger.totals(contour: contour, at: Date(), monthly: monthly)
        return VStack(alignment: .leading, spacing: 3) {
            Text(caption).font(.subheadline.bold())
            Text("Запросы: \(totals.requests) · учтённые токены с резервами: \(totals.chargedTokens)")
            Text("Известные токены: вход \(totals.knownInputTokens), ответ \(totals.knownOutputTokens) · без точных данных: \(totals.unknownTokenRequests)")
            Text("Резервы без завершения: \(totals.pendingRequests) · без отчёта о стоимости: \(totals.unknownCostRequests)")
            Text("Стоимость с оценками: $\(NSDecimalNumber(decimal: Decimal(totals.chargedMicros) / 1_000_000).stringValue)")
        }.font(.caption)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Бюджет OpenRouter", systemImage: "gauge.with.dots.needle.67percent").font(.headline)
            Picker("Контур", selection: $contour) {
                Text("Личный помощник").tag(IntelligenceContour.personal)
                Text("Инженерный агент").tag(IntelligenceContour.engineering)
            }.pickerStyle(.segmented)
            Toggle("Разрешить бесплатные облачные запросы в контуре", isOn: $enabled)
            rows("В сутки · UTC", start: 0)
            rows("В месяц · UTC", start: 3)
            Text("Микро-USD: 1 000 000 = $1. Платные запросы остаются запрещены даже при ненулевом денежном лимите.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Сохранить лимиты") { save() }.disabled(limits == nil)
            if let notice { Text(notice).font(.caption) }
            Divider()
            summary("Сегодня", monthly: false)
            summary("Этот месяц", monthly: true)
            Divider()
            ModelModuleBudgetSettingsView(workspace: workspace, contour: contour)
            if workspace.modelBudgetState.unexpectedCost {
                Label("Обнаружена неожиданная стоимость. Облачные запросы этого профиля заблокированы.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
            }
            Text("Личный и инженерный контуры имеют разные лимиты MAIN, но общую внешнюю квоту аккаунта OpenRouter. Сведения без отчёта API остаются оценками; запросы локальной модели пока отдельно не учитываются.")
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear { load() }.onChange(of: contour) { _, _ in load() }
    }
}
