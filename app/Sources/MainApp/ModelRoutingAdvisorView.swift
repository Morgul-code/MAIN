import Foundation
import MainCore
import SwiftUI

/// The planner only inspects catalog metadata and owner-provided estimates.
@MainActor extension Client {
    func previewModelRoute(_ plan: ModelRoutePlan) -> ModelRouteRecommendation {
        // A caller cannot turn off the privacy restriction of the real app.
        let scoped = ModelRoutePlan(contour: plan.contour, workload: plan.workload,
            complexity: plan.complexity, permitCloudRecommendation: plan.permitCloudRecommendation,
            forceLocal: plan.forceLocal || confidential || inLab || workspace?.networked == true,
            inputTokens: plan.inputTokens, outputTokens: plan.outputTokens, capability: plan.capability)
        return ModelRoutingAdvisor.preview(scoped,
            inventory: ModelRoutingInventory.current(local: local, openRouter: openRouter,
                                                     complexity: scoped.complexity),
            budget: workspace?.modelBudgetState)
    }

    /// An owner button can select a fresh recommendation for an EMPTY
    /// personal conversation only. No draft transfer, model call, consent,
    /// permission change, agent launch, or paid route is performed here.
    func applyModelRoute(_ plan: ModelRoutePlan, expected: ModelRouteIdentity) throws {
        guard plan.contour == .personal, !locked, !panel.editing,
              !chat.hasDraft, chat.exchanges.isEmpty, temporaryArchive.isEmpty else { throw Failure.denied }
        let current = previewModelRoute(plan)
        guard let route = current.item?.candidate, route.id == expected else { throw Failure.denied }
        if route.isLocal {
            guard route.id.provider == ModelRoutingAdvisor.localProvider,
                  let model = LocalProvider.Model(rawValue: route.id.model),
                  local.catalogReachable, local.installed.contains(model) else { throw Failure.unsupported }
            chooseLocal(model)
            guard local.model == model, mode == .local else { throw Failure.storage }
        } else {
            guard !confidential, !inLab, workspace?.networked == false,
                  route.id.provider == ModelRoutingAdvisor.openRouterProvider,
                  route.price == .free else { throw Failure.denied }
            let old = openRouter.selectedModelID
            try openRouter.choose(route.id.model)
            if mode != .openrouter { change(to: .openrouter) }
            else if old != route.id.model { openRouterSessionChanged() }
        }
    }
}

@MainActor struct ModelRoutingAdvisorView: View {
    @Bindable var main: Client
    let close: () -> Void
    @State private var contour: IntelligenceContour = .personal
    @State private var workload: ModelWorkload = .conversation
    @State private var complexity: ModelComplexity = .simple
    @State private var cloud = false
    @State private var capability: RouteCapability = .ordinary
    @State private var context = "2000"
    @State private var output = "512"
    @State private var notice: String?

    private var forceLocal: Bool { main.confidential || main.inLab || main.workspace?.networked == true }
    private var plan: ModelRoutePlan? {
        guard let i = Int64(context), let o = Int64(output), (0...10_000_000).contains(i),
              (1...2048).contains(o) else { return nil }
        return .init(contour: contour, workload: workload, complexity: complexity,
                     permitCloudRecommendation: cloud, forceLocal: forceLocal,
                     inputTokens: i, outputTokens: o, capability: capability)
    }

    private func reason(_ recommendation: ModelRouteRecommendation) -> String {
        switch recommendation.reason {
        case .privacy: "Локальный маршрут: облако не разрешено либо выбрана память."
        case .routineLocal: "Для простой задачи экономнее использовать проверенную локальную модель."
        case .engineeringCloud: "Для сложной инженерной задачи может подойти бесплатная облачная модель; расходуется инженерный бюджет."
        case .complexCloud: "Для сложной личной задачи может подойти бесплатная облачная модель; расходуется личный бюджет."
        case .localAlternative: "Для этих условий доступна только подходящая локальная модель."
        case .cloudAlternative: "Подходящая локальная модель не подтверждена; можно выбрать проверенную бесплатную облачную."
        case nil: "Нет проверенных вариантов с заявленными возможностями, объёмом контекста и лимитом ответа."
        }
    }

