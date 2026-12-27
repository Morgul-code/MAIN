import Foundation

/// A display-only parser. Never mutates model output, follows a link, loads
/// external content or interprets arbitrary HTML. Unsupported markup stays text.
package struct AnswerTable: Equatable, Sendable {
    package enum Alignment: Equatable, Sendable { case leading, center, trailing }
    package let headers: [String]
    package let alignments: [Alignment]
    package let rows: [[String]]
}

package struct AnswerBlock: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case paragraph, heading, list, quote, code, math, fraction, table, literal }
    package let kind: Kind
    package let text: String
    package let detail: String
    package let table: AnswerTable?
    /// Exact fenced payload, including original line endings and indentation.
    /// No fence marker/language is copied. The full message remains untouched.
    package let codeCopyText: String?

    init(_ kind: Kind, _ text: String, _ detail: String = "", table: AnswerTable? = nil,
         codeCopyText: String? = nil) {
        self.kind = kind; self.text = text; self.detail = detail
        self.table = table; self.codeCopyText = codeCopyText
    }
}

package enum AnswerPresentation {
    static let maxRows = 48
    static let maxColumns = 10
    static let maxCellBytes = 1200
    static let maxTableBytes = 24_000
    static let maxBlocks = 240
    static let maxRenderedTableCells = 1200

    private struct Line {
        let text: String
        let ending: String
        var raw: String { text + ending }
        var trim: String { text.trimmingCharacters(in: .whitespaces) }
    }

    private static func sourceLines(_ source: String) -> [Line] {
        var lines: [Line] = []
        var start = source.startIndex
        for index in source.indices where source[index].isNewline {
            lines.append(Line(text: String(source[start..<index]), ending: String(source[index])))
            start = source.index(after: index)
        }
        if start != source.endIndex || lines.isEmpty {
            lines.append(Line(text: String(source[start...]), ending: ""))
        }
        return lines
    }

    package static func blocks(_ source: String) -> [AnswerBlock] {
        // An oversized or highly fragmented message is rendered literally.
        guard source.utf8.count <= 120_000 else { return [.init(.literal, source)] }
        let lines = sourceLines(source)
        guard lines.count <= 1200 else { return [.init(.literal, source)] }
        var result: [AnswerBlock] = []
        var tableCells = 0
        var prose: [String] = []
        func flush() {
            if !prose.isEmpty {
                result.append(.init(.paragraph, prose.joined(separator: "\n")))
                prose.removeAll(keepingCapacity: true)
            }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i], trim = line.trim
            if trim.hasPrefix("```") || trim.hasPrefix("~~~") {
                flush()
                let fence = String(trim.prefix { $0 == trim.first })
                let language = String(trim.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                let start = i
                i += 1
                while i < lines.count {
                    let close = lines[i].trim
                    let run = close.prefix { $0 == fence.first }
                    if run.count >= fence.count, close.dropFirst(run.count).allSatisfy(\.isWhitespace) { break }
                    i += 1
                }
                if i < lines.count, !(fence.first == "`" && language.contains("`")) {
                    let interior = lines[(start + 1)..<i]
                    result.append(.init(.code, interior.map(\.text).joined(separator: "\n"), language,
                                        codeCopyText: interior.map(\.raw).joined()))
                    i += 1
                } else {
                    if i < lines.count { result.append(.init(.literal, lines[start...i].map(\.raw).joined())); i += 1 }
                    else { result.append(.init(.literal, lines[start...].map(\.raw).joined())) }
                }
            } else if trim == "$$" || trim == "\\[" {
                flush()
                let close = trim == "$$" ? "$$" : "\\]"
                let start = i
                i += 1
                while i < lines.count, lines[i].trim != close { i += 1 }
                if i < lines.count {
                    let raw = lines[start...i].map(\.raw).joined()
                    result.append(mathBlock(lines[(start+1)..<i].map(\.text).joined(separator: "\n"), raw: raw))
                    i += 1
                } else {
                    result.append(.init(.literal, lines[start...].map(\.raw).joined()))
                }
            } else if trim.count > 4 && ((trim.hasPrefix("$$") && trim.hasSuffix("$$")) || (trim.hasPrefix("\\[") && trim.hasSuffix("\\]"))) {
                flush(); result.append(mathBlock(String(trim.dropFirst(2).dropLast(2)), raw: line.raw)); i += 1
            } else if i + 1 < lines.count, tableLikeHeader(line.trim), tableLikeSeparator(lines[i + 1].trim) {
                flush()
                let start = i
                i += 2
                // Include every contiguous row-like line, but do not absorb
                // the following prose, blank paragraph, code or quote.
                while i < lines.count, tableLikeHeader(lines[i].trim), !tableBreak(lines[i].trim) { i += 1 }
                let candidate = Array(lines[start..<i])
                let raw = candidate.map(\.raw).joined()
                if raw.utf8.count <= maxTableBytes, let table = parseTable(candidate) {
                    tableCells += table.headers.count * (table.rows.count + 1)
                    guard tableCells <= maxRenderedTableCells else { return [.init(.literal, source)] }
                    result.append(.init(.table, raw, table: table))
                } else {
                    result.append(.init(.literal, raw))
                }
            } else if trim.isEmpty {
                flush(); i += 1
            } else if let match = trim.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush(); result.append(.init(.heading, String(trim[match.upperBound...]))); i += 1
            } else if let match = trim.range(of: #"^(?:[-*+]\s+|\d{1,3}[.)]\s+)"#, options: .regularExpression) {
                flush()
                let prefix = String(trim[match]).trimmingCharacters(in: .whitespaces)
                result.append(.init(.list, String(trim[match.upperBound...]), prefix.first?.isNumber == true ? prefix : "•"))
                i += 1
            } else if trim.hasPrefix("> ") {
                flush(); result.append(.init(.quote, String(trim.dropFirst(2)))); i += 1
            } else {
                prose.append(line.text); i += 1
            }
            if result.count > maxBlocks { return [.init(.literal, source)] }
        }
        flush()
        guard result.count <= maxBlocks else { return [.init(.literal, source)] }
        return result.isEmpty ? [.init(.paragraph, source)] : result
    }

    private static func tableBreak(_ value: String) -> Bool {
        value.hasPrefix("```") || value.hasPrefix("~~~") || value.hasPrefix("> ") ||
            value.hasPrefix("$$") || value.hasPrefix("\\[") || value.hasPrefix("#")
    }
    private static func tableLikeHeader(_ value: String) -> Bool {
        !value.isEmpty && !tableBreak(value) && value.contains("|")
    }
    private static func tableLikeSeparator(_ value: String) -> Bool {
        guard value.contains("|"), value.contains("-") else { return false }
        // One delimiter-like cell suffices to recognize a malformed table;
        // parseTable still requires every delimiter to be valid.
        return value.range(of: #"(?:^|\|)\s*:?-{2,}"#, options: .regularExpression) != nil
    }

    /// Split only real separators. Escaped pipes and pipes within a matching
    /// inline backtick span remain cell text. Unclosed spans/nonrectangular
    /// rows are unsupported; the caller will retain the complete raw block.
    private static func cells(_ source: String) -> [String]? {
        let input = Array(source.trimmingCharacters(in: .whitespaces))
        guard input.count <= maxTableBytes else { return nil }
        var result: [String] = [], cell = ""
        var separators = 0, firstSeparator = false, lastSeparator = false
        var backticks: Int? = nil
        var index = 0
        while index < input.count {
            let char = input[index]
            if char == "\\", index + 1 < input.count {
                let next = input[index + 1]
                if next == "|" { cell.append("|"); index += 2; continue }
                if next == "\\" { cell.append("\\\\"); index += 2; continue }
            }
            if char == "`" {
                var end = index
                while end < input.count, input[end] == "`" { end += 1 }
                let count = end - index
                if backticks == nil { backticks = count }
                else if backticks == count { backticks = nil }
                cell += String(repeating: "`", count: count)
                index = end
                continue
            }
            if char == "|" && backticks == nil {
                if index == 0 { firstSeparator = true }
                if index == input.count - 1 { lastSeparator = true }
                separators += 1
                result.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else { cell.append(char) }
            index += 1
        }
        guard backticks == nil, separators > 0 else { return nil }
        result.append(cell.trimmingCharacters(in: .whitespaces))
        if firstSeparator { result.removeFirst() }
        if lastSeparator, !result.isEmpty { result.removeLast() }
        guard (1...maxColumns).contains(result.count),
              result.allSatisfy({ $0.utf8.count <= maxCellBytes }) else { return nil }
        return result
    }

    private static func parseTable(_ lines: [Line]) -> AnswerTable? {
        guard (2...(maxRows+2)).contains(lines.count),
              let headers = cells(lines[0].text), headers.contains(where: { !$0.isEmpty }),
              let dividers = cells(lines[1].text), dividers.count == headers.count else { return nil }
        var alignments: [AnswerTable.Alignment] = []
        for divider in dividers {
            guard divider.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil else { return nil }
            if divider.hasPrefix(":"), divider.hasSuffix(":") { alignments.append(.center) }
            else if divider.hasSuffix(":") { alignments.append(.trailing) }
            else { alignments.append(.leading) }
        }
        var rows: [[String]] = []
        for line in lines.dropFirst(2) {
            guard let cells = cells(line.text), cells.count == headers.count else { return nil }
            rows.append(cells)
        }
        return AnswerTable(headers: headers, alignments: alignments, rows: rows)
    }

    private static func mathBlock(_ source: String, raw: String) -> AnswerBlock {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // Render a simple standalone fraction with a true numerator/denominator.
        // Nested or unknown TeX is preserved, rather than misrepresenting it.
        if let r = try? NSRegularExpression(pattern: #"^\\frac\{([^{}]+)\}\{([^{}]+)\}$"#),
           let m = r.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let top = Range(m.range(at: 1), in: value), let bottom = Range(m.range(at: 2), in: value),
           let numerator = convertedMath(String(value[top])), let denominator = convertedMath(String(value[bottom])) {
            return .init(.fraction, numerator, denominator)
        }
        guard let converted = convertedMath(value) else { return .init(.literal, raw) }
        return .init(.math, converted)
    }

    /// Do not interpret math inside inline-code spans. An unmatched backtick
    /// run protects the remaining text rather than guessing at its contents.
    package static func inlineMath(_ source: String) -> String {
        guard source.utf8.count <= 120_000,
              let regex = try? NSRegularExpression(pattern: #"(?<!\\)\\\(([^\n]*?)(?<!\\)\\\)|(?<![\\\w/])\$(?!\$)([^\s$][^\n$]*?)(?<!\\)\$(?!\$)"#) else { return source }
        var output = "", cursor = source.startIndex, remaining = 256, spans = 0
        while cursor < source.endIndex {
            guard let tick = source[cursor...].firstIndex(of: "`") else {
                output += inlineMathProse(String(source[cursor...]), regex: regex, remaining: &remaining); break
            }
            spans += 1
            if spans > 256 { return source }
            output += inlineMathProse(String(source[cursor..<tick]), regex: regex, remaining: &remaining)
            var openEnd = tick
            while openEnd < source.endIndex, source[openEnd] == "`" { openEnd = source.index(after: openEnd) }
            let run = source.distance(from: tick, to: openEnd)
            var scan = openEnd, closeEnd: String.Index?
            while scan < source.endIndex, let close = source[scan...].firstIndex(of: "`") {
                var end = close
                while end < source.endIndex, source[end] == "`" { end = source.index(after: end) }
                if source.distance(from: close, to: end) == run { closeEnd = end; break }
                scan = end
            }
            guard let closeEnd else { output += String(source[tick...]); break }
            output += String(source[tick..<closeEnd])
            cursor = closeEnd
        }
        return output
    }

    private static func inlineMathProse(_ source: String, regex: NSRegularExpression, remaining: inout Int) -> String {
        guard remaining > 0 else { return source }
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        guard matches.count <= remaining else { remaining = 0; return source }
        remaining -= matches.count
        let output = NSMutableString(string: source)
        for match in matches.reversed() {
            let explicit = match.range(at: 1).location != NSNotFound
            let group = explicit ? 1 : 2
            guard let range = Range(match.range(at: group), in: source) else { continue }
            let original = String(source[range])
            // Dollar-prefixed values can be currency, even when surrounding
            // prose includes mathematical notation. Explicit TeX delimiters
            // or nonnumeric math with a supported transformation are safe.
            guard explicit || original.first?.isNumber == false,
                  let converted = convertedMath(original), explicit || converted != original else { continue }
            output.replaceCharacters(in: match.range, with: converted)
        }
        return String(output)
    }

    package static func mathText(_ source: String) -> String { convertedMath(source) ?? source }

    private static func convertedMath(_ source: String) -> String? {
        guard source.utf8.count <= 12_000 else { return nil }
        var result = source
        // Only nonnested square roots/fractions. Parentheses preserve scope.
        // Convert before generic control words, then refuse leftover braces.
        if let regex = try? NSRegularExpression(pattern: #"\\sqrt\{([^{}]+)\}|\\frac\{([^{}]+)\}\{([^{}]+)\}"#) {
            let output = NSMutableString(string: result)
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                if let root = Range(match.range(at: 1), in: result) {
                    output.replaceCharacters(in: match.range, with: "√(" + String(result[root]) + ")")
                } else if let top = Range(match.range(at: 2), in: result), let bottom = Range(match.range(at: 3), in: result) {
                    output.replaceCharacters(in: match.range, with: "((" + String(result[top]) + ")/(" + String(result[bottom]) + "))")
                }
            }
            result = String(output)
        }
        let symbols = ["alpha":"α","beta":"β","gamma":"γ","delta":"δ","theta":"θ","lambda":"λ","mu":"μ","pi":"π","sigma":"σ","omega":"ω","Gamma":"Γ","Delta":"Δ","Sigma":"Σ","Omega":"Ω","times":"×","cdot":"·","div":"÷","pm":"±","leq":"≤","geq":"≥","neq":"≠","approx":"≈","equiv":"≡","infty":"∞","rightarrow":"→","leftarrow":"←","sum":"∑","int":"∫","cup":"∪","cap":"∩","subseteq":"⊆","forall":"∀","exists":"∃"]
        if let regex = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)(?![A-Za-z])"#) {
            let output = NSMutableString(string: result)
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range(at: 1), in: result),
                      let symbol = symbols[String(result[range])] else { return nil }
                output.replaceCharacters(in: match.range, with: symbol)
            }
            result = String(output)
        }
        let superscript = Dictionary(uniqueKeysWithValues: zip("0123456789+-=()", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾"))
        let subscriptDigits = Dictionary(uniqueKeysWithValues: zip("0123456789+-=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎"))
        if let regex = try? NSRegularExpression(pattern: #"([\^_])(?:\{([0-9+\-=()]+)\}|([0-9]))"#) {
            let output = NSMutableString(string: result)
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let op = Range(match.range(at: 1), in: result),
                      let range = Range(match.range(at: 2), in: result) ?? Range(match.range(at: 3), in: result) else { continue }
                let dictionary = result[op] == "^" ? superscript : subscriptDigits
                let raw = result[range]
                let chars = raw.compactMap { dictionary[$0] }
                if chars.count == raw.count { output.replaceCharacters(in: match.range, with: String(chars)) }
            }
            result = String(output)
        }
        // Do not partially reinterpret complex TeX, unknown commands,
        // grouping or an unrepresentable index/exponent.
        guard !result.contains(where: { "\\{}^_$".contains($0) }) else { return nil }
        return result
    }
}
