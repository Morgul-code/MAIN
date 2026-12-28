import Foundation

/// A small, local title extractor. It runs only on completed ordinary
/// requests (or actual archived task receipts), never on drafts or a model
/// response. No prompt, provider request or extra token usage is required.
enum ChatTitle {
    static let draftPlaceholder = "Черновик · без отправленных сообщений"
    static let fallback = "Диалог"

    static func summarize(_ raw: String) -> String {
        guard !Attachment.suspect(raw) else { return fallback }
        var text = String(raw.prefix(600)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = text.filter { character in
            !character.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
        let edge = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;:—–…\"«»"))
        text = text.trimmingCharacters(in: edge)
        guard !text.isEmpty else { return fallback }
        if text.hasPrefix("\u{0060}\u{0060}\u{0060}") { return "Обсуждение кода" }
        text = text.components(separatedBy: "\u{0060}\u{0060}\u{0060}").first ?? text
        // Discard raw URL parameters rather than displaying them in a sidebar.
        text = text.replacingOccurrences(of: #"(?i)https?://\S+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: edge)
        guard !text.isEmpty else { return "Обсуждение ссылки" }
        let original = text
        let prefixes = [
            #"(?i)^(?:(?:привет|добрый день|здравствуй|слушай|так|ну|пожалуйста|давай|смотри|hey|hello|hi|please)[,!.:…]?\s+)+"#,
            #"(?i)^(?:(?:можешь ли ты|можешь|можно ли|помоги мне|помоги|расскажи мне|расскажи|рассказать|объясни мне|объясни|объяснить|покажи мне|покажи|показать|напиши|написать|составь|создай|подготовь|разбери|что такое|can you|could you|would you|explain|tell me about|help me|show me|write|create|what is|what are)\s+)"#,
            #"(?i)^(?:мне|пожалуйста|о|об|про|to|about)\s+"#,
            #"(?i)[, ]+(?:на простом примере|на примере|пожалуйста|если можно|please|with a simple example)\s*$"#
        ]
        // A conversational prefix can itself be followed by a request verb.
        for pattern in [prefixes[0], prefixes[1], prefixes[1], prefixes[2], prefixes[3]] {
            let shorter = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: edge)
            if !shorter.isEmpty { text = shorter }
        }
        if text.isEmpty { text = original }
        // Keep whole words, not an arbitrary UTF-8/character slice. Only
        // very long unbroken input needs a safe character-bounded fallback.
        let words = text.split(whereSeparator: \.isWhitespace)
        var selected: [String] = []
        for word in words.prefix(7) {
            let token = String(word)
            if (selected + [token]).joined(separator: " ").count > 56 { break }
            selected.append(token)
        }
        let dangling: Set<String> = ["и", "или", "в", "во", "на", "для", "с", "со", "по", "о", "об", "из", "к", "как", "а", "но", "and", "or", "in", "on", "of", "for", "to", "with", "the", "a"]
        while selected.count > 1, let last = selected.last,
              dangling.contains(last.trimmingCharacters(in: edge).lowercased()) {
            selected.removeLast()
        }
        var title = selected.isEmpty ? String(text.prefix(56)) : selected.joined(separator: " ")
        title = title.trimmingCharacters(in: edge)
        guard !title.isEmpty else { return fallback }
        // Preserve identifiers such as iPhone and npm; capitalise normal
        // Russian text only, without transforming the rest of the title.
        if let first = title.first, "абвгдеёжзийклмнопрстуфхцчшщъыьэюя".contains(first) {
            title = first.uppercased() + String(title.dropFirst())
        }
        return title
    }
}
