import MainCore
import SwiftUI

@MainActor extension Client {
    /// Call when workspace identity changes, including closing the profile.
    /// Pending tickets are invalidated; a late completion cannot enter the
    /// next profile's session-only display.
    func resetProviderUsageTelemetry() {
        local.telemetry.reset(); gemini.telemetry.reset(); plan.telemetry.reset(); engineeringReviewTelemetry.reset()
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
            if telemetry.dropped { Text("Некоторые записи не учтены из-за переполнения журнала.").font(.caption).foregroundStyle(.orange) }
        }
    }
}

@MainActor struct ProviderUsageTelemetryView: View {
    @Bindable var main: Client
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Наблюдаемое использование моделей", systemImage: "chart.bar.xaxis").font(.headline)
            Text("Счётчики текущей сессии основных провайдеров, отдельно от сохраняемых лимитов OpenRouter. При перезапуске или смене профиля очищаются; рабочие панели учитываются отдельно.")
                .font(.caption).foregroundStyle(.secondary)
            ProviderUsageSummaryView(telemetry: main.local.telemetry)
            ProviderUsageSummaryView(telemetry: main.gemini.telemetry)
            ProviderUsageSummaryView(telemetry: main.plan.telemetry)
            ProviderUsageSummaryView(telemetry: main.engineeringReviewTelemetry)
            Text("Показаны только фактически сообщённые токены. Gemini может отдельно сообщить выходные и reasoning-токены; ChatGPT включает reasoning в output. Не суммируй эти категории повторно. Неизвестные значения и облачные денежные расходы не подменяются нулями. Это диагностика, не автоматическое ограничение Gemini или ChatGPT.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12)
    }
}
