import MainCore
import Testing
@testable import MainApp

@MainActor struct ReadableAnswerClipboardTests {
    @Test func codeButtonCopiesOnlyExactFencePayloadAndNeverTouchesRealClipboard() throws {
        let payload = "  let value = 2\r\n\tprint(value)  \r\n\r\n"
        let source = "before\r\n```swift\r\n" + payload + "```\r\nafter"
        let blocks = AnswerPresentation.blocks(source)
        let code = try #require(blocks.first { $0.kind == .code })
        var written: [String] = []
        #expect(CodeBlockClipboard.copy(code, to: { written.append($0) }))
        #expect(written == [payload])
        for block in blocks where block.kind != .code {
            #expect(!CodeBlockClipboard.copy(block, to: { written.append($0) }))
        }
        #expect(written.count == 1 && source.contains(payload))
    }
}
