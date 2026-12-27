import CryptoKit
import Foundation
import MainCore
import SwiftUI

/// The review holds only a process-local digest and route metadata, never
/// the draft text itself. It is not consent to send a request.
struct AutoRouteDraftReview {
    let suggestion: AutoRouteSuggestion
    fileprivate let inputDigest: Data
    fileprivate let optIn: AutoRouteOptIn
    fileprivate let profile: UUID?
    fileprivate let conversation: UUID
    fileprivate let provider: ObjectIdentifier
    fileprivate let providerModel: String
    fileprivate let providerSession: UUID?
    fileprivate let openRouterSession: UUID?
}

@MainActor extension Client {
    private var autoRouteProviderSession: UUID? {
        switch mode {
        case .cloud: plan.sessionID
        case .gemini: gemini.sessionID
        case .openrouter: openRouter.sessionID
        case .local, .demo: nil
        }
    }

    var canStageAutoRoutedDraft: Bool {
        !locked && !panel.editing && !integrations.busy &&
            !chat.hasDraft && chat.exchanges.isEmpty && temporaryArchive.isEmpty
    }

    /// The sheet remains separate from the current chat until the explicit
    /// apply button. Never reads history, memory or another conversation.
    func prepareAutoRoutedDraft(_ text: String, optIn: AutoRouteOptIn) throws -> AutoRouteDraftReview {
        guard canStageAutoRoutedDraft, optIn.enabled,
              let suggestion = ModelAutoRouteHost.suggest(text: text, optIn: optIn,
                forceLocal: confidential || inLab || workspace?.networked != false,
                local: local, openRouter: openRouter, budget: workspace?.modelBudgetState)
        else { throw Failure.denied }
        return .init(suggestion: suggestion, inputDigest: Data(SHA256.hash(data: Data(text.utf8))),
                     optIn: optIn, profile: workspace?.navigationIdentity,
                     conversation: chat.conversationID, provider: ObjectIdentifier(chat.provider),
                     providerModel: chat.provider.capabilities.model, providerSession: autoRouteProviderSession,
                     openRouterSession: openRouter.sessionID)
    }

    /// Re-evaluate the exact reviewed input, profile, provider, consent,
    /// catalog and budget. Never automatically dispatch the drafted text.
    func stageAutoRoutedDraft(_ text: String, optIn: AutoRouteOptIn, reviewed: AutoRouteDraftReview) throws {
        guard canStageAutoRoutedDraft, optIn.enabled, reviewed.optIn == optIn,
              reviewed.profile == workspace?.navigationIdentity,
              reviewed.conversation == chat.conversationID,
              reviewed.provider == ObjectIdentifier(chat.provider),
              reviewed.providerModel == chat.provider.capabilities.model,
              reviewed.providerSession == autoRouteProviderSession,
              reviewed.openRouterSession == openRouter.sessionID,
              reviewed.inputDigest == Data(SHA256.hash(data: Data(text.utf8))),
              let expected = reviewed.suggestion.recommendation.item?.candidate
        else { throw Failure.denied }
        let fresh = try prepareAutoRoutedDraft(text, optIn: optIn).suggestion
        guard fresh.assessment == reviewed.suggestion.assessment,
              fresh.plan == reviewed.suggestion.plan,
              fresh.recommendation.item?.candidate.id == expected.id else { throw Failure.denied }
        if !expected.isLocal {
            guard optIn.ownerAllowsNonPersonalFreeCloud,
                  fresh.assessment.privacy == .genericCandidate,
                  !confidential, !inLab, workspace?.networked == false,
                  expected.price == .free,
                  expected.id.provider == ModelRoutingAdvisor.openRouterProvider
            else { throw Failure.denied }
        }
        try applyModelRoute(fresh.plan, expected: expected.id)
        // The existing apply mechanism may check availability asynchronously,
        // but the chosen model itself must match before we stage anything.
        let selected = expected.isLocal ?
            mode == .local && local.model.rawValue == expected.id.model :
            mode == .openrouter && openRouter.selectedModelID == expected.id.model
        guard selected, !chat.hasDraft, chat.exchanges.isEmpty else { throw Failure.denied }
        chat.draft = text
    }
}

@MainActor struct ModelAutoRouteDraftView: View {
    @Bindable var main: Client
    let close: () -> Void
    @State private var draft = ""
    @State private var enabled = false
    @State private var allowCloud = false
    @State private var review: AutoRouteDraftReview?
    @State private var notice: String?

