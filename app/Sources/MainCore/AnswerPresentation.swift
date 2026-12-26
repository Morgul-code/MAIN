import Foundation

/// A display-only parser. Never mutates model output, follows a link, loads
/// external content or interprets arbitrary HTML. Unsupported markup stays text.
package struct AnswerBlock: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case paragraph, heading, list, quote, code, math, fraction }
    package let kind: Kind
    package let text: String
    package let detail: String

    init(_ kind: Kind, _ text: String, _ detail: String = "") {
        self.kind = kind; self.text = text; self.detail = detail
    }
}

package enum AnswerPresentation {
    package static func blocks(_ source: String) -> [AnswerBlock] {
        // Avoid unbounded view trees while preserving very large replies exactly.
        guard source.utf8.count <= 120_000 else { return [.init(.paragraph, source)] }
        let lines = source.components(separatedBy: .newlines)
        guard lines.count <= 1200 else { return [.init(.paragraph, source)] }
        var result: [AnswerBlock] = []
        var prose: [String] = []
        var code: [String]? = nil
        var fence = ""
        var language = ""
        var math: [String]? = nil
        var mathClose = ""
        func flush() {
            if !prose.isEmpty {
                result.append(.init(.paragraph, prose.joined(separator: "\n")))
                prose.removeAll(keepingCapacity: true)
            }
        }
        for line in lines {
            let trim = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trim.hasPrefix(fence), trim.dropFirst(fence.count).allSatisfy({ $0 == fence.first || $0.isWhitespace }) {
                    result.append(.init(.code, code!.joined(separator: "\n"), language)); code = nil
                } else { code!.append(line) }
                continue
            }
            if math != nil {
                if trim == mathClose {
                    result.append(mathBlock(math!.joined(separator: "\n"))); math = nil
                } else { math!.append(line) }
                continue
            }
            if trim.hasPrefix("```") || trim.hasPrefix("~~~") {
                flush()
                fence = String(trim.prefix { $0 == trim.first })
                language = String(trim.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                code = []
            } else if trim == "$$" || trim == "\\[" {
                flush(); math = []; mathClose = trim == "$$" ? "$$" : "\\]"
            } else if trim.count > 4 && ((trim.hasPrefix("$$") && trim.hasSuffix("$$")) || (trim.hasPrefix("\\[") && trim.hasSuffix("\\]"))) {
                flush(); result.append(mathBlock(String(trim.dropFirst(2).dropLast(2))))
            } else if trim.isEmpty {
                flush()
            } else if let match = trim.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush(); result.append(.init(.heading, String(trim[match.upperBound...])))
            } else if let match = trim.range(of: #"^(?:[-*+]\s+|\d{1,3}[.)]\s+)"#, options: .regularExpression) {
                flush()
                let prefix = String(trim[match]).trimmingCharacters(in: .whitespaces)
                result.append(.init(.list, String(trim[match.upperBound...]), prefix.first?.isNumber == true ? prefix : "•"))
            } else if trim.hasPrefix("> ") {
                flush(); result.append(.init(.quote, String(trim.dropFirst(2))))
            } else { prose.append(line) }
        }
        flush()
        if let code { result.append(.init(.code, code.joined(separator: "\n"), language)) }
        if let math { result.append(mathBlock(math.joined(separator: "\n"))) }
        return result.isEmpty ? [.init(.paragraph, source)] : result
    }

    private static func mathBlock(_ source: String) -> AnswerBlock {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // Render a simple standalone fraction with a true numerator/denominator.
        // Nested or unknown TeX is preserved, rather than misrepresenting it.
        if let r = try? NSRegularExpression(pattern: #"^\\frac\{([^{}]+)\}\{([^{}]+)\}$"#),
           let m = r.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let top = Range(m.range(at: 1), in: value), let bottom = Range(m.range(at: 2), in: value) {
            return .init(.fraction, mathText(String(value[top])), mathText(String(value[bottom])))
        }
        return .init(.math, mathText(value))
    }

    package static func inlineMath(_ source: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\\\(([^\n]*?)\\\)|(?<!\\)\$([^\s$][^\n$]*?)\$"#) else { return source }
        let output = NSMutableString(string: source)
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).reversed() {
            let group = match.range(at: 1).location != NSNotFound ? 1 : 2
            guard let range = Range(match.range(at: group), in: source) else { continue }
            let original = String(source[range])
            let converted = mathText(original)
            // Preserve currency and unsupported inline TeX rather than erase delimiters.
            if converted != original { output.replaceCharacters(in: match.range, with: converted) }
        }
        return String(output)
    }

    package static func mathText(_ source: String) -> String {
        var result = source
        let symbols = ["alpha":"α","beta":"β","gamma":"γ","delta":"δ","theta":"θ","lambda":"λ","mu":"μ","pi":"π","sigma":"σ","omega":"ω","Gamma":"Γ","Delta":"Δ","Sigma":"Σ","Omega":"Ω","times":"×","cdot":"·","div":"÷","pm":"±","leq":"≤","geq":"≥","neq":"≠","infty":"∞","rightarrow":"→","sum":"∑","int":"∫","sqrt":"√"]
        // Exact control words only, so unknown commands are retained verbatim.
        if let regex = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)(?![A-Za-z])"#) {
            let output = NSMutableString(string: result)
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                if let range = Range(match.range(at: 1), in: result), let symbol = symbols[String(result[range])] {
                    output.replaceCharacters(in: match.range, with: symbol)
                }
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
        return result
    }
}
