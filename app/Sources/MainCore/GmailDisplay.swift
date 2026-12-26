import Foundation

/// Pure, noninteractive presentation. Raw headers remain available for detail.
package enum GmailDisplay {
    package static func senderName(_ raw: String) -> String {
        guard let index = raw.lastIndex(of: "<"), raw.hasSuffix(">") else { return raw }
        let name = raw[..<index].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return name.isEmpty ? String(raw[raw.index(after: index)..<raw.index(before: raw.endIndex)]) : name
    }

    package static func shortDate(_ raw: String, now: Date = .now, zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        let date = ["EEE, dd MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z",
                    "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"].lazy.compactMap { format in
            formatter.dateFormat = format
            return formatter.date(from: raw.components(separatedBy: " (").first ?? raw)
        }.first
        guard let date else { return raw }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" :
            (calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "d MMM" : "d MMM yyyy")
        return formatter.string(from: date)
    }

    /// Convert HTML to inert plain text, never using a browser, external URL,
    /// attributed HTML importer, attachment or decrypted outside resource.
    /// Drop attributes entirely and suppress non-content elements. Reject
    /// malformed/unbounded input rather than attempting to display raw markup.
    static func htmlText(_ html: String) -> String? {
        guard html.utf8.count <= 400_000, html.contains("<"), html.contains(">") else { return nil }
        let suppressed = Set(["head","script","style","iframe","object","svg","noscript","template","title"])
        let blocks = Set(["p","div","section","article","header","footer","blockquote","h1","h2","h3","h4","h5","h6","table","tr","ul","ol"])
        var hidden: [String] = []
        var result = ""
        var index = html.startIndex
        var sawTag = false
        var chunks = 0
        while index < html.endIndex {
            chunks += 1
            guard chunks <= 8_000 else { return nil }
            if html[index] != "<" {
                let end = html[index...].firstIndex(of: "<") ?? html.endIndex
                if hidden.isEmpty {
                    let chunk = String(html[index..<end]).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    result += entities(chunk)
                }
                index = end
                continue
            }
            if html[index...].hasPrefix("<!--") {
                guard let end = html[index...].range(of: "-->") else { return nil }
                index = end.upperBound
                continue
            }
            var end = html.index(after: index)
            var quote: Character?
            while end < html.endIndex {
                let ch = html[end]
                if let active = quote {
                    if ch == active { quote = nil }
                } else if ch == "\"" || ch == "'" { quote = ch }
                else if ch == ">" { break }
                else if ch == "<" { return nil }
                end = html.index(after: end)
            }
            guard end < html.endIndex, quote == nil else { return nil }
            let raw = html[html.index(after: index)..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            index = html.index(after: end)
            if raw.hasPrefix("!") || raw.hasPrefix("?") { continue }
            let closing = raw.hasPrefix("/")
            let name = String((closing ? raw.dropFirst() : raw[...]).prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }).lowercased()
            guard !name.isEmpty else { return nil }
            sawTag = true
            if !hidden.isEmpty {
                if closing && hidden.last == name { hidden.removeLast() }
                else if !closing && suppressed.contains(name) && !raw.hasSuffix("/") { hidden.append(name) }
                continue
            }
            if suppressed.contains(name) {
                if !closing && !raw.hasSuffix("/") { hidden.append(name) }
                continue
            }
            if name == "br" { result += "\n" }
            else if name == "li" { result += closing ? "\n" : "\n• " }
            else if blocks.contains(name) { result += "\n\n" }
            else if name == "td" || name == "th" { result += "  " }
            if result.utf8.count > 80_000 { break }
        }
        guard sawTag, hidden.isEmpty else { return nil }
        let clean = result.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n[ \t]+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func entities(_ text: String) -> String {
        let regex = try! NSRegularExpression(pattern: #"&(?:#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z]{2,12});"#)
        let names = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","ndash":"–","mdash":"—","bull":"•","hellip":"…","laquo":"«","raquo":"»","rsquo":"’","lsquo":"‘","ldquo":"“","rdquo":"”"]
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let name = String(text[range].dropFirst().dropLast())
            var decoded = names[name]
            if name.hasPrefix("#") {
                let raw = name.dropFirst()
                let hexadecimal = raw.first == "x" || raw.first == "X"
                if let code = UInt32(hexadecimal ? String(raw.dropFirst()) : String(raw), radix: hexadecimal ? 16 : 10),
                   let scalar = UnicodeScalar(code), !CharacterSet.controlCharacters.contains(scalar) {
                    decoded = String(scalar)
                }
            }
            if let decoded { result.replaceCharacters(in: match.range, with: decoded) }
        }
        return String(result)
    }
}
