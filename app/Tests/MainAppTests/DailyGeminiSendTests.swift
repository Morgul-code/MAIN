import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

@MainActor private final class DailyGeminiTransport: Transport {
    private(set) var requests: [URLRequest] = []
    var resultText = "Synthetic answer."

    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let content: [String: Any] = ["role": "model", "parts": [["text": resultText]]]
        let candidate: [String: Any] = ["finishReason": "STOP", "content": content]
        let result: [String: Any] = ["modelVersion": "gemini-3.5-flash-lite", "candidates": [candidate]]
        return Reply(status: 200, body: try JSONSerialization.data(withJSONObject: result))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

private actor DailyGeminiOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct DailyGeminiSendTests {
    @Test func savedGeminiTariffRestoresAcrossProviderSwitchAndClientReopenWithoutDispatch() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-gemini-consent-" + UUID().uuidString)
        let namespace = ProfileNamespace(directory: root.appendingPathComponent("profile"))
        let vault = GeminiKeychain(namespace: namespace)
        defer { try? vault.erase(); try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = DailyGeminiOfflineServer()
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider, profileNamespace: namespace)
        main.workspace = try Workspace(directory: root.appendingPathComponent("client"), keys: keys, server: server)
        let key = "fixture-" + UUID().uuidString
        try main.configureGeminiCredential(key, save: true)
        #expect(main.geminiSavedKeyLoaded && !provider.confirmed)
        main.setGeminiFree(true)
        #expect(provider.confirmed && main.workspace?.geminiLoadSavedKey == true)
        main.apply(.gemini)
        main.setGeminiModel(.flash)
        #expect(provider.confirmed && provider.model == .flash)
        main.apply(.demo)
        main.apply(.gemini)
        #expect(provider.confirmed && transport.requests.isEmpty)

        let otherTransport = DailyGeminiTransport()
        let otherProvider = GeminiChatProvider(probe: GeminiProbe(http: otherTransport))
        let reopened = Client(gemini: otherProvider, profileNamespace: namespace)
        reopened.workspace = try Workspace(directory: root.appendingPathComponent("client"), keys: keys, server: server)
        reopened.apply(.gemini)
        #expect(reopened.geminiSavedKeyLoaded && otherProvider.confirmed && otherTransport.requests.isEmpty)
        reopened.setGeminiFree(false)
        #expect(!otherProvider.confirmed)
        #expect(try vault.loadCredential()?.freeTierConfirmed == false)
        try reopened.configureGeminiCredential("fixture-" + UUID().uuidString, save: false)
        #expect(!reopened.geminiSavedKeyLoaded && !otherProvider.confirmed)
        reopened.setGeminiFree(true)
        #expect(otherProvider.confirmed)
        #expect(try vault.loadCredential()?.freeTierConfirmed == false)
        try reopened.clearGeminiCredential()
        #expect(!otherProvider.hasKey && !reopened.geminiSavedKeyLoaded)
        #expect(try vault.load() == nil)
        #expect(otherTransport.requests.isEmpty)
    }

    @Test func explicitCloudEditRunsOnlyAfterLocalReviewAndNeverReturnsPrivateRecords() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-cloud-edit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-" + UUID().uuidString)
        provider.allowFree(true); main.chat.reset(to: provider)
        var task = Draft("Проверить синтетический эскиз", kind: .task)
        task.sensitivity = .device; task.localContext = true
        let card = try space.propose(.init(.createTask, data: task))
        _ = try await space.confirm(card)
        var hidden = Draft("Синтетический невидимый контроль", kind: .task)
        hidden.sensitivity = .device
        let otherCard = try space.propose(.init(.createTask, data: hidden))
        _ = try await space.confirm(otherCard)
        let other = try #require(space.record(otherCard.operation.target))
        let id = try space.createProject(title: "Керамика", goal: "Внутренний синтетический контекст", confidential: false)

