import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class ExtensibleFixtureAdapter: DescribedModelProvider {
    let descriptorID: ModelRouteIdentity
    let capabilities = Capabilities(mode: .local, model: "Synthetic adapter", problem: nil)
    var requests: [[Turn]] = []
    init(_ provider: String, _ model: String) {
        descriptorID = .init(provider: provider, model: model)
    }
    var modelDescriptor: ModelProviderDescriptor? {
        .init(id: descriptorID, title: capabilities.model, mode: .local,
              ready: true, capabilities: [.text])
    }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests.append(messages)
        emit("Synthetic reply")
    }
}

@MainActor struct ModelProviderDescriptorTests {
    private func ready(_ http: StubHTTP) async throws -> PlanProvider {
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.enqueue(["models": [
            ["slug": "gpt-6.3-astra", "display_name": "Astra", "visibility": "list"],
            ["slug": "synthetic-unknown", "display_name": "Astra", "visibility": "list"],
            ["slug": "gpt-6.2-sol", "display_name": "Sol", "visibility": "list"]
        ]])
        try await plan.loadModels()
        http.linesToSend = [
            #"data: {"type":"response.output_text.delta","delta":"Синтетический ответ."}"#,
            #"data: {"type":"response.completed","response":{"usage":{"total_tokens":19}}}"#
        ]
        return plan
    }

    private func body(_ http: StubHTTP) throws -> [String: Any] {
        let data = try #require(http.sent.last?.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func registryResolvesExactAdapterWithoutRequestAndRejectsDuplicate() async throws {
        let first = ExtensibleFixtureAdapter("synthetic-one", "same")
        let second = ExtensibleFixtureAdapter("synthetic-two", "same")
        let registry = ModelProviderRegistry(adapters: [first, second])
        #expect(registry.descriptors.count == 2)
        let chosen = try #require(registry.resolve(second.descriptorID))
        #expect(first.requests.isEmpty && second.requests.isEmpty)
        let dialogue = Dialogue(chosen)
        dialogue.draft = "Synthetic generic question"
        await dialogue.send()?.value
        #expect(first.requests.isEmpty && second.requests.count == 1)
        #expect(dialogue.exchanges.last?.answer == "Synthetic reply")
        let duplicate = ModelProviderRegistry(adapters: [first, ExtensibleFixtureAdapter("synthetic-one", "same")])
        #expect(duplicate.descriptors.isEmpty && duplicate.resolve(first.descriptorID) == nil)
        #expect(registry.resolve(.init(provider: "unknown", model: "same")) == nil)
        #expect(throws: Failure.unsupported) { try chosen.setReasoningEffort(.high) }
    }

    @Test func adaptersReflectActualTransportAndToolOnlyCatalogue() async throws {
        let local = LocalProvider(endpoint: LocalProvider.origin, http: StubHTTP())
        let gemini = GeminiChatProvider(probe: GeminiProbe(http: StubHTTP()))
        let plan = try await ready(StubHTTP())
        let transport = StubHTTP(), router = OpenRouterProvider(http: transport)
        try router.configure(key: "synthetic-router-key")
        try transport.enqueue(["data": ["label": "synthetic"]])
        try transport.enqueue(["data": [[
            "id": "test/tool:free", "name": "Tool only", "context_length": 8192,
            "pricing": ["prompt": "0", "completion": "0"],
            "supported_parameters": ["tools", "tool_choice"],
            "description": "Never generates text or content; only returns the tool call"
        ]]])
        try await router.refreshCatalog()
        try router.choose("test/tool:free")
        let registry = ModelProviderRegistry(adapters: [local, gemini, plan, router])
        #expect(registry.descriptors.count == 4)
        #expect(local.modelDescriptor?.capabilities.contains(.streaming) == true)
        #expect(gemini.modelDescriptor?.capabilities.contains(.streaming) == false)
        #expect(gemini.modelDescriptor?.capabilities.contains(.images) == true)
        let descriptor = try #require(router.modelDescriptor)
        #expect(descriptor.capabilities == [.tools] && descriptor.toolInteraction == .reviewedProposal)
        #expect(descriptor.reasoningEfforts == [.providerDefault])
        #expect(ModelRoutingInventory.current(local: nil, openRouter: router, complexity: .simple).first?.candidate.capabilities == [.tools])
        #expect(registry.resolve(local.modelDescriptor!.id) == nil)
        #expect(registry.resolve(local.modelDescriptor!.id, requireReady: false) === local)
        #expect(transport.sent.count == 2)
    }

