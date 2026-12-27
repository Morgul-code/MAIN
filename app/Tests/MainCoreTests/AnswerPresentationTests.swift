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

    @Test func nativeTablePreservesAlignmentEscapedPipesAndInlineCode() throws {
        let source = "Before\n\n| Header A | Header B | Cost |\n| :--- | :---: | ---: |\n| left\\|right | `a|b` | $5 |\n|  | `x\\|y` | 10 |\n\nAfter"
        let blocks = AnswerPresentation.blocks(source)
        #expect(blocks.map(\.kind) == [.paragraph, .table, .paragraph])
        let table = try #require(blocks[1].table)
        #expect(table.headers == ["Header A", "Header B", "Cost"])
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.rows == [["left|right", "`a|b`", "$5"], ["", "`x|y`", "10"]])
        #expect(blocks[1].text.contains("left\\|right") && source.contains("`a|b`"))
        let withoutBorders = AnswerPresentation.blocks("A | B\n--- | ---:\nx | y")
        #expect(withoutBorders.first?.table?.rows == [["x", "y"]])
    }

    @Test func malformedAndOversizedTablesRemainCompleteLiteralSource() {
        let malformed = [
            "| A | B |\n| --- | --- |\n| one |\n",
            "| A | B |\n| invalid | --- |\n| one | two |",
            "| A | B |\n| -- | --- |\n| one | two |",
            "| A | B |\n| --- | --- |\n| `unclosed | two |",
            "| A | B |\n| --- | --- |\n| one | two | three |"
        ]
        for source in malformed {
            let blocks = AnswerPresentation.blocks(source)
            #expect(blocks.count == 1 && blocks.first?.kind == .literal && blocks.first?.text == source)
        }
        let manyRows = "| A | B |\n| --- | --- |\n" + String(repeating: "| one | two |\n", count: AnswerPresentation.maxRows + 1)
        #expect(AnswerPresentation.blocks(manyRows).first?.text == manyRows)
        #expect(AnswerPresentation.blocks(manyRows).first?.kind == .literal)
        let manyColumns = "|" + String(repeating: " C |", count: AnswerPresentation.maxColumns + 1) + "\n|" +
            String(repeating: " --- |", count: AnswerPresentation.maxColumns + 1)
        #expect(AnswerPresentation.blocks(manyColumns).first?.kind == .literal)
        let longCell = "| A | B |\n| --- | --- |\n| " + String(repeating: "я", count: AnswerPresentation.maxCellBytes) + " | two |"
        #expect(AnswerPresentation.blocks(longCell).first?.text == longCell)
        #expect(AnswerPresentation.blocks(longCell).first?.kind == .literal)
        let longRow = "| " + String(repeating: "a", count: 501) + " | " + String(repeating: "b", count: 501) + " |\n"
        let totalBytes = "| A | B |\n| --- | --- |\n" + String(repeating: longRow, count: 25)
        #expect(AnswerPresentation.blocks(totalBytes) == [.init(.literal, totalBytes)])
        let header = "|" + String(repeating: " A |", count: 10) + "\n|" + String(repeating: " --- |", count: 10) + "\n"
        let denseRow = "|" + String(repeating: " x |", count: 10) + "\n"
        let denseTable = header + String(repeating: denseRow, count: 48) + "\n"
        let denseMessage = String(repeating: denseTable, count: 3)
        #expect(AnswerPresentation.blocks(denseMessage) == [.init(.literal, denseMessage)])
        let longMessage = String(repeating: "x", count: 120_001)
        #expect(AnswerPresentation.blocks(longMessage) == [.init(.literal, longMessage)])
        let manyBlocks = String(repeating: "# heading\n", count: AnswerPresentation.maxBlocks + 1)
        #expect(AnswerPresentation.blocks(manyBlocks) == [.init(.literal, manyBlocks)])
    }

    @Test func fencedCopyPreservesRawLineEndingsAndDoesNotInterpretEmbeddedMarkup() throws {
        let payload = "  let n = 2\r\n\tprint(\"$5\")  \r\n| A | B |\r\n| --- | --- |\r\n\r\n"
        let source = "Before\r\n```swift\r\n" + payload + "```\r\nAfter"
        let blocks = AnswerPresentation.blocks(source)
        #expect(blocks.map(\.kind) == [.paragraph, .code, .paragraph])
        let code = try #require(blocks.first(where: { $0.kind == .code }))
        #expect(code.codeCopyText == payload && code.detail == "swift")
        #expect(Array(code.codeCopyText?.utf8 ?? "".utf8) == Array(payload.utf8))
        #expect(code.text.contains("| A | B |") && code.text.contains("\tprint"))
        let malformedFence = "```swift\n  incomplete\n"
        #expect(AnswerPresentation.blocks(malformedFence) == [.init(.literal, malformedFence)])
        let longerFence = "````text\n```\n```  `\ninside\n````"
        #expect(AnswerPresentation.blocks(longerFence).first?.codeCopyText == "```\n```  `\ninside\n")
    }

    @Test func mathPreservesCurrencyCodeAndUnknownTexWhileRenderingSimpleExpressions() {
        #expect(AnswerPresentation.inlineMath(#"Цена $5 и $10, число \(x^2\)"#) == "Цена $5 и $10, число x²")
        #expect(AnswerPresentation.inlineMath(#"Код `$x^2$` и \(x^2\)"#) == "Код `$x^2$` и x²")
        #expect(AnswerPresentation.inlineMath(#"Экранировано \\(x^2\\)"#) == #"Экранировано \\(x^2\\)"#)
        #expect(AnswerPresentation.inlineMath(#"TeX \(\sqrt{x+1} \approx \frac{a+b}{c+d}\)"#) == "TeX √(x+1) ≈ ((a+b)/(c+d))")
        #expect(AnswerPresentation.inlineMath(#"Сложное \(\unknown{x} + x^2\)"#) == #"Сложное \(\unknown{x} + x^2\)"#)
        #expect(AnswerPresentation.mathText(#"\frac{a}{b}^2"#) == "((a)/(b))²")
        let nested = #"$$\frac{a}{\sqrt{b}}$$"#
        #expect(AnswerPresentation.blocks(nested) == [.init(.literal, nested)])
        let unmatched = "$$\nx^2\n"
        #expect(AnswerPresentation.blocks(unmatched) == [.init(.literal, unmatched)])
        let tooMany = String(repeating: #"\(x^2\) "#, count: 257)
        #expect(AnswerPresentation.inlineMath(tooMany) == tooMany)
        #expect(AnswerPresentation.inlineMath("[text](https://example.invalid/path/$x^2$) <img>") == "[text](https://example.invalid/path/$x^2$) <img>")
    }

    @Test func unsupportedMarkupAndURLsRemainInertText() {
        let source = "[text](https://example.invalid) <img src=\"https://example.invalid/pixel\">"
        #expect(AnswerPresentation.blocks(source).first?.text == source)
        #expect(AnswerPresentation.inlineMath("Стоимость $5 и $10") == "Стоимость $5 и $10")
        #expect(AnswerPresentation.inlineMath("Формула \\(x^2 + \\alpha\\)") == "Формула x² + α")
        #expect(AnswerPresentation.mathText("\\unknown{a}") == "\\unknown{a}")
    }
}
