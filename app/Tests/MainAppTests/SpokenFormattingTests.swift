import Testing
@testable import MainApp

struct SpokenFormattingTests {
    @Test func codeAndMarkupStayInWrittenReply() {
        let source = """
        ## Решение
        **Сначала** сделай (проверку), затем [инструкция](https://example.invalid).
        ```swift
        let value = { 42 }
        ```
        Формула: \\(\\frac{a}{b}\\)
        2 + 2 = 4
        """
        let spoken = SpokenText.prepare(source)
        #expect(spoken.contains("Сначала") && spoken.contains("проверку") && spoken.contains("инструкция"))
        #expect(spoken.contains("Пример кода есть в тексте.") && spoken.contains("Формула в тексте."))
        #expect(spoken.contains("два плюс два равно четыре"))
        #expect(!spoken.contains("example.invalid") && !spoken.contains("let value") && !spoken.contains("frac"))
        #expect(!spoken.contains(where: { "{}[]()`".contains($0) }))
    }

    @Test func normalInformationAndExistingPronunciationAreKept() {
        let phrase = SpokenText.prepare("API · GitHub · 21 мин · 2 ч · 15% · 11:05")
        #expect(phrase.contains("эй пи ай") && phrase.contains("Гитхаб"))
        #expect(phrase.contains("двадцать одна минута") && phrase.contains("два часа"))
        #expect(phrase.contains("пятнадцать процентов") && phrase.contains("одиннадцать ноль пять"))
    }
}
