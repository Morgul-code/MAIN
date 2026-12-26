import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

@MainActor private final class DailyGeminiTransport: Transport {
    private(set) var requests: [URLRequest] = []

    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        return Reply(status: 200, body: Data(#"{"modelVersion":"gemini-3.5-flash-lite","candidates":[{"finishReason":"STOP","content":{"role":"model","parts":[{"text":"Synthetic answer."}]}}]}"#.utf8))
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

}
