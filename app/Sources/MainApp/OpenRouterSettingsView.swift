import Foundation
import SwiftUI
import MainCore

/// Embedded in ProviderSettings. The parent must disable this view during
/// confidential/lab mode, an in-flight chat, or an unfinished draft.
@MainActor struct OpenRouterSettingsView: View {
    @Bindable var provider: OpenRouterProvider
    let vault: OpenRouterKeychain
    let onSessionChanged: @MainActor () -> Void
    @State private var key = ""
    @State private var notice: String?
    @State private var refreshTask: Task<Void, Never>?
    @State private var removeConfirmation = false
    @State private var modelFilter = ""

    private var running: Bool { provider.busy || refreshTask != nil }
    private var visibleModels: [OpenRouterModel] {
        let query = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = provider.selectedModelID
        return provider.models.filter {
            $0.id == selected || query.isEmpty ||
            $0.id.localizedCaseInsensitiveContains(query) ||
            $0.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("OpenRouter · бесплатные модели", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
            Label(provider.catalogNeedsRefresh ? "Каталог устарел — обновите список" : provider.connected ? "Подключение проверено" :
                provider.hasKey ? "Ключ введён, подключение не подтверждено" : "Нет ключа в текущем сеансе",
                systemImage: provider.connected && !provider.catalogNeedsRefresh ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(provider.catalogNeedsRefresh ? Theme.warning : provider.connected ? Theme.accent : Theme.secondary)
            Text("При запуске запросы не выполняются. MAIN показывает бесплатные варианты из проверенного каталога; платный маршрут автоматически не выбирается.")
                .font(.caption).foregroundStyle(Theme.secondary)
            SecureField("API-ключ OpenRouter", text: $key)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Использовать в сеансе") { configure(save: false) }
                Button("Сохранить на Mac") { configure(save: true) }
            }.font(.caption).disabled(!OpenRouterKeychain.isValidKey(key))
            HStack {
                Button("Загрузить сохранённый") { load() }
                Button("Удалить локальный ключ…", role: .destructive) { removeConfirmation = true }
            }.font(.caption)
            Text("Ключ хранится только в отдельной Связке ключей этого профиля. При смене ключа или модели диалог сбрасывается.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Button(provider.connected ? "Обновить бесплатные модели" : "Проверить подключение и модели") {
                refresh()
            }.disabled(!provider.hasKey)

            if !provider.models.isEmpty {
                TextField("Поиск по бесплатному каталогу", text: $modelFilter)
                    .textFieldStyle(.roundedBorder)
                Picker("Модель", selection: Binding(
                    get: { provider.selectedModelID },
                    set: { id in
                        do {
                            let old = provider.selectedModelID
                            try provider.choose(id)
                            if old != provider.selectedModelID { onSessionChanged() }
                            notice = "Выбрана бесплатная модель."
                        } catch { notice = "Модель недоступна в проверенном бесплатном каталоге." }
                    }
                )) {
                    if !visibleModels.contains(where: { $0.id == "openrouter/free" }) &&
                        provider.selectedModelID == "openrouter/free" {
                        Text("openrouter/free · ожидает проверки каталога").tag("openrouter/free")
                    }
                    ForEach(visibleModels) { model in
                        Text(model.name + " · " + model.id).tag(model.id)
                    }
                }.disabled(!provider.connected || provider.catalogNeedsRefresh || visibleModels.isEmpty)
                if let model = provider.models.first(where: { $0.id == provider.selectedModelID }) {
                    Text("Контекст: " + (model.contextLength > 0 ? String(model.contextLength) + " токенов" : "не указан") +
                        " · инструменты: " + (model.supportsTools ? "указаны в каталоге" : "не подтверждены"))
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text(verbatim: model.id).font(.caption).foregroundStyle(Theme.secondary).textSelection(.enabled)
                }
                if provider.selectedModelID == "openrouter/free" {
                    Text("openrouter/free автоматически подбирает доступную бесплатную модель; конкретная модель может меняться.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Диагностика текущего сеанса").font(.subheadline.bold())
                Text("Запросы: \(provider.usage.requests) · завершено: \(provider.usage.completed) · ошибки: \(provider.usage.failed)")
                Text("Учтённые токены: вход \(provider.usage.promptTokens), ответ \(provider.usage.completionTokens), всего \(provider.usage.totalTokens)")
                Text("Запросы без сведений об использовании: \(provider.usage.unknownUsageRequests)")
                Text("Известная стоимость по данным API: $\(NSDecimalNumber(decimal: provider.usage.reportedCostUSD).stringValue)")
                Text("Это известные данные API, а не гарантия фактического счёта или остатка квоты.")
                    .foregroundStyle(Theme.secondary)
            }.font(.caption)
            if let issue = provider.lastIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
            Text("Для первых проверок используйте вымышленные неперсональные данные. Квоты и доступность зависят от OpenRouter; MAIN не включает оплату при исчерпании лимита.")
                .font(.caption).foregroundStyle(Theme.secondary)
            HStack {
                Link("API-ключи ↗", destination: URL(string: "https://openrouter.ai/keys")!)
                Link("Модели ↗", destination: URL(string: "https://openrouter.ai/models")!)
            }.font(.caption)
        }
        .disabled(running)
        .overlay(alignment: .topTrailing) {
            if running { ProgressView().controlSize(.small).padding(2) }
        }
        .alert("Удалить ключ OpenRouter с Mac?", isPresented: $removeConfirmation) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { erase() }
        } message: {
            Text("Будут очищены ключ текущего сеанса и сохранённая копия этого профиля. Сам ключ в OpenRouter не отзывается.")
        }
        .onDisappear {
            key = ""
            refreshTask?.cancel()
            refreshTask = nil
        }
    }

    private func configure(save: Bool) {
        guard !running, OpenRouterKeychain.isValidKey(key) else { return }
        let entered = key
        do {
            try provider.configure(key: entered)
            key = ""
            onSessionChanged()
            if save {
                do {
                    try vault.save(entered)
                    notice = "Ключ сохранён только на этом Mac. Проверьте подключение."
                } catch {
                    notice = "Ключ принят только в текущем сеансе. Не удалось обновить сохранённый ключ."
                }
            } else {
                notice = "Ключ принят только в текущем сеансе. Сохранённая копия не менялась."
            }
        } catch {
            notice = "Не удалось принять ключ. Проверьте формат."
        }
    }

    private func load() {
        guard !running else { return }
        do {
            guard let saved = try vault.load() else {
                notice = "Нет сохранённого ключа для этого профиля."; return
            }
            try provider.configure(key: saved)
            key = ""
            onSessionChanged()
            notice = "Ключ загружен из Связки. Проверьте подключение."
        } catch {
            notice = "Не удалось загрузить сохранённый ключ. Проверьте доступ к Связке ключей."
        }
    }

    private func erase() {
        guard !running else { return }
        key = ""
        provider.clear()
        onSessionChanged()
        do {
            try vault.erase()
            notice = "Ключ удалён из сеанса и Связки этого профиля."
        } catch {
            notice = "Ключ очищен в сеансе, но удаление из Связки не подтверждено. Повторите удаление."
        }
    }

    private func refresh() {
        guard !running, provider.hasKey else { return }
        let selected = provider.selectedModelID
        let session = provider.sessionID
        notice = nil
        refreshTask = Task { @MainActor in
            defer { refreshTask = nil }
            do {
                try await provider.refreshCatalog()
                guard !Task.isCancelled, provider.sessionID == session else { return }
                if selected != provider.selectedModelID { onSessionChanged() }
                notice = provider.connected ? "Подключение и бесплатный каталог проверены." :
                    "Подключение не подтверждено."
            } catch {
                guard !Task.isCancelled else { return }
                notice = "Проверка не завершилась. Автоматического платного повтора нет."
            }
        }
    }
}
