import Foundation
import SwiftUI
import MainCore

/// Embedded in ProviderSettings. The parent must disable this view during
/// confidential/lab mode or an in-flight chat. An unfinished draft blocks
/// credential/model changes but never the read-only metadata refresh.
@MainActor struct OpenRouterSettingsView: View {
    @Bindable var provider: OpenRouterProvider
    let vault: OpenRouterKeychain
    let onSessionChanged: @MainActor () -> Void
    var allowSessionChanges = true
    var workspace: Workspace? = nil
    var selectModel: (@MainActor (String) throws -> String?)? = nil
    var onInitialCredential: (@MainActor () -> Void)? = nil
    @State private var key = ""
    @State private var notice: String?
    @State private var refreshTask: Task<Void, Never>?
    @State private var removeConfirmation = false
    @State private var modelFilter = ""
    @State private var showKeyDetails = false
    @State private var showQuotaDetails = false
    @State private var showDiagnostics = false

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

    private var statusText: String {
        if provider.needsExplicitModelSelection { return "Выберите бесплатную модель" }
        if provider.selectedModelUnavailable { return "Выбранная модель недоступна" }
        if provider.catalogNeedsRefresh { return "Каталог устарел — обновите список" }
        if provider.connected { return "Подключение проверено" }
        return provider.hasKey ? "Ключ введён, подключение не подтверждено" : "Нет ключа в текущем сеансе"
    }
    private var staleOrMissing: Bool { provider.catalogNeedsRefresh || provider.selectedModelUnavailable || provider.needsExplicitModelSelection }

    // A checked provider/catalog is not evidence that local inference is
    // authorized. Surface the existing local budget snapshot beside setup.
    // The durable authority still rechecks the exact journal at dispatch.
    private var localBudgetNotice: String? {
        guard let workspace else { return nil }
        let state = workspace.modelBudgetState
        let dashboard = ModelBudgetDashboard.make(state: state, contour: .personal)
        switch dashboard.status {
        case .billingBlocked: return "Генерация остановлена: поставщик сообщил неожиданную стоимость. Обновление каталога и смена ключа не снимают блокировку профиля."
        case .disabled: return "Облачный личный контур выключен в бюджете MAIN."
        case .exhausted: return "Локальный дневной или месячный бюджет MAIN исчерпан."
        case .unavailable: return "Локальный журнал расходов недоступен."
        case .open:
            let day = ModelBudgetDashboard.module(state: state, contour: .personal, module: .chat)
            let month = ModelBudgetDashboard.module(state: state, contour: .personal, module: .chat, monthly: true)
            if [day?.requests.remaining, day?.tokens.remaining, month?.requests.remaining, month?.tokens.remaining].contains(0) {
                return "Локальный бюджет обычного чата исчерпан."
            }
            return nil
        }
    }

    private var nextStep: (label: String, icon: String) {
        if !provider.hasKey { return ("1 из 3 · Введите API-ключ", "key") }
        if localBudgetNotice != nil { return ("Проверьте бюджет моделей MAIN", "exclamationmark.shield") }
        if case .budget? = provider.capabilities.problem { return ("Проверьте журнал расходов MAIN", "exclamationmark.triangle") }
        if !provider.connected || provider.catalogNeedsRefresh { return ("2 из 3 · Проверьте подключение и каталог", "arrow.clockwise") }
        if provider.selectedModelUnavailable || provider.needsExplicitModelSelection { return ("3 из 3 · Выберите бесплатную модель", "list.bullet") }
        return ("Каталог и выбранная модель проверены", "checkmark.circle.fill")
    }

