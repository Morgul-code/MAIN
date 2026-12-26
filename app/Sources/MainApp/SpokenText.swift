import Foundation

// Only affect the audio representation, never the editable draft, archive or model input.
enum SpokenText {
    static let sample = "MAIN, проверь план на завтра. В 10:00 — встреча, а потом 15 мин на отдых. Откроем Gemini?"
    private static let words = [
        "main": "Мэйн", "gemini": "Джемини", "chatgpt": "Чат джи пи ти", "gpt": "джи пи ти",
        "macos": "мак о эс", "apple": "Эпл", "macbook": "Макбук", "github": "Гитхаб",
        "swift": "Свифт", "xcode": "Икс код", "api": "эй пи ай", "pdf": "пи ди эф",
        "docx": "док икс", "ai": "эй ай", "openai": "Оупен эй ай", "ui": "ю ай",
        "usb": "ю эс би", "piper": "Пайпер", "cpu": "си пи ю", "wifi": "вай фай",
        "гб": "гигабайт", "мб": "мегабайт", "т.е.": "то есть", "т.д.": "так далее",
        "т.п.": "тому подобное", "напр.": "например"
    ]

    static func prepare(_ original: String) -> String {
        var text = original.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\u{60}", with: "")
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .spellOut
        func number(_ string: String) -> String {
            guard let value = Int(string), string.count <= 9 else { return string }
            return formatter.string(from: NSNumber(value: value)) ?? string
        }
        func replace(_ pattern: String, _ replacement: ([String]) -> String) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            let source = text as NSString
            let output = NSMutableString(string: text)
            for m in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
                let groups = (0..<m.numberOfRanges).map { i in
                    let r = m.range(at: i)
                    return r.location == NSNotFound ? "" : source.substring(with: r)
                }
                output.replaceCharacters(in: m.range, with: replacement(groups))
            }
            text = String(output)
        }
        func form(_ n: Int, _ forms: [String]) -> String {
            if (11...14).contains(n % 100) { return forms[2] }
            switch n % 10 { case 1: return forms[0]; case 2...4: return forms[1]; default: return forms[2] }
        }
        replace(#"(?<![\w.])([0-9]{1,6})[,.]([0-9]{1,4})(?![\w.]|[.,][0-9])"#) { match in
            let fraction = match[2].map { number(String($0)) }.joined(separator: " ")
            return number(match[1]) + " запятая " + fraction
        }
        replace(#"\b([01]?[0-9]|2[0-3]):([0-5][0-9])\b"#) { match in
            let hours = Int(match[1]) ?? 0
            let tail = match[2] == "00" ? form(hours, ["час", "часа", "часов"]) :
                (match[2].first == "0" ? "ноль " : "") + number(match[2])
            return number(match[1]) + " " + tail
        }
        replace(#"\b([0-9]{1,9})\h*(%|₽|мин\b|ч\b|км\b|руб\b)"#) { match in
            let forms: [String]
            switch match[2].lowercased() {
            case "%": forms = ["процент", "процента", "процентов"]
            case "мин": forms = ["минута", "минуты", "минут"]
            case "ч": forms = ["час", "часа", "часов"]
            case "км": forms = ["километр", "километра", "километров"]
            default: forms = ["рубль", "рубля", "рублей"]
            }
            var value = number(match[1])
            if forms[0] == "минута" {
                if value.hasSuffix("один") { value = String(value.dropLast(4)) + "одна" }
                if value.hasSuffix("два") { value = String(value.dropLast(3)) + "две" }
            }
            return value + " " + form(Int(match[1]) ?? 0, forms)
        }
        replace(#"\b[0-9]{1,9}\b"#) { number($0[0]) }
        replace(#"\b(?:т\.\h*[едп]\.|напр\.|[a-z]+|гб\b|мб\b)"#) {
            words[$0[0].lowercased().replacingOccurrences(of: " ", with: "")] ?? $0[0]
        }
        replace(#"(?m)^\h*(?:#+\h+|[-•]\h+)"#) { _ in "" }
        text = text.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
        if !text.contains(where: \.isNewline) { return text.trimmingCharacters(in: .whitespaces) }
        return text.split(whereSeparator: \.isNewline).map { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            return value.last?.isPunctuation == false ? value + "." : value
        }.joined(separator: "\n")
    }
}
