import Foundation

/// Snapshot only, not a compiler, writer, or authority to act.
package struct EngineeringFileCheckReport: Equatable, Sendable {
    package enum JSONStatus: String, Sendable {
        case notJSON, accepted, malformed, duplicateKey, limit
        package var label: String {
            switch self {
            case .notJSON: "Не JSON"
            case .accepted: "JSON: синтаксис и уникальность ключей проверены"
            case .malformed: "JSON: нарушен поддерживаемый синтаксис"
            case .duplicateKey: "JSON: повтор ключа в объекте"
            case .limit: "JSON: проверка не завершена — превышен предел"
            }
        }
    }
    package struct Finding: Equatable, Sendable {
        package enum Kind: String, Sendable {
            case trailingWhitespace, longLine, conflictMarker
            package var label: String {
                switch self {
                case .trailingWhitespace: "Пробел или табуляция в конце строки"
                case .longLine: "Строка длиннее 240 байт"
                case .conflictMarker: "Возможный маркер конфликта слияния"
                }
            }
        }
        package let line: Int
        package let kind: Kind
    }
    package let binding: EngineeringPatchBinding
    package let sha256: String
    package let checkedAt: Date
    package let jsonStatus: JSONStatus
    package let jsonErrorLine: Int?
    package let findings: [Finding]
    package let omittedFindings: Int
}

enum EngineeringFileChecks {
    static func check(_ data: Data, binding: EngineeringPatchBinding) throws -> EngineeringFileCheckReport {
        guard data.count <= EngineeringReadPolicy.fileLimit else { throw EngineeringReadIssue.tooLarge }
        _ = try EngineeringReadPolicy.validateText(data)
        let bytes = Array(data)
        var findings: [EngineeringFileCheckReport.Finding] = [], omitted = 0
        func add(_ kind: EngineeringFileCheckReport.Finding.Kind, _ line: Int) {
            if findings.count < 64 { findings.append(.init(line: line, kind: kind)) }
            else { omitted += 1 }
        }
        var start = 0, line = 1
        for end in 0...bytes.count where end == bytes.count || bytes[end] == 10 {
            let stop = end > start && bytes[end - 1] == 13 ? end - 1 : end
            let row = bytes[start..<stop]
            if row.last == 32 || row.last == 9 { add(.trailingWhitespace, line) }
            if row.count > 240 { add(.longLine, line) }
            if row.starts(with: Array("<<<<<<<".utf8)) || row.starts(with: Array("=======".utf8)) ||
                row.starts(with: Array(">>>>>>>".utf8)) || row.starts(with: Array("|||||||".utf8)) { add(.conflictMarker, line) }
            start = end + 1; line += 1
        }
        var status = EngineeringFileCheckReport.JSONStatus.notJSON
        var errorLine: Int?
        if binding.relativePath.lowercased().hasSuffix(".json") {
            var parser = StrictJSON(bytes: bytes)
            do { try parser.document(); status = .accepted }
            catch let e as StrictJSON.Issue {
                switch e {
                case .invalid: status = .malformed
                case .duplicate: status = .duplicateKey
                case .limit: status = .limit
                }
                errorLine = 1 + bytes.prefix(parser.offset).filter { $0 == 10 }.count
            }
        }
        return .init(binding: binding, sha256: EngineeringPatchHash.sha256(data), checkedAt: Date(),
                     jsonStatus: status, jsonErrorLine: errorLine, findings: findings, omittedFindings: omitted)
    }

    /// Byte grammar of strict JSON (no comments, trailing commas, BOM,
    /// NaN or Infinity). Decode string tokens with Foundation only after
    /// checking escapes/control bytes; compare decoded UTF-8 key bytes,
    /// not Swift's canonical-equivalence String equality. Limit nesting
    /// and value count; no numeric conversion or whole-object allocation.
    static func validStrictResponseJSON(_ data: Data) -> Bool {
        guard data.count < 256 * 1024 else { return false }
        var scanner = StrictJSON(bytes: Array(data))
        return (try? scanner.document()) != nil
    }

    private struct StrictJSON {
        enum Issue: Error { case invalid, duplicate, limit }
        let bytes: [UInt8]
        var offset = 0
        var nodes = 0
        var peek: UInt8? { offset < bytes.count ? bytes[offset] : nil }
        mutating func take(_ byte: UInt8) -> Bool {
            guard peek == byte else { return false }
            offset += 1; return true
        }
        mutating func need(_ byte: UInt8) throws {
            guard take(byte) else { throw Issue.invalid }
        }
        mutating func ws() {
            while let b = peek, [9, 10, 13, 32].contains(b) { offset += 1 }
        }
        mutating func document() throws {
            try value(depth: 0); ws()
            guard peek == nil else { throw Issue.invalid }
        }
        mutating func value(depth: Int) throws {
            guard depth <= 32, nodes < 20_000 else { throw Issue.limit }
            nodes += 1; ws()
            guard let token = peek else { throw Issue.invalid }
            switch token {
            case 123:
                offset += 1; ws()
                if take(125) { return }
                var keys = Set<Data>()
                while true {
                    ws()
                    let key = try string()
                    guard keys.insert(key).inserted else { throw Issue.duplicate }
                    ws(); try need(58); try value(depth: depth + 1); ws()
                    if take(125) { return }
                    try need(44)
                }
            case 91:
                offset += 1; ws()
                if take(93) { return }
                while true {
                    try value(depth: depth + 1); ws()
                    if take(93) { return }
                    try need(44)
                }
            case 34: _ = try string()
            case 116: try literal("true")
            case 102: try literal("false")
            case 110: try literal("null")
            case 45, 48...57: try number()
            default: throw Issue.invalid
            }
        }
        mutating func literal(_ text: String) throws {
            for b in text.utf8 { try need(b) }
        }
        mutating func string() throws -> Data {
            let start = offset
            try need(34)
            while let b = peek {
                offset += 1
                if b == 34 {
                    guard let decoded = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<offset])) else { throw Issue.invalid }
                    return Data(decoded.utf8)
                }
                guard b >= 32 else { throw Issue.invalid }
                if b == 92 {
                    guard let esc = peek else { throw Issue.invalid }
                    offset += 1
                    if esc == 117 {
                        for _ in 0..<4 {
                            guard let h = peek, (48...57).contains(h) || (65...70).contains(h) || (97...102).contains(h) else { throw Issue.invalid }
                            offset += 1
                        }
                    } else if ![34, 47, 92, 98, 102, 110, 114, 116].contains(esc) { throw Issue.invalid }
                }
            }
            throw Issue.invalid
        }
        mutating func digits(required: Bool) throws {
            let start = offset
            while let b = peek, (48...57).contains(b) { offset += 1 }
            if required && offset == start { throw Issue.invalid }
        }
        mutating func number() throws {
            _ = take(45)
            if !take(48) {
                guard let b = peek, (49...57).contains(b) else { throw Issue.invalid }
                try digits(required: true)
            }
            if take(46) { try digits(required: true) }
            if take(101) || take(69) {
                if !take(43) { _ = take(45) }
                try digits(required: true)
            }
        }
    }
}
