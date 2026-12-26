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
        var text = original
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
        // Treat formatting as a separate presentation layer. Technical blocks
        // remain available verbatim in the written reply, never read character-by-character.
        replace(#"(?ms)^\h*(?:`{3,}|~{3,})[^\n]*\n.*?^\h*(?:`{3,}|~{3,})\h*(?:$|\n)"#) { _ in "Пример кода есть в тексте.\n" }
        replace(#"(?ms)^\h*(?:`{3,}|~{3,})[^\n]*\n.*$"#) { _ in "Пример кода есть в тексте." }
        replace(#"!\[([^\]]*)\]\([^\n)]*\)"#) { $0[1].isEmpty ? "Изображение в тексте." : $0[1] }
        replace(#"\[([^\]]+)\]\([^\n)]*\)"#) { $0[1] }
        replace(#"https?://[^\s<>]+"#) { _ in "ссылка в тексте" }
        // A JSON payload is useful visually, not read key-by-key. Only
        // replace syntactically valid objects/arrays, including multiline
        // and inline JSON; ordinary brackets/parentheses keep their prose.
        text = withoutJSON(text)
        replace(#"(?s)\\\[(.*?)\\\]|\\\((.*?)\\\)|\$\$(.*?)\$\$|(?<!\$)\$([^\n$]+)\$(?!\$)"#) { match in
            let formula = match.dropFirst().first(where: { !$0.isEmpty }) ?? ""
            return simpleMath(formula) ?? "Формула в тексте."
        }
        replace(#"(?m)^\h*\|?[\h|:\-]{3,}\|?\h*$"#) { _ in "" }
        replace(#"(?m)^\h*(?:#+\h+|[-•>]\h+|\d+[.)]\h+)"#) { _ in "" }
        replace(#"\*\*|__|~~|`+"#) { _ in "" }
        replace(#"(?<!\w)[*_]([^\n*_]+)[*_](?!\w)"#) { $0[1] }
        replace(#"(?<=[\p{L}0-9])\h*\+\h*(?=[\p{L}0-9])"#) { _ in " плюс " }
        replace(#"(?<=[\p{L}0-9])\h*=\h*(?=[\p{L}0-9])"#) { _ in " равно " }
        replace(#"(?<=\w|\s)(?:<=|≤)(?=\w|\s)"#) { _ in " меньше или равно " }
        replace(#"(?<=\w|\s)(?:>=|≥)(?=\w|\s)"#) { _ in " больше или равно " }
        replace(#"(?<=\w|\s)<(?=\w|\s)"#) { _ in " меньше " }
        replace(#"(?<=\w|\s)>(?=\w|\s)"#) { _ in " больше " }
        replace(#"(?<=\d)\h*[*×]\h*(?=\d)"#) { _ in " умножить на " }
        replace(#"(?<=\d)\h*[/÷]\h*(?=\d)"#) { _ in " разделить на " }
        replace(#"(?<=\d)(?:\h*−\h*|\h+-\h+)(?=\d)"#) { _ in " минус " }
        replace(#"(?<=[\p{L}0-9])\h*\^\h*2\b"#) { _ in " в квадрате" }
        replace(#"(?<=[\p{L}0-9])\h*\^\h*3\b"#) { _ in " в кубе" }
        replace(#"(?<=[\p{L}0-9])\h*\^\h*(?=\d)"#) { _ in " в степени " }
        replace(#"(?<!\w)−(?=\d)"#) { _ in "минус " }

        replace(#"[{}\[\]()]|\\|[<>]"#) { _ in " " }
        replace(#"\h*\|\h*"#) { _ in ", " }
        replace(#"\h{2,}"#) { _ in " " }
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
        text = text.replacingOccurrences(of: " · ", with: ", ")
        text = text.replacingOccurrences(of: " ,", with: ",")
        text = text.replacingOccurrences(of: " .", with: ".")
        if !text.contains(where: \.isNewline) { return text.trimmingCharacters(in: .whitespaces) }
        return text.split(whereSeparator: \.isNewline).map { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            return value.last?.isPunctuation == false ? value + "." : value
        }.joined(separator: "\n")
    }

    private static func simpleMath(_ original: String) -> String? {
        var expression = original.trimmingCharacters(in: .whitespacesAndNewlines)
        // A deliberately small grammar; arbitrary LaTeX remains visible in
        // the transcript instead of being pronounced incorrectly.
        expression = expression.replacingOccurrences(of: #"\\frac\{([\p{L}0-9]+)\}\{([\p{L}0-9]+)\}"#, with: "$1 разделить на $2", options: .regularExpression)
        expression = expression.replacingOccurrences(of: #"\\sqrt\{([\p{L}0-9]+)\}"#, with: "корень из $1", options: .regularExpression)
        for (command, word) in [("\\times", " умножить на "), ("\\cdot", " умножить на "), ("\\div", " разделить на "), ("\\leq", " меньше или равно "), ("\\geq", " больше или равно ")] {
            expression = expression.replacingOccurrences(of: command, with: word)
        }
        guard !expression.isEmpty, expression.count <= 100,
              expression.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "+-=−×÷*/^.,≤≥<>".contains($0) }) else { return nil }
        expression = expression.replacingOccurrences(of: "-", with: " минус ")
        expression = expression.replacingOccurrences(of: "*", with: " умножить на ")
        expression = expression.replacingOccurrences(of: "/", with: " разделить на ")
        return expression
    }

    private static func withoutJSON(_ text: String) -> String {
        let chars = Array(text)
        var output = "", i = 0
        while i < chars.count {
            guard chars[i] == "{" || chars[i] == "[" else { output.append(chars[i]); i += 1; continue }
            var stack: [Character] = [], quote = false, escaped = false, end: Int?
            for j in i..<min(chars.count, i + 32_768) {
                let c = chars[j]
                if quote {
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { quote = false }
                    continue
                }
                if c == "\"" { quote = true }
                else if c == "{" { stack.append("}") }
                else if c == "[" { stack.append("]") }
                else if c == "}" || c == "]" {
                    guard stack.popLast() == c else { break }
                    if stack.isEmpty { end = j; break }
                }
            }
            if let end, let data = String(chars[i...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data), object is [String: Any] || object is [Any] {
                output += " Структурированные данные в тексте. "
                i = end + 1
            } else { output.append(chars[i]); i += 1 }
        }
        return output
    }

}
