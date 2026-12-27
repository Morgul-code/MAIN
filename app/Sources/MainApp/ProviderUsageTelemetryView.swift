import MainCore
import SwiftUI

@MainActor extension Client {
    /// Call when workspace identity changes, including closing the profile.
    /// Pending tickets are invalidated; a late completion cannot enter the
    /// next profile's session-only display.
    func resetProviderUsageTelemetry() {
        for meter in [local.telemetry, gemini.telemetry, plan.telemetry, engineeringReviewTelemetry] {
            meter.reset()
            bindPassiveUsage(meter)
        }
    }

    func bindPassiveUsage(_ meter: ModelUsageTelemetry) {
        meter.bindPersistence { [weak self] in
            guard let self, let space = self.workspace, !space.networked,
                  !self.confidential, !self.inLab else { return nil }
            let scope = space.navigationIdentity, generation = space.generation
            return { [weak self, weak space] provider, contour, module, completion, sample, started in
                guard let self, let space, self.workspace === space,
                      !self.confidential, !self.inLab, space.generation == generation else { return false }
                do {
                    try space.recordPassiveUsage(scope: scope, confidential: false, provider: provider,
                        contour: contour, module: module, completion: completion, sample: sample, started: started)
                    return true
                } catch { return false }
            }
        }
    }

}

@MainActor struct ProviderUsageSummaryView: View {
    @Bindable var telemetry: ModelUsageTelemetry
    private var title: String {
        switch telemetry.provider {
        case .ollama: "Ollama · Mac"
        case .gemini: "Gemini"
        case .chatGPTPlan: "ChatGPT · подписка"
        }
    }

    private func module(_ row: ObservedUsageRow) -> String {
        if row.contour == .engineering { return "Инженерный контур" }
        switch row.module {
        case .chat: return "Личный · диалог"
        case .memory: return "Личный · память"
        case .planning: return "Личный · планирование и предложения действий"
        case .university: return "Личный · учёба"
        case .career: return "Личный · карьера"
        case .sport: return "Личный · спорт"
        case .engineering: return "Личный · инженерные запросы"
        case .observation: return "Личный · наблюдение"
        case .other: return "Прочее / диагностические запросы"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            if telemetry.summaries.isEmpty {
                Text("Нет учтённых запросов в этой сессии.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(telemetry.summaries) { row in
                let t = row.totals
                VStack(alignment: .leading, spacing: 3) {
                    Text(module(row)).font(.subheadline.bold())
                    Text("Попытки \(t.attempted) · ответы \(t.completed) · ошибки \(t.failed) · отмены \(t.cancelled) · выполняются \(t.pending)")
                    Text("Вход: \(t.inputTokens) (без данных: \(t.unknownInput)) · выход: \(t.outputTokens) (без данных: \(t.unknownOutput))")
                    Text("Всего: \(t.totalTokens) (без данных: \(t.unknownTotal))")
                    if telemetry.provider != .ollama {
                        Text("Рассуждения: \(t.reasoningTokens) (без данных: \(t.unknownReasoning)) · стоимость не сообщена: \(t.unknownCost)")
                    } else { Text("API-стоимость: $0 · локальное вычисление, энергозатраты не измерены.") }
                    if t.saturated { Text("Счётчик достиг технического максимума.").foregroundStyle(.orange) }
                }.font(.caption).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            if telemetry.persistenceDropped { Text("Сохранение части отчётов не подтверждено; данные сессии остаются видимыми.").font(.caption).foregroundStyle(.orange) }
            if telemetry.dropped { Text("Некоторые записи не учтены из-за переполнения журнала.").font(.caption).foregroundStyle(.orange) }
        }
    }
}

@MainActor struct ProviderUsageTelemetryView: View {
    @Bindable var main: Client
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Наблюдаемое использование моделей", systemImage: "chart.bar.xaxis").font(.headline)
            Text("Долговременные итоги завершившихся запросов по UTC-дням и месяцам; ниже — текущая сессия. Отдельно от лимитов OpenRouter. Незавершившийся при аварии запрос может не попасть в долговременный итог.")
                .font(.caption).foregroundStyle(.secondary)
            if let space = main.workspace, !main.confidential, !main.inLab, !space.networked {
                DurableUsageSummaryView(space: space).id(space.navigationIdentity)
            }
            ProviderUsageSummaryView(telemetry: main.local.telemetry)
            ProviderUsageSummaryView(telemetry: main.gemini.telemetry)
            ProviderUsageSummaryView(telemetry: main.plan.telemetry)
            ProviderUsageSummaryView(telemetry: main.engineeringReviewTelemetry)
            Text("Показаны только фактически сообщённые токены. Gemini может отдельно сообщить выходные и reasoning-токены; ChatGPT включает reasoning в output. Не суммируй эти категории повторно. Неизвестные значения и облачные денежные расходы не подменяются нулями. Это диагностика, не автоматическое ограничение Gemini или ChatGPT.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12)
    }
}


@MainActor private struct DurableUsageSummaryView: View {
    @Bindable var space: Workspace
    @State private var ledger: DurableProviderUsage?
    @State private var monthly = false
    @State private var error = false
    private func reload() {
        do { ledger = try space.passiveUsageSnapshot(confidential: false); error = false }
        catch { ledger = nil; self.error = true }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Сохранённые итоги (UTC)").font(.headline)
                Spacer()
                Button("Обновить", action: reload).buttonStyle(.bordered)
            }
            Picker("Период", selection: $monthly) {
                Text("Сегодня").tag(false); Text("Месяц").tag(true)
            }.pickerStyle(.segmented)
            if error { Text("Журнал недоступен. Не означает нулевое использование.").foregroundStyle(.orange) }
            else if let ledger {
                let rows = ledger.summaries(monthly: monthly)
                if rows.isEmpty { Text("Нет сохранённых отчётов за период.") }
                ForEach(rows) { row in
                    let t = row.totals
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.provider.rawValue + " · " + (row.contour == .personal ? "Личный" : "Инженерный") + " · " + row.module.rawValue).font(.subheadline.bold())
                        Text("Попытки \(t.attempted) · ответы \(t.completed) · ошибки \(t.failed) · отмены \(t.cancelled)")
                        Text("Вход: \(t.inputTokens) (неизвестно: \(t.unknownInput)) · выход: \(t.outputTokens) (неизвестно: \(t.unknownOutput))")
                        Text("Всего: \(t.totalTokens) (неизвестно: \(t.unknownTotal)) · reasoning: \(t.reasoningTokens) (неизвестно: \(t.unknownReasoning))")
                        Text(row.provider == .ollama ? "API: $0; энергозатраты не измерены" : "Денежная стоимость не сообщена: \(t.unknownCost) запросов")
                        if t.saturated { Text("Счётчик достиг технического максимума.").foregroundStyle(.orange) }
                    }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Хранятся 93 UTC-дня при очередной записи. Только агрегаты; без текста, модели, аккаунта и точного времени.").foregroundStyle(.secondary)
        }.font(.caption).task(id: space.passiveUsageRevision) { reload() }
    }
}