    private var optIn: AutoRouteOptIn {
        .init(enabled: enabled, ownerAllowsNonPersonalFreeCloud: allowCloud)
    }
    private var forcedLocal: Bool { main.confidential || main.inLab || main.workspace?.networked != false }
    private func workloadLabel(_ workload: ModelWorkload) -> String {
        switch workload {
        case .conversation: "Беседа"
        case .memory: "Локальная память"
        case .planning: "Планирование / команды MAIN"
        case .analysis: "Анализ / объяснение"
        case .coding: "Код"
        case .testing: "Тестирование"
        }
    }
    private func complexityLabel(_ level: ModelComplexity) -> String {
        switch level {
        case .simple: "Простая"
        case .moderate: "Средняя"
        case .difficult: "Сложная"
        }
    }
    private func privacyLabel(_ privacy: AutoRoutePrivacy) -> String {
        switch privacy {
        case .protected: "Обнаружены признаки личного текста, команды MAIN или конфиденциального запроса. Только локально."
        case .unclassified: "Неперсональный характер не подтверждён правилами. Только локально."
        case .genericCandidate: "Похоже на общий учебный или технический вопрос. Это не гарантия обезличенности; облако возможно только по твоему явному выбору."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Новый чат · автоматический подбор", systemImage: "sparkle.magnifyingglass").font(.title2.bold())
            Text("MAIN определяет назначение, сложность и признаки приватности обычным кодом, не вызывая модели. Текст существует только в этом окне до явного создания черновика.")
                .font(.caption).foregroundStyle(.secondary)
            if !main.canStageAutoRoutedDraft {
                Label("Сначала открой пустой чат без отложенных черновиков. Советник ничего не удалит и не переключит.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.orange)
            }
            Toggle("Включить автоматический подбор для этого нового чата", isOn: $enabled)
            Toggle("Подтверждаю: запрос неперсональный; можно рекомендовать бесплатное облако", isOn: $allowCloud)
                .disabled(!enabled || forcedLocal)
            Text("По умолчанию локально. Подбор не даёт разрешения на отправку; обычная кнопка Send остаётся отдельным действием.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $draft).frame(minHeight: 100).font(.body)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.35)))
            Button("Подобрать модель без отправки") {
                do { review = try main.prepareAutoRoutedDraft(draft, optIn: optIn); notice = nil }
                catch { review = nil; notice = "Подбор недоступен. Проверь пустой чат, настройки и длину сообщения." }
            }.disabled(!main.canStageAutoRoutedDraft || !enabled ||
                       draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let review {
                Divider()
                let result = review.suggestion
                Text(workloadLabel(result.assessment.workload) + " · " + complexityLabel(result.assessment.complexity)).font(.headline)
                Text(privacyLabel(result.assessment.privacy)).font(.caption)
                if let item = result.recommendation.item {
                    Label(item.displayName, systemImage: item.candidate.isLocal ? "desktopcomputer" : "cloud")
                        .font(.headline)
                    Text(verbatim: item.candidate.id.model).font(.caption).textSelection(.enabled)
                    Text(item.candidate.isLocal ? "Локальный маршрут, без внешнего API." : "Проверенная Free-модель, предварительно подходит по бюджету личного контура.")
                        .font(.caption)
                    Text("Оценка входа: \(result.plan.inputTokens) · оценка выхода: \(result.plan.outputTokens). Реальный провайдер повторно проверяет данные и лимиты.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Начать пустой чат с выбранной моделью и подготовить черновик") {
                        do {
                            try main.stageAutoRoutedDraft(draft, optIn: optIn, reviewed: review)
                            close(); main.settings = false
                        } catch { notice = "Выбор устарел или условия изменились. Текст остаётся здесь; генерация не запускалась." }
                    }.disabled(!main.canStageAutoRoutedDraft || !enabled)
                } else {
                    Text("Нет подходящей проверенной модели. Обнови каталог или проверь локальную модель. Платная модель не будет предложена.")
                        .foregroundStyle(.orange).font(.caption)
                }
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(.orange) }
        }.padding(20)
        .onChange(of: draft) { _, _ in review = nil; notice = nil }
        .onChange(of: enabled) { _, next in review = nil; if !next { allowCloud = false } }
        .onChange(of: allowCloud) { _, _ in review = nil }
        .onDisappear { draft = ""; review = nil; enabled = false; allowCloud = false }
    }
}
