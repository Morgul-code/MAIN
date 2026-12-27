import Foundation
import MainCore
import SwiftUI

/// Extra owner caps, layered over the parent's non-optional contour caps.
@MainActor struct ModelModuleBudgetSettingsView: View {
    @Bindable var workspace: Workspace
    let contour: IntelligenceContour
    @State private var module: ModelUsageModule = .chat
    @State private var values = ["", "", "", ""]
    @State private var loadedContour: IntelligenceContour?
    @State private var loadedModule: ModelUsageModule?
    @State private var loadedProfile: UUID?
    @State private var expected: ModelModuleBudgetLimits?
    @State private var notice: String?

    private var ready: Bool {
        loadedContour == contour && loadedModule == module &&
            loadedProfile == workspace.navigationIdentity &&
            ModelBudgetState.modules(for: contour).contains(module)
    }

    private func title(_ module: ModelUsageModule) -> String {
        switch module {
        case .chat: "Диалог"
        case .memory: "Память"
        case .university: "Учёба"
        case .career: "Карьера"
        case .sport: "Спорт"
        case .planning: "Планирование и предложения действий"
        case .engineering: "Инженерный агент / рабочие панели"
        case .observation: "Наблюдение"
        case .other: "Прочее"
        }
    }

    private var proposed: ModelModuleBudgetLimits? {
        var parsed: [Int64?] = []
        for field in values {
            if field.isEmpty { parsed.append(nil); continue }
            guard field.utf8.count <= 19,
                  field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int64(field) else { return nil }
            parsed.append(value)
        }
        guard parsed.count == 4 else { return nil }
        return .init(daily: .init(requests: parsed[0], tokens: parsed[1]),
                     monthly: .init(requests: parsed[2], tokens: parsed[3]))
    }

    private func load() {
        let available = ModelBudgetState.modules(for: contour)
        if !available.contains(module) { module = available.first ?? .chat }
        expected = workspace.modelBudgetState.moduleLimits(contour: contour, module: module)
        values = [expected?.daily.requests, expected?.daily.tokens, expected?.monthly.requests, expected?.monthly.tokens]
            .map { $0.map(String.init) ?? "" }
        loadedContour = contour; loadedModule = module; loadedProfile = workspace.navigationIdentity
        notice = nil
    }

    private func save(_ limits: ModelModuleBudgetLimits?) {
        guard ready else { return }
        do {
            try workspace.setModelModuleBudgetLimits(limits, contour: contour, module: module, expected: expected)
            load()
            notice = "Лимиты модуля сохранены. Общий бюджет контура не изменён."
        } catch ModelBudgetError.stalePolicy {
            notice = "Лимиты изменились после открытия формы. Обнови данные перед сохранением."
        } catch {
            notice = "Не удалось сохранить лимиты. Действуют текущие настройки."
        }
    }

    private func fields(_ caption: String, start: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.subheadline.bold())
            HStack {
                VStack(alignment: .leading) {
                    Text("Запросы").font(.caption)
                    TextField("Общий лимит", text: $values[start]).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading) {
                    Text("Токены").font(.caption)
                    TextField("Общий лимит", text: $values[start+1]).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func summary(_ caption: String, monthly: Bool) -> some View {
        let state = workspace.modelBudgetState
        let child = state.moduleLimits(contour: contour, module: module)
        let cap = monthly ? child?.monthly : child?.daily
        return Group {
            if let usage = state.moduleUsage(contour: contour, module: module, at: Date(), monthly: monthly) {
                let t = usage.totals
                VStack(alignment: .leading, spacing: 3) {
                    Text(caption).font(.subheadline.bold())
                    Text("Запросы: \(t.requests) · лимит модуля: \(cap?.requests.map(String.init) ?? "общий")")
                    Text("Токены с резервами: \(t.chargedTokens) · лимит модуля: \(cap?.tokens.map(String.init) ?? "общий")")
                    Text("Остаток по общему + модульному лимиту: \(usage.remainingRequests) запросов, \(usage.remainingTokens) токенов")
                    Text("Сообщённые токены: вход \(t.knownInputTokens), ответ \(t.knownOutputTokens) · запросов без точных токенов: \(t.unknownTokenRequests)")
                    Text("Открытые резервы: \(t.pendingRequests) · запросов без отчёта о стоимости: \(t.unknownCostRequests)")
                }.font(.caption)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Дополнительные лимиты модулей", systemImage: "slider.horizontal.3").font(.headline)
            Text("Пустое поле = дополнительного лимита нет; общий бюджет действует всегда. 0 запрещает запросы или расход токенов в выбранном модуле. Цену и тариф эта настройка не меняет.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Модуль", selection: $module) {
                ForEach(ModelBudgetState.modules(for: contour), id: \.self) { value in Text(title(value)).tag(value) }
            }
            fields("В сутки · UTC", start: 0)
            fields("В месяц · UTC", start: 2)
            HStack {
                Button("Сохранить модуль") { if let proposed { save(proposed) } }.disabled(!ready || proposed == nil)
                Button("Убрать доп. лимиты") { save(nil) }.disabled(!ready || expected == nil)
                Button("Обновить") { load() }
            }.font(.caption)
            if let notice { Text(notice).font(.caption) }
            summary("Сегодня", monthly: false)
            summary("Этот месяц", monthly: true)
            Text("Счётчик назначается кодом MAIN, а не моделью. Сейчас обычные облачные запросы идут в «Диалог», предложения действий — в «Планирование», рабочие панели — в инженерный контур. Другие модули могут не иметь собственных облачных вызовов. Это лимит MAIN, не остаток квоты OpenRouter.")
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear { load() }
            .onChange(of: contour) { _, _ in load() }
            .onChange(of: module) { _, _ in load() }
            .onChange(of: workspace.navigationIdentity) { _, _ in load() }
    }
}