    private func cloudStatus(_ status: ModelRouteCloudStatus) -> String {
        switch status {
        case .available: "Облако: в каталоге и предварительно укладывается в бюджет."
        case .localOnly: "Облако: исключено условиями приватности."
        case .noVerifiedCatalog: "Облако: нет проверенного свежего бесплатного каталога. Проверь OpenRouter в настройках."
        case .noBudget: "Облако: нет доступных настроек бюджета."
        case .budgetDenied: "Облако: бюджет контура отключён, исчерпан или обнаружена ошибка учёта."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Подбор модели", systemImage: "point.3.connected.trianglepath.dotted").font(.title2.bold())
            Text("Советник работает без отправки текста, без чтения памяти и без вызовов моделей. Использует каталог MAIN, установленный локальный набор и текущий бюджет.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Контур", selection: $contour) {
                Text("Личный помощник").tag(IntelligenceContour.personal)
                Text("Инженерный агент").tag(IntelligenceContour.engineering)
            }.pickerStyle(.segmented)
            Picker("Назначение", selection: $workload) {
                Text("Беседа").tag(ModelWorkload.conversation)
                Text("Личная память").tag(ModelWorkload.memory)
                Text("Планирование").tag(ModelWorkload.planning)
                Text("Анализ").tag(ModelWorkload.analysis)
                Text("Написание кода").tag(ModelWorkload.coding)
                Text("Тестирование").tag(ModelWorkload.testing)
            }
            Picker("Сложность", selection: $complexity) {
                Text("Простая").tag(ModelComplexity.simple)
                Text("Средняя").tag(ModelComplexity.moderate)
                Text("Сложная").tag(ModelComplexity.difficult)
            }.pickerStyle(.segmented)
            Picker("Что требуется", selection: $capability) {
                Text("Потоковый текст").tag(RouteCapability.ordinary)
                Text("Tool Calling · предложение").tag(RouteCapability.toolProposal)
                Text("Изображения").tag(RouteCapability.image)
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Входные токены (оценка)").font(.caption)
                    TextField("2000", text: $context).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Лимит токенов ответа").font(.caption)
                    TextField("512", text: $output).textFieldStyle(.roundedBorder)
                }
            }
            Text("Учитывай системный промпт и контекст. Это предварительная оценка, а не точная токенизация; перед генерацией провайдер повторно проверит бюджет.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Учитывать бесплатное облако для неперсональной задачи", isOn: $cloud)
                .disabled(forceLocal || workload == .memory)
            Text("Это разрешение только на рекомендацию. Текст отправляется отдельным действием в выбранном чате.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            if let plan {
                let recommendation = main.previewModelRoute(plan)
                Text(cloudStatus(recommendation.cloudStatus)).font(.caption)
                if let item = recommendation.item {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(item.displayName, systemImage: item.candidate.isLocal ? "desktopcomputer" : "cloud").font(.headline)
                        Text(verbatim: item.candidate.id.model).font(.caption).textSelection(.enabled)
                        Text(reason(recommendation)).font(.callout)
                        Text("Доступный контекст MAIN: \(item.candidate.contextLimit ?? 0) · максимум ответа: \(item.outputLimit) · подходящих вариантов: \(recommendation.numberOfEligibleModels)")
                            .font(.caption)
                        Text(item.candidate.isLocal ? "Стоимость API: $0 · локально" : "Ожидаемая стоимость API: $0 · Free · внешние квоты не гарантированы")
                            .font(.caption)
                        Text("Совет основан на доступности и возможностях, не на измеренном качестве ответа. Текстовая модель может писать код, но его правильность нужно проверять.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    if contour == .personal {
                        Button("Выбрать модель для пустого текущего чата") {
                            do {
                                try main.applyModelRoute(plan, expected: item.candidate.id)
                                close()
                            } catch { notice = "Выбор не подтверждён: рекомендация устарела, чат занят или настройки недоступны. Генерация не запускалась." }
                        }.disabled(main.locked || main.chat.hasDraft || !main.chat.exchanges.isEmpty || !main.temporaryArchive.isEmpty)
                        Text("Переключение доступно только без текущих сообщений, черновика и временно отложенных чатов. Советник не переносит историю. Смена модели использует обычный механизм MAIN.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Открыть рабочую пару") {
                            guard !main.locked else { return }
                            close(); main.settings = false; main.openWorkPair()
                        }.disabled(forceLocal || main.locked)
                        Text("Выбери рекомендованную модель в нужной панели и проверь её собственный каталог или локальный сервер. Ключ, история и согласие из личного чата не переносятся.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Label(reason(recommendation), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                    Text("Можно проверить установленную локальную модель, обновить бесплатный каталог, изменить заявленные возможности или уменьшить оценку контекста. Платная модель не будет предложена.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Укажи вход от 0 до 10 000 000 токенов и лимит ответа от 1 до 2 048.").foregroundStyle(.orange)
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(.orange) }
        }.padding(20)
    }
}