    var body: some View {
        // Local repaint only: elapsed freshness becomes visible even when the
        // window is idle. No network request is tied to this timeline.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            settingsContent
        }
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("OpenRouter · бесплатные модели", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
            Label(statusText, systemImage: provider.connected && !staleOrMissing ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(staleOrMissing ? Theme.warning : provider.connected ? Theme.accent : Theme.secondary)
            Label(nextStep.label, systemImage: nextStep.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(localBudgetNotice != nil ? Theme.warning : provider.capabilities.ready ? Theme.accent : Theme.secondary)
                .padding(.vertical, 8).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            if let budgetNotice = localBudgetNotice {
                Text(budgetNotice).font(.caption).foregroundStyle(Theme.warning)
            }
            Text("Только бесплатные модели. Запросы при запуске не выполняются.")
                .font(.caption).foregroundStyle(Theme.secondary)
            SecureField("API-ключ OpenRouter", text: $key)
                .textFieldStyle(.roundedBorder).disabled(!allowSessionChanges)
            HStack {
                Button("Использовать в сеансе") { configure(save: false) }
                Button("Сохранить на Mac") { configure(save: true) }
            }.font(.caption).disabled(!allowSessionChanges || !OpenRouterKeychain.isValidKey(key))
            DisclosureGroup("Управление сохранённым ключом", isExpanded: $showKeyDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Загрузить сохранённый") { load() }
                        Button("Удалить локальный ключ…", role: .destructive) { removeConfirmation = true }
                    }.font(.caption).disabled(!allowSessionChanges)
                    Text("Ключ хранится в Связке ключей этого профиля. Смена ключа завершает сеанс; диалоги моделей разделены.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }.padding(.top, 4)
            }.font(.subheadline)
            if !allowSessionChanges {
                Text("Можно обновить каталог и сменить модель с сохранением черновика. Перед сменой ключа завершите или сохраните открытые и временные чаты.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            Button(provider.connected ? "Обновить каталог и квоту" : "Проверить подключение, каталог и квоту") {
                refresh()
            }.disabled(!provider.hasKey)
            Text("Только GET /key и GET /models. Текст чата не передаётся, модель не вызывается, бюджет MAIN не расходуется.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if let checked = provider.catalogCheckedAt {
                Text("Каталог проверен: " + checked.formatted(date: .abbreviated, time: .standard))
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if provider.needsExplicitModelSelection {
                Text("Сохранённый выбор не подтверждён для этого ключа. Обновите каталог и выберите бесплатную модель вручную.")
                    .font(.caption).foregroundStyle(Theme.warning)
            } else if provider.selectedModelUnavailable {
                Text("Модель удалена из бесплатного каталога или больше не подтверждена как бесплатная. MAIN не отправит запрос, пока вы не выберете модель вручную.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }

            if provider.hasKey, !provider.selectedModelID.isEmpty, provider.models.isEmpty {
                Text("Выбрана локально: " + provider.selectedModelID + " · ожидает проверки каталога")
                    .font(.caption).foregroundStyle(Theme.secondary).textSelection(.enabled)
            }
            if !provider.models.isEmpty {
                TextField("Поиск по бесплатному каталогу", text: $modelFilter)
                    .textFieldStyle(.roundedBorder)
                Picker("Модель", selection: Binding(
                    get: { provider.selectedModelID },
                    set: { id in
                        do {
                            let old = provider.selectedModelID
                            var navigationNotice: String?
                            if let selectModel {
                                navigationNotice = try selectModel(id)
                            } else {
                                guard allowSessionChanges else { return }
                                try provider.choose(id)
                                if old != provider.selectedModelID { onSessionChanged() }
                            }
                            guard provider.selectedModelID == id else {
                                notice = navigationNotice ?? "Модель не изменена: сохраните текущий чат."; return
                            }
                            do {
                                let saved = try workspace?.rememberOpenRouterModel(from: provider, confidential: false) == true
                                notice = navigationNotice ?? (saved ? "Модель сохранена для этого ключа на Mac." : "Модель выбрана только в текущем сеансе.")
                            } catch { notice = "Модель выбрана. Не удалось сохранить выбор на Mac." }
                        } catch { notice = "Модель не изменена. Проверьте бесплатный каталог и сохранность текущего чата." }
                    }
                )) {
                    if !visibleModels.contains(where: { $0.id == provider.selectedModelID }) {
                        Text(provider.selectedModelID.isEmpty ? "Выберите бесплатную модель" : provider.selectedModelID + " · не подтверждена").tag(provider.selectedModelID)
                    }
                    ForEach(visibleModels) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }.disabled((selectModel == nil && !allowSessionChanges) || !provider.connected || provider.catalogNeedsRefresh || visibleModels.isEmpty)
                Toggle("Резервный бесплатный поставщик той же модели", isOn: Binding(
                    get: { provider.allowFreeProviderFallbacks },
                    set: { enabled in
                        do { try provider.setFreeProviderFallbacks(enabled) }
                        catch { notice = "Не удалось изменить маршрутизацию. Обновите каталог." }
                    }
                )).disabled(!provider.capabilities.ready || provider.busy || provider.selectedModelID == OpenRouterProvider.freeRouter)
                Text("Только на этот сеанс: другой подходящий поставщик выбранной модели, цена строго 0, прежняя защита данных. MAIN не повторяет запрос самостоятельно.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Text("Черновики разных моделей хранятся отдельно до 15 минут; при возврате к модели открывается её последний временный чат.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if let model = provider.models.first(where: { $0.id == provider.selectedModelID }) {
                    if !model.supportsChat {
                        Text(OpenRouterProvider.unsupportedChatMessage).font(.caption).foregroundStyle(Theme.warning)
                    }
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
            if let daily = provider.keyQuota?.dailyRequests {
                Label("Осталось бесплатных запросов: " + String(daily.remaining) + " / " + String(daily.limit) + (provider.quotaSnapshotOutdated ? " · снимок устарел" : ""), systemImage: "gauge.with.dots.needle.67percent")
                    .font(.subheadline).foregroundStyle(daily.remaining == 0 ? Theme.warning : Theme.accent)
            } else {
                Text("Дневная квота: нет данных API").font(.caption).foregroundStyle(Theme.secondary)
            }
            DisclosureGroup("Подробности квоты", isExpanded: $showQuotaDetails) {
                quotaView.padding(.top, 4)
            }.font(.subheadline)
            DisclosureGroup("Диагностика сеанса", isExpanded: $showDiagnostics) {
              VStack(alignment: .leading, spacing: 4) {
                Text("Запросы: \(provider.usage.requests) · завершено: \(provider.usage.completed) · ошибки: \(provider.usage.failed)")
                Text("Учтённые токены: вход \(provider.usage.promptTokens), ответ \(provider.usage.completionTokens), всего \(provider.usage.totalTokens)")
                Text("Запросы без сведений об использовании: \(provider.usage.unknownUsageRequests)")
                if provider.usage.knownCostRequests > 0 {
                    Text("Подтверждённая API стоимость: $\(NSDecimalNumber(decimal: provider.usage.reportedCostUSD).stringValue) · запросов: \(provider.usage.knownCostRequests)")
                } else {
                    Text("Стоимость: нет подтверждённых данных API")
                }
                Text("Запросы без подтверждённой стоимости: \(provider.usage.unknownCostRequests)")
                if let report = provider.lastContextReport {
                    Text("Последний контекст: пар \(report.includedPairs)/\(report.suppliedPairs), опущено \(report.omittedPairs) · оценка входа \(report.estimatedInputTokens) · резерв ответа \(report.reservedOutputTokens)")
                    Text("Оценка до отправки, окно модели: \(report.catalogContextLimit).").foregroundStyle(Theme.secondary)
                }
                Text("Это известные данные API, а не гарантия фактического счёта или остатка квоты.")
                    .foregroundStyle(Theme.secondary)
                if let phase = provider.metadataPhase {
                    let request = phase == .key ? "GET /key" : "GET /models"
                    Text(request + (provider.metadataHTTPStatus.map { " · HTTP " + String($0) } ?? " · нет ответа"))
                        .font(.caption).foregroundStyle(Theme.secondary).textSelection(.enabled)
                }
              }.font(.caption).padding(.top, 4)
            }.font(.subheadline)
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

    private func usd(_ value: Decimal?) -> String {
        guard let value else { return "нет данных" }
        return "$" + NSDecimalNumber(decimal: value).stringValue
    }

    private func resetLabel(_ reset: OpenRouterKeyQuota.Reset?) -> String {
        switch reset {
        case .daily: "день"
        case .weekly: "неделя"
        case .monthly: "месяц"
        case .lifetime: "без сброса"
        case nil: "нет данных"
        }
    }

    @ViewBuilder private var quotaView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Квота по данным OpenRouter").font(.subheadline.bold())
            if let quota = provider.keyQuota {
                Text("Снимок: " + quota.checkedAt.formatted(date: .abbreviated, time: .standard))
                    .foregroundStyle(Theme.secondary)
                if let daily = quota.dailyRequests {
                    Label("Бесплатных запросов за день (UTC): " + String(daily.used) + " / " + String(daily.limit) +
                        " · осталось " + String(daily.remaining), systemImage: "gauge.with.dots.needle.67percent")
                        .foregroundStyle(daily.remaining == 0 ? Theme.warning : Theme.accent)
                } else {
                    Text("Дневной лимит бесплатных запросов: API не сообщил счётчик.")
                        .foregroundStyle(Theme.secondary)
                }
                if let free = quota.isFreeTier {
                    Text(free ? "OpenRouter сообщает: кредиты ранее не покупались." : "OpenRouter сообщает: ранее покупались кредиты. В MAIN по-прежнему только бесплатные маршруты.")
                }
                if quota.unlimitedKey == true {
                    Text("Лимит расходов этого ключа: без установленного ограничения.")
                } else {
                    Text("Лимит ключа: " + usd(quota.limitUSD) + " · осталось " + usd(quota.remainingUSD) + " · " + resetLabel(quota.limitReset))
                }
                Text("Расходы ключа (USD): день " + usd(quota.usageDailyUSD) + " · неделя " + usd(quota.usageWeeklyUSD) +
                    " · месяц " + usd(quota.usageMonthlyUSD) + " · всего " + usd(quota.usageUSD))
                if let budget = quota.effectiveBudget {
                    Text("Применяемый лимит OpenRouter: " + usd(budget.limitUSD) +
                        " · израсходовано " + usd(budget.spendUSD) + " · осталось " + usd(budget.remainingUSD) +
                        " · " + resetLabel(budget.reset))
                    if let reset = budget.resetsAt {
                        Text("Следующий сброс: " + reset.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if provider.quotaSnapshotOutdated {
                    Text("Снимок мог устареть. Обновите вручную.").foregroundStyle(Theme.warning)
                }
                Text("Это снимок квот ключа, не баланс счёта или бюджет MAIN. Другие приложения и панели могут уже использовать ту же квоту.")
                    .foregroundStyle(Theme.secondary)
            } else {
                Text("Пока нет ответа /key. Нажмите проверку подключения.")
                    .foregroundStyle(Theme.secondary)
            }
        }.font(.caption)
    }

    private func configure(save: Bool) {
        guard allowSessionChanges, !running, OpenRouterKeychain.isValidKey(key) else { return }
        let entered = key
        let first = !provider.hasKey
        do {
            try provider.configure(key: entered)
            key = ""
            if save {
                do {
                    try vault.save(entered)
                    do {
                        try workspace?.attachOpenRouterSavedPreference(key: entered, to: provider, confidential: false)
                        notice = "Ключ сохранён только на этом Mac. Проверьте каталог."
                    } catch {
                        provider.requireExplicitModelSelection()
                        notice = "Ключ сохранён, но выбор модели не восстановлен. Выберите бесплатную модель после проверки."
                    }
                } catch {
                    notice = "Ключ принят только в текущем сеансе. Не удалось обновить сохранённый ключ."
                }
            } else {
                notice = "Ключ принят только в текущем сеансе. Сохранённая копия не менялась."
            }
            credentialChanged(initial: first)
        } catch {
            notice = "Не удалось принять ключ. Проверьте формат."
        }
    }

    private func load() {
        guard allowSessionChanges, !running else { return }
        let first = !provider.hasKey
        do {
            guard let saved = try vault.load() else {
                notice = "Нет сохранённого ключа для этого профиля."; return
            }
            try provider.configure(key: saved)
            key = ""
            do {
                try workspace?.attachOpenRouterSavedPreference(key: saved, to: provider, confidential: false)
                notice = "Ключ загружен. Сохранённый выбор требует проверки бесплатного каталога."
            } catch {
                provider.requireExplicitModelSelection()
                notice = "Ключ загружен, но сохранённый выбор не восстановлен. Выберите бесплатную модель после проверки."
            }
            credentialChanged(initial: first)
        } catch {
            notice = "Не удалось загрузить сохранённый ключ. Проверьте доступ к Связке ключей."
        }
    }

    private func erase() {
        guard allowSessionChanges, !running else { return }
        let first = !provider.hasKey
        key = ""
        provider.clear()
        credentialChanged(initial: first)
        do {
            try vault.erase()
            do {
                try workspace?.clearOpenRouterModelPreference(confidential: false)
                notice = "Ключ и сохранённый выбор удалены из этого профиля."
            } catch {
                notice = "Ключ удалён. Недоступный выбор не удалось очистить; для нового ключа потребуется выбор вручную."
            }
        } catch {
            notice = "Ключ очищен в сеансе, но удаление из Связки не подтверждено. Повторите удаление."
        }
    }

    private func credentialChanged(initial: Bool) {
        if initial, let onInitialCredential { onInitialCredential() }
        else { onSessionChanged() }
    }

    private func refresh() {
        guard !running, provider.hasKey else { return }
        let session = provider.sessionID
        notice = nil
        refreshTask = Task { @MainActor in
            defer { refreshTask = nil }
            do {
                try await provider.refreshCatalog()
                guard !Task.isCancelled, provider.sessionID == session else { return }
                notice = provider.selectedModelUnavailable ? "Каталог обновлён. Выберите доступную бесплатную модель; диалог сохранён." : provider.connected ? "Подключение, квота и бесплатный каталог проверены." :
                    "Подключение не подтверждено."
                if provider.capabilities.ready {
                    do { _ = try workspace?.rememberOpenRouterModel(from: provider, confidential: false) }
                    catch { notice = "Каталог проверен, но выбор не удалось сохранить на Mac." }
                }
            } catch {
                guard !Task.isCancelled else { return }
                notice = "Проверка не завершилась. Автоматического платного повтора нет."
            }
        }
    }
}