        // Real Client composer, mocked remote transport, real Workspace
        // mutation and receipt only after the actual inline review button.
        func propose(_ goal: String, reply: String) async throws -> AgentLoopStep {
            let previous = transport.requests.count
            transport.resultText = reply
            main.chat.draft = "Облачный агент: " + goal
            main.submit()
            let preview = try #require(main.remoteAgentPreview)
            #expect(transport.requests.count == previous)
            main.approveRemoteAgentGoal(preview)
            _ = try #require(main.agentChatTask)
            let deadline = ContinuousClock.now + .seconds(3)
            while main.agentExistingReview.step == nil && main.agentChatTask != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let step = try #require(main.agentExistingReview.step)
            #expect(transport.requests.count == previous + 1)
            let payload = try #require(transport.requests.last?.httpBody)
            let raw = String(decoding: payload, as: UTF8.self)
            #expect(!raw.contains(hidden.text) && !raw.contains("Внутренний синтетический контекст"))
            return step
        }
        func approve(_ step: AgentLoopStep) async throws {
            let candidate = try #require(main.agentExistingReview.candidates.first(where: { $0.status == .selectable }))
            let work = try #require(main.agentChatTask)
            main.agentExistingReview.resolve(candidate.selection, expected: step.key)
            await work.value
            #expect(main.agentChatTask == nil && main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 1") == true)
        }