    @Test func exactDocumentedPlanEffortReachesOrdinaryDialogueOnly() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        let provider: any DescribedModelProvider = plan
        let info = try #require(provider.modelDescriptor)
        #expect(info.reasoningEfforts == ModelReasoningEffort.allCases)
        #expect(info.toolInteraction == .reviewedProposal)
        let chat = Dialogue(provider)
        chat.draft = "Что такое синтетический полимер?"
        await chat.send()?.value
        #expect(try body(http)["reasoning"] == nil)
        try provider.setReasoningEffort(.high)
        #expect(http.sent.count == 2)
        chat.draft = "Поясни синтетический пример."
        await chat.send()?.value
        let request = try body(http)
        #expect((request["reasoning"] as? [String: String]) == ["effort": "high"])
        #expect(request["max_output_tokens"] as? Int == 16_384)
        #expect(request["model"] as? String == "gpt-6.3-astra")
        #expect(request["stream"] as? Bool == true && request["store"] as? Bool == false)
        #expect(request["tools"] == nil && http.sent.last?.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(chat.exchanges.last?.state == .complete)
        _ = try await plan.proposeAgentMission("Синтетическое упражнение", confirmedNonPersonal: true)
        #expect(try body(http)["reasoning"] == nil)
        #expect(http.sent.count == 4)
    }

    @Test func selectionInvalidatesReviewAndResetsOnModelOrCatalogueChange() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        let chat = Dialogue(plan)
        let profile = UUID()
        let scope = try #require(chat.reviewedContextScope(profile: profile))
        try plan.setReasoningEffort(.medium)
        #expect(chat.reviewedContextScope(profile: profile) != scope)
        let preview = try ReviewedContextHandoff.prepare(scope: scope, query: "", selected: [], visible: [],
            summary: "Synthetic", question: "Synthetic question", generation: 0, now: Date())
        #expect(throws: ReviewedContextError.stale) {
            try chat.stageReviewedContext(preview, ownerConfirmed: true, current: { true })
        }
        let unknown = try #require(plan.models.first(where: { $0.slug == "synthetic-unknown" }))
        plan.choose(unknown)
        #expect(plan.reasoningEffort == .providerDefault)
        #expect(plan.modelDescriptor?.reasoningEfforts == [.providerDefault])
        #expect(throws: Failure.unsupported) { try plan.setReasoningEffort(.max) }
        #expect(http.sent.count == 1)
        let next = try #require(plan.models.first(where: { $0.slug == "gpt-6.2-sol" }))
        plan.choose(next)
        try plan.setReasoningEffort(.xhigh)
        try http.catalog()
        try await plan.loadModels()
        #expect(plan.reasoningEffort == .providerDefault && plan.modelDescriptor?.reasoningEfforts == [.providerDefault])
        plan.allowIncludedUsage(false)
        #expect(plan.modelDescriptor == nil)
        #expect(throws: Failure.unsupported) { try plan.setReasoningEffort(.high) }
        #expect(http.sent.count == 2)
    }

    @Test func changingEffortDuringSchedulingDoesNotReplayARequest() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        let chat = Dialogue(plan)
        chat.draft = "Синтетический вопрос."
        let sending = try #require(chat.send())
        try plan.setReasoningEffort(.high)
        await sending.value
        #expect(http.sent.count == 1 && chat.exchanges.last?.state == .failed(.identity))
        #expect(chat.draft == "Синтетический вопрос.")
        // The retry must be explicit, not performed by the adapter.
        await chat.send()?.value
        #expect(http.sent.count == 2 && chat.exchanges.last?.state == .complete)
        #expect((try body(http)["reasoning"] as? [String: String]) == ["effort": "high"])
    }

    @Test func unsupportedProviderErrorDoesNotRetryOrSwapModel() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        try plan.setReasoningEffort(.max)
        http.linesToSend = [#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_unsupported_capability"}}}"#]
        let chat = Dialogue(plan)
        chat.draft = "Синтетический пример."
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .failed(.unsupported))
        #expect(chat.draft == "Синтетический пример.")
        #expect(plan.reasoningEffort == .max && plan.selectedModel?.slug == "gpt-6.3-astra")
        #expect(http.sent.count == 2)
    }
}
