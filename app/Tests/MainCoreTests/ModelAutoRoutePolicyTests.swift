import Foundation
import Testing
@testable import MainCore

struct ModelAutoRoutePolicyTests {
    private func item(_ name: String, local: Bool, price: ModelPrice? = nil,
                      available: Bool = true, context: Int64 = 32768) -> ModelRouteInventoryItem {
        .init(candidate: .init(id: .init(provider: local ? ModelRoutingAdvisor.localProvider :
            ModelRoutingAdvisor.openRouterProvider, model: name), isLocal: local, available: available,
            capabilities: [.text, .streaming, .code], contextLimit: context,
            price: price ?? (local ? .onDevice : .free)),
            displayName: name, outputLimit: local ? 512 : 2048)
    }
    private let cloudOptIn = AutoRouteOptIn(enabled: true, ownerAllowsNonPersonalFreeCloud: true)

    @Test func classifierConservativelyRecognizesPublicTechnicalWorkAndProtectsUnknowns() throws {
        let coding = try #require(ModelAutoRouteClassifier.classify("Напиши алгоритм бинарного поиска на JavaScript"))
        #expect(coding.workload == .coding && coding.complexity == .moderate && coding.privacy == .genericCandidate)
        let architecture = try #require(ModelAutoRouteClassifier.classify("Спроектируй архитектуру очереди RabbitMQ и опиши транзакционную гарантию"))
        #expect(architecture.complexity == .difficult && architecture.privacy == .genericCandidate)
        #expect(ModelAutoRouteClassifier.classify("Что ты помнишь обо мне?")?.workload == .memory)
        let protected = [
            "Напиши код для моего проекта", "Объясни алгоритм для меня", "Объясни SQL, API-key: secret",
            "Explain Python for my project", "Сравни JSON для person" + "@" + "example.com",
            "Напиши алгоритм для /Users/" + "user/private/file", "Объясни JS по https://example.com/resource",
            "Что я должен сделать сегодня?", "Создай задачу позвонить", "Объясни JS только локально",
            "Опиши состояние здоровья", "Объясни SQL для Иван Иванов", "Напиши код для контакта клиента"
        ]
        for q in protected {
            #expect(ModelAutoRouteClassifier.classify(q)?.privacy == .protected, Comment(rawValue: q))
        }
        #expect(ModelAutoRouteClassifier.classify("Расскажи интересное")?.privacy == .unclassified)
        #expect(ModelAutoRouteClassifier.classify("Объясни SQL:\nSELECT * FROM table")?.privacy == .unclassified)
        #expect(ModelAutoRouteClassifier.classify("Объясни код {abc}")?.privacy == .unclassified)
        #expect(ModelAutoRouteClassifier.classify("Объясни SQL", protectedByHost: true)?.privacy == .protected)
        #expect(ModelAutoRouteClassifier.classify("") == nil)
        #expect(ModelAutoRouteClassifier.classify(String(repeating: "a", count: 4001)) == nil)
        #expect(ModelAutoRouteClassifier.classify("bad\u{0001}input") == nil)
    }

    @Test func autoOptInIsNecessaryAndCloudPermissionNeverOverridesProtection() throws {
        let inventory = [item("local", local: true, context: 4096), item("free", local: false)]
        let assessment = try #require(ModelAutoRouteClassifier.classify("Спроектируй архитектуру RabbitMQ"))
        let budget = ModelBudgetState()
        #expect(ModelAutoRoutePolicy.suggest(assessment: assessment, optIn: .init(), forceLocal: false,
            personaBytes: 7000, inventory: inventory, budget: budget) == nil)
        let local = try #require(ModelAutoRoutePolicy.suggest(assessment: assessment,
            optIn: .init(enabled: true), forceLocal: false, personaBytes: 7000, inventory: inventory, budget: budget))
        #expect(local.recommendation.item?.candidate.isLocal == true)
        let free = try #require(ModelAutoRoutePolicy.suggest(assessment: assessment, optIn: cloudOptIn,
            forceLocal: false, personaBytes: 7000, inventory: inventory, budget: budget))
        #expect(free.recommendation.item?.candidate.id.model == "free" && free.plan.contour == .personal)
        #expect(free.plan.outputTokens == 2048 && free.plan.inputTokens > 7000)
        let forced = ModelAutoRoutePolicy.suggest(assessment: assessment, optIn: cloudOptIn,
            forceLocal: true, personaBytes: 7000, inventory: inventory, budget: budget)
        #expect(forced?.recommendation.item?.candidate.isLocal == true)
        let privateRequest = try #require(ModelAutoRouteClassifier.classify("Спроектируй архитектуру моего проекта JavaScript"))
        let rejected = ModelAutoRoutePolicy.suggest(assessment: privateRequest, optIn: cloudOptIn,
            forceLocal: false, personaBytes: 7000, inventory: [inventory[1]], budget: budget)
        #expect(rejected?.recommendation.item == nil)
        #expect(budget.ledger.totals(contour: .personal, at: Date()).requests == 0)
    }

    @Test func routineStaysLocalAndUnavailableCloudCannotUsePaidOrEngineeringQuota() throws {
        let inventory = [item("local", local: true, context: 4096), item("free", local: false),
                         item("paid", local: false, price: .metered(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1))]
        let simple = try #require(ModelAutoRouteClassifier.classify("2 + 2"))
        #expect(ModelAutoRoutePolicy.suggest(assessment: simple, optIn: cloudOptIn, forceLocal: false,
            personaBytes: 7000, inventory: inventory, budget: .init())?.recommendation.item?.candidate.isLocal == true)
        let complex = try #require(ModelAutoRouteClassifier.classify("Спроектируй архитектуру RabbitMQ"))
        var budget = ModelBudgetState()
        let zero = ModelBudgetCap(requests: 0, tokens: 100_000, costMicros: 0)
        try budget.setPolicy(.init(cloudEnabled: true, limits: .init(daily: zero, monthly: zero)), contour: .personal)
        try budget.setPolicy(.personal, contour: .engineering)
        #expect(ModelAutoRoutePolicy.suggest(assessment: complex, optIn: cloudOptIn, forceLocal: false,
            personaBytes: 7000, inventory: Array(inventory.dropFirst()), budget: budget)?.recommendation.item == nil)
        #expect(ModelAutoRoutePolicy.suggest(assessment: complex, optIn: cloudOptIn, forceLocal: false,
            personaBytes: 7000, inventory: inventory, budget: budget)?.recommendation.item?.candidate.isLocal == true)
        #expect(budget.ledger.totals(contour: .engineering, at: Date()).requests == 0)
    }
}
