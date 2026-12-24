import Foundation
import Testing
@testable import MainCore

@MainActor struct DialogueTests {
    @Test func mockIsExplicitAndStreams() async throws {
        let demo = MockProvider(delay: .zero)
        #expect(demo.capabilities.mode == .demo)
        var chunks: [String] = []
        try await demo.stream([.init(role: .user, content: "план")]) { chunks.append($0) }
        #expect(chunks.count > 5)
        #expect(chunks.joined().hasPrefix("Что нужно"))
        var repeatText = ""
        try await demo.stream([.init(role: .user, content: "план")]) { repeatText += $0 }
        #expect(repeatText == chunks.joined())
    }

    @Test func stopRestartReset() async {
        let chat = Dialogue(MockProvider(delay: .milliseconds(5)))
        chat.draft = "   "
        #expect(chat.send() == nil)
        chat.draft = "план"
        let first = chat.send()
        #expect(chat.streaming)
        chat.draft = "устал"
        #expect(chat.send() == nil)
        chat.stop()
        #expect(!chat.streaming)
        let next = chat.send()
        await first?.value
        await next?.value
        #expect(chat.exchanges.map(\.state) == [.failed(.cancelled), .complete])
        #expect(chat.exchanges.last?.answer.contains("пауза") == true)
        chat.draft = "секрет"
        chat.reset(to: LocalProvider())
        #expect(chat.draft.isEmpty && chat.exchanges.isEmpty && !chat.canSend)
    }

    @Test func mockErrors() async {
        let chat = Dialogue(MockProvider())
        for s in ["/ошибка", "/лимит"] {
            chat.draft = s
            await chat.send()?.value
        }
        #expect(chat.exchanges.map(\.state) == [.failed(.offline), .failed(.quota)])
        #expect(!chat.streaming)
    }
}
