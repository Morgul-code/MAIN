import Testing
@testable import MainCore

struct AnswerPresentationTests {
    @Test func headingsListsCodeQuotesAndFractionsAreDistinct() {
        let source = """
        ## Решение
        - Первый шаг
        2. Второй шаг

        > Пример

        ```swift
        let n = 2
        ```

        $$\\frac{a^2}{b_1}$$
        """
        let blocks = AnswerPresentation.blocks(source)
        #expect(blocks.map(\.kind) == [.heading, .list, .list, .quote, .code, .fraction])
        #expect(blocks[4].text == "let n = 2" && blocks[4].detail == "swift")
        #expect(blocks[5].text == "a²" && blocks[5].detail == "b₁")
        #expect(source.contains("\\frac{a^2}{b_1}"))
    }

    @Test func unsupportedMarkupAndURLsRemainInertText() {
        let source = "[text](https://example.invalid) <img src=\"https://example.invalid/pixel\">"
        #expect(AnswerPresentation.blocks(source).first?.text == source)
        #expect(AnswerPresentation.inlineMath("Стоимость $5 и $10") == "Стоимость $5 и $10")
        #expect(AnswerPresentation.inlineMath("Формула \\(x^2 + \\alpha\\)") == "Формула x² + α")
        #expect(AnswerPresentation.mathText("\\unknown{a}") == "\\unknown{a}")
    }
}
