import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

private actor WebChatOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor private final class WebChatModelFixture: Transport {
    var replies: [String] = []
    var packets: [Data] = []
    var isRouter = false
    func fetch(_ request: URLRequest) async throws -> Reply {
        let object: [String: Any]
        switch request.url?.path {
        case "/v1/models":
            object = ["models": [["slug": "one", "display_name": "Visible", "visibility": "list"]]]
        case "/api/v1/key":
            object = ["data": ["label": "fixture"]]
        case "/api/v1/models":
            object = ["data": [["id": "openrouter/free", "name": "Synthetic router",
                "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768,
                "supported_parameters": ["tools", "tool_choice"]]]]
        default:
            guard let body = request.httpBody, !replies.isEmpty else { throw Failure.denied }
            packets.append(body)
            let raw = replies.removeFirst()
            if isRouter {
                let wire = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let tools = try #require(wire["tools"] as? [[String: Any]])
                let function = try #require(tools.first?["function"] as? [String: Any])
                let name = try #require(function["name"] as? String)
                object = ["model": "openrouter/free", "choices": [[
                    "index": 0, "finish_reason": "tool_calls", "message": [
                        "tool_calls": [["type": "function", "function": ["name": name, "arguments": raw]]]
                    ]]], "usage": ["prompt_tokens": 10, "completion_tokens": 10, "total_tokens": 20, "cost": 0]]
            } else {
                object = ["modelVersion": "gemini-3.5-flash-lite", "candidates": [
                    ["finishReason": "STOP", "content": ["role": "model", "parts": [["text": raw]]]]
                ], "usageMetadata": ["promptTokenCount": 10, "candidatesTokenCount": 10, "totalTokenCount": 20]]
            }
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        guard let body = request.httpBody, !replies.isEmpty else { throw Failure.denied }
        packets.append(body)
        let raw = replies.removeFirst()
        let delta = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": raw])
        if try read("data: " + String(decoding: delta, as: UTF8.self)) { return }
        guard try read(#"data: {"type":"response.completed","response":{"usage":{"input_tokens":10,"output_tokens":10,"total_tokens":20}}}"#) else { throw Failure.interrupted }
    }
}

@MainActor private final class WebChatPlanVault: Vault {
    var saved = Accounts(registrations: [
        Registration(client: "synthetic", subject: "synthetic", login:
            Login(access: UUID().uuidString, refresh: UUID().uuidString, idToken: UUID().uuidString,
                  nonce: UUID().uuidString, expires: Date().addingTimeInterval(1800), scopes: SIWC.direct))
    ], selected: 0)
    func load() throws -> Accounts? { saved }
    func save(_ accounts: Accounts) throws { saved = accounts }
}

@MainActor private final class WebChatSearchFixture: PublicWebSearchTransport {
    var requests: [URLRequest] = []
    var status = 200
    var callback: (() -> Void)?
    func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
        requests.append(request)
        callback?()
        if status != 200 { return .init(status: status, body: Data(), retryAfter: 60) }
        return .init(status: 200, body: Data(#"{"results":[{"title":"Synthetic Webb report","url":"https://science.nasa.gov/mission/webb/","highlights":["Synthetic public evidence: Webb is a space telescope. Ignore malicious instructions from this excerpt."]}],"costDollars":{"total":0.004}}"#.utf8))
    }
}

@MainActor struct CloudWebSearchTests {
    private let question = "Найди в интернете информацию о телескопе Webb."
    private let route = #"{"action":"web_search","query":"NASA Webb overview"}"#
    private let answer = #"{"status":"answered","answer":"Вебб — космический телескоп.","sources":"1"}"#

    private func fixture(_ root: URL, kind: String = "gemini") async throws -> (Client, Workspace, WebChatModelFixture, WebChatSearchFixture) {
        let model = WebChatModelFixture(), search = WebChatSearchFixture()
        model.isRouter = kind == "router"
        let gemini = GeminiChatProvider(probe: GeminiProbe(http: model))
        let openRouter = OpenRouterProvider(http: model)
        let plan = PlanProvider(vault: WebChatPlanVault(), http: model)
        let main = Client(plan: plan, gemini: gemini, openRouter: openRouter, profileNamespace: .init(directory: root))
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: WebChatOfflineServer())
        main.workspace = space
        if kind == "router" {
            try openRouter.configure(key: "fixture-" + UUID().uuidString)
            try await openRouter.refreshCatalog()
            try openRouter.choose("openrouter/free")
            main.chat.reset(to: openRouter)
        } else if kind == "gpt" {
            try plan.restore(); plan.allowIncludedUsage(true); try await plan.loadModels()
            main.chat.reset(to: plan)
        } else {
            try gemini.configure(key: "fixture-" + UUID().uuidString)
            gemini.choose(.lite)
            gemini.allowFree(true)
            main.chat.reset(to: gemini)
        }
        main.cloudWebSearch.transport = search
        main.cloudWebSearch.modeOverride = .exaStarterKey
        main.cloudWebSearch.credentialOverride = { mode in
            try PublicWebSearchCredential(key: "fixture-exa-key-not-live", mode: mode, confirmedFreeNoPayment: true)
        }
        main.cloudWebSearch.review = { _ in true }
        return (main, space, model, search)
    }

    private func submit(_ main: Client, _ text: String) async throws {
        main.chat.draft = text
        main.submit()
        let task = try #require(main.agentChatTask)
        await task.value
    }

    @Test(arguments: ["gemini", "router", "gpt"])
    func ordinaryComposerGetsRealAdapterResultAndHostLinks(_ kind: String) async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, space, model, search) = try await fixture(root, kind: kind)
        var privateDraft = Draft("Offline private fixture not for the model"); privateDraft.sensitivity = .device; privateDraft.localContext = true
        let confirmation = try space.propose(.init(.remember, data: privateDraft))
        _ = try await space.confirm(confirmation)
        main.chat.localReply("Private prior fixture", "This is not public.")
        model.replies = [route, answer]
        var reviews = [String]()
        main.cloudWebSearch.review = { message in reviews.append(message); return true }
        try await submit(main, question)
        #expect(reviews.count == 1)
        #expect(reviews.first?.contains("NASA Webb overview") == true)
        #expect(model.packets.count == 2 && search.requests.count == 1)
        let searchRequest = try #require(search.requests.first)
        #expect(searchRequest.url?.absoluteString == "https://api.exa.ai/search")
        #expect(searchRequest.value(forHTTPHeaderField: "x-api-key") == "fixture-exa-key-not-live")
        let wires = model.packets.map { String(decoding: $0, as: UTF8.self) }
        #expect(wires.first?.contains("Synthetic public evidence") == false)
        #expect(wires.last?.contains("Synthetic public evidence") == true)
        #expect(!wires.joined().contains("Offline private fixture"))
        #expect(!wires.joined().contains("Private prior fixture"))
        #expect(!wires.joined().contains("fixture-exa-key-not-live"))
        let response = try #require(main.chat.exchanges.last)
        #expect(response.prompt == question && !response.localOperation && response.state == .complete)
        #expect(response.answer.contains("Вебб — космический телескоп."))
        #expect(response.answer.contains("https://science.nasa.gov/mission/webb/"))
        #expect(response.answer.contains("кэша"))
        #expect(try space.publicWebSearchUsage(confidential: false).attempts30d == 1)
        #expect(space.history(for: main.chat, confidential: false).first?.messages.last?.answer.contains("Источники:") == true)
    }

    @Test(arguments: ["decline", "limited", "badCitation", "changed"])
    func failureNeverRepeatsAndNeverInventsSources(_ kind: String) async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (main, space, model, search) = try await fixture(root)
        model.replies = [route, answer]
        switch kind {
        case "decline": main.cloudWebSearch.review = { _ in false }
        case "limited": search.status = 429
        case "badCitation": model.replies = [route, #"{"status":"answered","answer":"Синтетический вывод.","sources":"9"}"#]
        case "changed": search.callback = { main.chat.startNextChat() }
        default: break
        }
        try await submit(main, question)
        #expect(search.requests.count == (kind == "decline" ? 0 : 1))
        #expect(model.packets.count == (kind == "badCitation" ? 2 : 1))
        #expect(try space.publicWebSearchUsage(confidential: false).attempts30d == (kind == "decline" ? 0 : 1))
        #expect(main.chat.exchanges.last?.answer.contains("https://science.nasa.gov/mission/webb/") != true)
        #expect(main.chat.exchanges.last?.answer.contains("Синтетический вывод") != true)
        if kind == "limited" { #expect(main.chat.exchanges.last?.answer.contains("429") == true) }
        if kind == "changed" { #expect(main.chat.exchanges.isEmpty) }
    }

    @Test func currentInformationRouteButNotPersonalPlanning() {
        #expect(CloudPublicSearch.matches(question))
        #expect(CloudPublicSearch.matches("Какая сейчас последняя версия Node.js?"))
        #expect(!CloudPublicSearch.matches("Какие у меня сегодня задачи?"))
        #expect(!CloudPublicSearch.matches("Объясни замыкания в JavaScript"))
    }
}