        let rename = try await propose("Переименуй задачу «Проверить синтетический эскиз» в «Проверить макет»",
             reply: #"{"tool":"rename_task","title":"Проверить синтетический эскиз","value":"Проверить макет"}"#)
        #expect(space.record(card.operation.target)?.current?.text == task.text)
        try await approve(rename)
        #expect(space.record(card.operation.target)?.current?.text == "Проверить макет" && space.record(other.id) == other)
        let add = try await propose("Добавь шаг «Эскиз» в проект «Керамика»",
             reply: #"{"tool":"add_project_step","title":"Керамика","value":"Эскиз"}"#)
        #expect(space.projects(confidential: false).first(where: { $0.id == id })?.steps.isEmpty == true)
        try await approve(add)
        let saved = try #require(space.projects(confidential: false).first(where: { $0.id == id })?.steps.first)
        #expect(saved.title == "Эскиз" && !saved.done)
        let complete = try await propose("Заверши шаг «Эскиз» в проекте «Керамика»",
             reply: #"{"tool":"complete_project_step","title":"Керамика","value":"Эскиз"}"#)
        #expect(space.projects(confidential: false).first(where: { $0.id == id })?.steps.first == saved)
        try await approve(complete)
        let completed = try #require(space.projects(confidential: false).first(where: { $0.id == id })?.steps.first)
        #expect(completed.id == saved.id && completed.done && transport.requests.count == 3)
    }

    @Test func appCapabilityQuestionsUseActualLocalGrantsWithoutGemini() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-capabilities-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Ты научился обращаться к приложению"
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true && main.chat.exchanges.last?.answer.contains("Могу создавать локальные задачи") == true)
        main.chat.draft = "Я разрешил тебе доступ к файлам оно проверь ты можешь изменять задачи"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("Нет произвольного доступа к диску") == true && transport.requests.isEmpty)
        var grants = space.grants; grants.tasks = false; try space.allow(grants)
        main.chat.draft = "Ты можешь изменять задачи?"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("Доступ к задачам сейчас недоступен") == true)
        #expect(transport.requests.isEmpty)
    }

    @Test func multiStepAgentMissionIsLocalReviewNotProviderRequest() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-agent-routing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        let input = "Создай задачу проверить синтетический макет и создай задачу подготовить синтетическую схему"
        main.chat.draft = input
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.agentMissionRequest?.goal == input && main.chat.draft.isEmpty)
        #expect(transport.requests.isEmpty && space.records.isEmpty && main.chat.exchanges.isEmpty)
        main.agentMissionRequest = nil
        main.chat.draft = "/агент token: fixture_secret_value"
        main.submit()
        #expect(main.agentMissionRequest == nil && transport.requests.isEmpty)
    }

    @Test func explicitServiceReadIsReservedBeforeGemini() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-agent-service-routing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Покажи задачи из Todoist"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.agentServiceReadRequest?.source == .todoist)
        #expect(main.agentServiceReadRequest?.explicitOwnerCommand == true)
        #expect(main.chat.draft.isEmpty && transport.requests.isEmpty && space.records.isEmpty)
    }

    @Test func workspaceNavigationAndThoughtCaptureNeverSendRemote() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-navigation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "/сегодня"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.libraryOpen && main.panel.section == .today && main.chat.draft.isEmpty)
        main.chat.draft = "Открой почту"
        main.submit()
        #expect(main.gmailDirectOpen && main.chat.exchanges.isEmpty)
        main.gmailDirectOpen = false
        main.chat.draft = "Запиши в инбокс мыслей: подготовить синтетический макет"
        main.submit()
        #expect(main.thoughtInboxRequest?.text == "подготовить синтетический макет")
        #expect(space.records.isEmpty && space.approval == nil && transport.requests.isEmpty)
        #expect(main.chat.exchanges.isEmpty && main.chat.draft.isEmpty)
        main.thoughtInboxRequest = nil
        main.confidential = true
        main.chat.draft = "/почта"
        main.submit()
        #expect(!main.gmailDirectOpen && main.chat.draft == "/почта" && transport.requests.isEmpty)
    }

    @Test func ordinarySendNeverRequestsLegacyPerMessageReview() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-gemini-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try space.setGeminiPreviewEverySend(true) // old profile prior to UX change
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Explain a fictional moon."
        #expect(!main.canSubmit)
        main.submit()
        #expect(transport.requests.isEmpty)
        provider.allowFree(true)
        for question in ["Explain a fictional moon.", "What color is it?", "Imagine a crater."] {
            main.chat.draft = question
            #expect(main.canSubmit)
            main.submit()
            #expect(main.geminiApproval == nil)
            let deadline = ContinuousClock.now + .seconds(3)
            while main.chat.streaming && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!main.chat.streaming)
            #expect(main.chat.exchanges.last?.state == .complete)
        }
        #expect(transport.requests.count == 3 && provider.confirmed)
        main.chat.draft = "Preview only."
        main.previewGeminiDraft()
        #expect(main.geminiApproval?.prompt.contains("Preview only.") == true)
        main.cancelGeminiApproval()
        #expect(main.geminiApproval == nil && transport.requests.count == 3)
        provider.allowFree(false)
        main.submit()
        #expect(transport.requests.count == 3)
    }
    @Test func explicitSpokenPlanReachesLocalApprovalWithoutGemini() async throws {
        let transport = DailyGeminiTransport()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-gemini-plan-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        // No network or provider consent is necessary for a local plan.
        main.chat.draft = "Слушай завтра мне надо проверить макет, добавь это в план на завтра"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        let approval = try #require(space.approval)
        #expect(main.confirming && main.geminiApproval == nil && transport.requests.isEmpty)
        #expect(approval.operation.data?.text == "проверить макет")
        #expect(space.records.isEmpty && space.queue.isEmpty)
        main.cancelProposal()
        #expect(space.approval == nil && space.records.isEmpty && space.queue.isEmpty)
        #expect(transport.requests.isEmpty)
    }

    @Test func modelProposedActionThenLocalReceiptAndMemoryNeverEnterCloudContext() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-gemini-action-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        var saved = Draft("Синтетический проект Альфа")
        saved.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.remember, data: saved)))
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "/поиск проект Альфа"
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true && main.chat.exchanges.last?.sources.count == 1)
        let source = try #require(main.chat.exchanges.last?.sources.first)
        #expect(space.recordForSource(source, mode: .gemini, audience: nil)?.current?.text == saved.text)
        #expect(transport.requests.isEmpty)
        main.chat.draft = "Сможешь сохранить в памяти, что я предпочитаю короткие встречи?"
        main.submit()
        let memory = try #require(space.approval)
        #expect(memory.operation.data?.sensitivity == .device && transport.requests.isEmpty)
        await main.commit(memory)
        #expect(space.records.count == 2 && space.queue.isEmpty &&
                main.chat.exchanges.last?.receipt?.delivery == .device)
        provider.allowFree(true)
        transport.resultText = #"{"action":"create_task","title":"проверить чертёж","date":"завтра","replacement":"","duration":""}"#
        main.chat.draft = "Слушай давай добавим мне в список дел проверить чертёж завтра"
        main.submit()
        let deadline = ContinuousClock.now + .seconds(3)
        while main.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!main.busy)
        let proposal = try #require(space.approval)
        #expect(main.confirming && proposal.operation.data?.text == "проверить чертёж")
        #expect(space.records.count == 2 && transport.requests.count == 1)
        let request = try #require(transport.requests.first?.httpBody)
        #expect(!String(decoding: request, as: UTF8.self).contains("Альфа"))
        await main.commit(proposal)
        // The synthetic server is offline; only a pending queue entry is
        // permitted, not a fictional confirmed receipt.
        #expect(space.queue.count == 1 && main.chat.exchanges.last?.answer.contains("Исполнение не подтверждено") == true)
        transport.resultText = "Synthetic answer."
        main.chat.draft = "Explain a fictional moon."
        main.submit()
        let after = ContinuousClock.now + .seconds(3)
        while main.chat.streaming && ContinuousClock.now < after { try await Task.sleep(for: .milliseconds(5)) }
        let ordinary = try #require(transport.requests.last?.httpBody)
        #expect(transport.requests.count == 2)
        #expect(!String(decoding: ordinary, as: UTF8.self).contains("Альфа"))
        #expect(!String(decoding: ordinary, as: UTF8.self).contains("чертёж"))
    }

    @Test func attachmentsCannotBecomeActionsOrAutomaticMemory() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-gemini-attachment-action-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try space.setAutoRememberOrdinary(true)
        try provider.configure(key: "fixture-credential")
        provider.allowFree(true)
        main.chat.reset(to: provider)
        let doc = try Attachment.decode(Data("Синтетический документ.".utf8), name: "fixture.md")
        main.chat.attachments = [doc]
        for question in ["Сможешь добавить в список дел проверить чертёж завтра?", "/день",
                         "/поиск проект", "Сможешь сохранить в памяти, что я предпочитаю короткие встречи?"] {
            main.chat.draft = question
            #expect(main.fileIssue == .command && !main.canSubmit)
            main.submit()
            #expect(main.chat.attachments == [doc] && main.chat.draft == question && transport.requests.isEmpty)
        }
        // A deliberate ordinary multimodal turn is permitted, while the
        // attachment-bearing exchange cannot trigger auto-memory.
        main.chat.draft = "Я предпочитаю короткие встречи"
        #expect(main.fileIssue == nil && main.canSubmit)
        main.submit()
        let deadline = ContinuousClock.now + .seconds(3)
        while main.chat.streaming && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!main.chat.streaming)
        try await Task.sleep(for: .milliseconds(20))
        #expect(transport.requests.count == 1 && space.records.isEmpty && space.approval == nil)
        #expect(main.chat.exchanges.last?.attachments.count == 1 && main.chat.exchanges.last?.automaticallyRemembered == false)
        let data = try #require(transport.requests.last?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["responseJsonSchema"] == nil)
        #expect(String(decoding: data, as: UTF8.self).contains("Синтетический документ"))
    }

    @Test func explicitFutureFactUsesOptInAndGenuineLocalReceipt() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-explicit-fact-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        main.chat.reset(to: provider)
        try space.setAutoRememberOrdinary(false)
        let phrase = "Ну вот пусть как факт будет что после отпуска я буду заниматься языком в 8 вечера"
        main.chat.draft = phrase
        main.submit()
        #expect(space.approval != nil && space.records.isEmpty && transport.requests.isEmpty)
        main.cancelProposal()
        try space.setAutoRememberOrdinary(true)
        main.chat.draft = phrase
        main.submit()
        #expect(space.records.count == 1 && space.queue.isEmpty && space.approval == nil && transport.requests.isEmpty)
        let row = try #require(space.records.first)
        #expect(row.current?.text == "после отпуска я буду заниматься языком в 8 вечера")
        #expect(row.current?.sensitivity == .device && row.current?.confidence == .reported)
        #expect(main.chat.exchanges.last?.receipt?.target == row.id && main.chat.exchanges.last?.receipt?.delivery == .device)
        main.chat.draft = "/сверить " + Intent.reference(row)
        main.submit()
        #expect(main.chat.exchanges.last?.sources.first?.id == row.id && transport.requests.isEmpty)
    }

    @Test func ownerReadsActualWorkspaceAndHelpStaysOutOfChat() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-local-query-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        var task = Draft("Синтетическая задача с локальной записью", kind: .task)
        task.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.createTask, data: task)))
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Ну попробуй мои задачи посмотреть что там видно"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains(task.text) == true)
        #expect(main.chat.exchanges.last?.localOperation == true && transport.requests.isEmpty)
        #expect(main.chat.ordinaryContext().isEmpty && space.records.count == 1)

        let before = main.chat.exchanges.count
        main.chat.draft = "/помощь"
        #expect(main.canSubmit)
        main.submit()
        #expect(main.commandHelpOpen && main.chat.draft.isEmpty)
        #expect(main.chat.exchanges.count == before && transport.requests.isEmpty)
        main.commandHelpOpen = false
        main.chat.draft = "Несохранённый черновик"
        main.showCommandHelp()
        #expect(main.commandHelpOpen && main.chat.draft == "Несохранённый черновик")
        #expect(main.chat.exchanges.count == before && transport.requests.isEmpty)
        main.commandHelpOpen = false

        var grants = space.grants; grants.tasks = false
        try space.allow(grants)
        main.chat.draft = "Покажи просроченные задачи"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("недоступны") == true)
        #expect(main.chat.exchanges.last?.answer.contains(task.text) == false && transport.requests.isEmpty)
        #expect(main.chat.ordinaryContext().isEmpty)
        main.chat.draft = "Мои задачи"
        main.chat.attachments = [try Attachment.decode(Data("fixture".utf8), name: "fixture.md")]
        #expect(main.fileIssue == .command && !main.canSubmit)
        #expect(transport.requests.isEmpty)
    }

    @Test func broadMemoryConsultUsesLocalSourcesBeforeProvider() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-local-memory-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        var fact = Draft("Синтетическая запись памяти")
        fact.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.remember, data: fact)))
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Можешь к памяти обратиться?"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains(fact.text) == true)
        #expect(main.chat.exchanges.last?.localOperation == true && transport.requests.isEmpty)
        #expect(main.chat.exchanges.last?.sources.count == 1 && main.chat.ordinaryContext().isEmpty)
        var grants = space.grants; grants.memory = false
        try space.allow(grants)
        main.chat.draft = "Обратись к памяти"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("недоступна") == true)
        #expect(main.chat.exchanges.last?.answer.contains(fact.text) == false && transport.requests.isEmpty)
    }

    @Test func malformedTodoistCommandStaysRedactedAndLocal() throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Добавь задачу в Todoist: токен synthetic-secret-fixture"
        #expect(main.canSubmit)
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true && transport.requests.isEmpty)
        #expect(main.chat.exchanges.last?.prompt == "Команда Todoist (не отправлена)")
        #expect(!main.chat.transcript.contains("synthetic-secret-fixture") && main.chat.ordinaryContext().isEmpty)
    }

    @Test func ordinaryNavigationTemporarilyParksDraftWithoutConfirmationOrNetwork() throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-navigation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Synthetic unsent draft one"
        let first = main.chat.conversationID
        main.switchChat()
        #expect(!main.newChat && main.chat.conversationID != first && !main.chat.hasDraft)
        #expect(main.temporaryArchive.first?.id == first && main.actionMessage == nil)
        main.chat.draft = "Synthetic draft two"
        let second = main.chat.conversationID
        main.switchChat(to: first)
        #expect(!main.newChat && main.chat.conversationID == first && main.chat.draft == "Synthetic unsent draft one")
        #expect(main.temporaryArchive.map(\.id) == [second])
        #expect(space.history(for: main.chat, confidential: false).isEmpty && transport.requests.isEmpty)
        // Unlike ordinary navigation, private content is deliberately not
        // retained in the buffer and requires a one-off discard decision.
        main.chat.reset(to: main.local)
        main.confidential = true
        main.chat.draft = "Synthetic private draft"
        main.switchChat()
        #expect(main.newChat && main.chat.hasDraft && main.temporaryArchive.isEmpty)
        main.switchChat(allowDiscard: true)
        #expect(!main.newChat && !main.chat.hasDraft && main.temporaryArchive.isEmpty)
    }

    @Test func directNaturalTaskRecommendationAndCapabilityDoNotUseGemini() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-task-advice-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        var task = Draft("Синтетическое упражнение", kind: .task)
        task.sensitivity = .device; task.due = Date().addingTimeInterval(-3600)
        _ = try await space.confirm(space.propose(.init(.createTask, data: task)))
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Просмотри задачи и посоветуй с чего начать"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        let answer = try #require(main.chat.exchanges.last)
        #expect(answer.localOperation && answer.answer.contains("Я бы начал с") && answer.answer.contains(task.text))
        #expect(main.localTaskNavigation != nil && transport.requests.isEmpty && main.chat.ordinaryContext().isEmpty)
        main.chat.draft = "Ты не можешь посмотреть задачи внутри Мейна?"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("Могу читать доступные локальные задачи") == true && transport.requests.isEmpty)
        var grants = space.grants; grants.tasks = false
        try space.allow(grants)
        main.chat.draft = "Просмотри задачи и посоветуй с чего начать"
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true && main.chat.exchanges.last?.answer.contains("недоступны") == true)
        #expect(main.chat.exchanges.last?.answer.contains(task.text) == false && transport.requests.isEmpty)
    }

    @Test func localTaskListFollowupsUseLiveWorkspaceNotGemini() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-task-flow-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        var first = Draft("Решить упражнение по синтетической алгебре", kind: .task)
        first.sensitivity = .device; first.due = Date().addingTimeInterval(-3600); first.booking = Booking(35)
        var second = Draft("Изучить синтетическую геометрию", kind: .task)
        second.sensitivity = .device; second.due = Date().addingTimeInterval(86400); second.booking = Booking(40)
        _ = try await space.confirm(space.propose(.init(.createTask, data: first)))
        _ = try await space.confirm(space.propose(.init(.createTask, data: second)))
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        let readings = [
            ("Покажи мои задачи", first.text),
            ("Из чего бы ты предложил начать?", first.text),
            ("Давай начнем с синтетической геометрии", second.text),
            ("Посмотри список выше", first.text),
            ("Дальше продолжай", second.text)
        ]
        for (question, evidence) in readings {
            main.chat.draft = question
            #expect(main.canSubmit && !provider.confirmed)
            main.submit()
            #expect(main.chat.exchanges.last?.localOperation == true && main.chat.exchanges.last?.answer.contains(evidence) == true)
            #expect(main.chat.ordinaryContext().isEmpty && transport.requests.isEmpty)
        }
        #expect(space.records.count == 2 && space.queue.isEmpty)
        var grants = space.grants; grants.tasks = false
        try space.allow(grants)
        main.chat.draft = "Продолжай"
        main.submit()
        #expect(main.chat.exchanges.last?.answer.contains("Контекст задач изменился") == true)
        #expect(main.chat.exchanges.last?.answer.contains(first.text) == false && transport.requests.isEmpty)
        #expect(main.localTaskNavigation == nil)
    }

    @Test func immediateCreateTaskStatusStaysLocalWithoutInventingWrite() throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-task-status-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = "Добавь задачу"
        #expect(main.canSubmit)
        main.submit()
        #expect(main.chat.exchanges.last?.prompt == "Команда задачи (не выполнена)")
        main.chat.draft = "Ну ты почему сам не добавляешь"
        #expect(main.canSubmit)
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true)
        #expect(main.chat.exchanges.last?.answer.contains("не получила подтверждения") == true)
        #expect(space.records.isEmpty && transport.requests.isEmpty && main.chat.ordinaryContext().isEmpty)
    }

    @Test func spokenDatedTaskIsSavedOnMacWithoutModelOrBooking() async throws {
        let transport = DailyGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-spoken-dated-task-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: DailyGeminiOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        let source = "Ладно короче сохрани задачу сегодня нужно будет по чертежам ну несколько эскизов проверить перед встречей с командой"
        let before = Date()
        main.chat.draft = source
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        let row = try #require(space.records.first), task = try #require(row.current)
        #expect(task.text == "по чертежам несколько эскизов проверить перед встречей с командой")
        #expect(task.sensitivity == .device && task.booking == nil)
        #expect(task.due == Intent.due("сегодня", now: before) || task.due == Intent.due("сегодня", now: Date()))
        #expect(main.chat.exchanges.last?.receipt?.target == row.id && main.chat.exchanges.last?.receipt?.delivery == .device)
        #expect(main.chat.exchanges.last?.answer.contains("срок") == true && transport.requests.isEmpty && space.records.count == 1)
    }

}
