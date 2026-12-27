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
    @State private var editorOpen = false
    @State private var diagnosticsOpen = false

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

    private var hasEdits: Bool {
        guard let proposed else { return true }
        return (proposed.isEmpty ? nil : proposed) != expected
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

    var body: some View {
        let now = Date()
        let state = workspace.modelBudgetState
        let today = ModelBudgetDashboard.module(state: state, contour: contour, module: module, at: now)
        let month = ModelBudgetDashboard.module(state: state, contour: contour, module: module, at: now, monthly: true)
        VStack(alignment: .leading, spacing: 9) {
            Picker("Модуль", selection: $module) {
                ForEach(ModelBudgetState.modules(for: contour), id: \.self) { value in Text(title(value)).tag(value) }
            }
            if let today, let month {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                    ModelBudgetPeriodCard(title: "Сегодня", caption: "Общий + модульный лимит", period: today)
                    ModelBudgetPeriodCard(title: "Этот месяц", caption: "Общий + модульный лимит", period: month)
                }
                Text("Сейчас для модуля: \(ModelBudgetFormat.count(min(today.requests.remaining, month.requests.remaining))) запросов, \(ModelBudgetFormat.count(min(today.tokens.remaining, month.tokens.remaining))) токенов.")
                    .font(.caption.bold())
                if !editorOpen && hasEdits {
                    Text("Есть несохранённые изменения модуля").font(.caption).foregroundStyle(Theme.warning)
                }
                DisclosureGroup("Изменить дополнительные ограничения", isExpanded: $editorOpen) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Пустое поле = действует только общий лимит. Ноль явно запрещает этот ресурс. Цену и тариф модуль не меняет.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                        fields("В сутки · UTC", start: 0)
                        fields("В месяц · UTC", start: 2)
                        HStack {
                            Button("Сохранить") { if let proposed { save(proposed) } }
                                .buttonStyle(.borderedProminent).disabled(!ready || proposed == nil || !hasEdits)
                            Button("Убрать доп. лимиты") { save(nil) }.disabled(!ready || expected == nil)
                            Button("Вернуть действующие") { load() }
                        }.font(.caption)
                        if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                    }.padding(.top, 6)
                }
                DisclosureGroup("Данные модуля и резервы", isExpanded: $diagnosticsOpen) {
                    ModelBudgetPeriodDiagnostics(title: "Сегодня", totals: today.totals)
                    ModelBudgetPeriodDiagnostics(title: "Этот месяц", totals: month.totals)
                }
            }
            Text("Обычные запросы идут в «Диалог», предложения действий — в «Планирование», рабочие панели — в инженерный контур. Прочие модули могут не иметь собственных облачных запросов. Все значения — лимиты MAIN, а не тариф OpenRouter.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }.onAppear { load() }
            .onChange(of: contour) { _, _ in load() }
            .onChange(of: module) { _, _ in load() }
            .onChange(of: workspace.navigationIdentity) { _, _ in load() }
    }
}
