import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

package enum EngineeringPatchIssue: Error, Equatable, Sendable {
    case denied, stalePreview, changedBase, executable, noChanges, tooComplex, unsupportedLineEnding, changedReplacement, unsafeHandoffPath
}

package enum EngineeringPatchLineEnding: String, Sendable {
    case lf = "LF", crlf = "CRLF", none = "EOF"
}
package enum EngineeringPatchRowKind: String, Sendable {
    case unchanged = " ", removed = "−", added = "+"
}

/// Exact byte-preserving line diff; UI displays all rows, never silently
/// truncates changes. Bytes reconstruct input including final newline.
package struct EngineeringPatchRow: Equatable, Identifiable, Sendable {
    package let id: Int
    package let kind: EngineeringPatchRowKind
    package let oldLine: Int?
    package let newLine: Int?
    package let text: String
    package let ending: EngineeringPatchLineEnding
    package let byteCount: Int

    /// Expose spaces, tabs, non-ASCII whitespace, combining marks, and line
    /// endings rather than hiding whitespace/normalization-only changes.
    package var visibleText: String {
        var visible = ""
        for scalar in text.unicodeScalars {
            if scalar.value == 32 { visible += "·" }
            else if scalar.value == 9 { visible += "⇥" }
            else if CharacterSet.whitespaces.contains(scalar) ||
                [.nonspacingMark, .spacingMark, .enclosingMark].contains(scalar.properties.generalCategory) {
                visible += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else { visible.unicodeScalars.append(scalar) }
        }
        return visible
    }
    package var utf8Data: Data {
        var data = Data(text.utf8)
        switch ending {
        case .lf: data.append(10)
        case .crlf: data.append(contentsOf: [13,10])
        case .none: break
        }
        return data
    }
}

package struct EngineeringPatchBinding: Equatable, Sendable {
    package let scopeID: UUID
    package let projectID: UUID
    package let entryID: UUID
    package let readRevision: UUID
    package let relativePath: String
    init(scopeID: UUID, projectID: UUID, entryID: UUID, readRevision: UUID, relativePath: String) throws {
        guard EngineeringReadPolicy.relativeComponents(relativePath) != nil else { throw EngineeringReadIssue.unsafePath }
        self.scopeID = scopeID; self.projectID = projectID; self.entryID = entryID
        self.readRevision = readRevision; self.relativePath = relativePath
    }
}

/// Volatile preview only. No Codable, file URL, writer, or executable action.
package struct EngineeringPatchPreview: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let binding: EngineeringPatchBinding
    package let baseSHA256: String
    package let replacementSHA256: String
    package let baseBytes: Int
    package let replacementBytes: Int
    package let rows: [EngineeringPatchRow]
    package var added: Int { rows.filter { $0.kind == .added }.count }
    package var removed: Int { rows.filter { $0.kind == .removed }.count }
}

package struct EngineeringPatchVerification: Equatable, Sendable {
    package let previewID: UUID
    package let checkedAt: Date
    package let baseSHA256: String
    package let replacementSHA256: String
    // Verification is a snapshot observation, never a capability to write.
}

enum EngineeringPatchHash {
    static func sha256(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return portableDigest(data).map { String(format: "%02x", $0) }.joined()
        #endif
    }

    /// Portable test digest (FIPS 180-4 SHA-256) for Linux where CryptoKit
    /// is absent. macOS production uses CryptoKit above. No cryptographic
    /// authorization, key storage, signature or encryption depends on this.
    private static func portableDigest(_ data: Data) -> [UInt8] {
        let constants: [UInt32] = [
            0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
            0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
            0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
            0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
            0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
            0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
            0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
            0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
        ]
        var state: [UInt32] = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]
        var bytes = Array(data)
        let bitCount = UInt64(bytes.count) &* 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: bitCount >> shift)) }
        func rotate(_ x: UInt32, _ n: Int) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for offset in stride(from: 0, to: bytes.count, by: 64) {
            var words = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let j = offset + i * 4
                words[i] = UInt32(bytes[j]) << 24 | UInt32(bytes[j+1]) << 16 | UInt32(bytes[j+2]) << 8 | UInt32(bytes[j+3])
            }
            for i in 16..<64 {
                let s0 = rotate(words[i-15],7) ^ rotate(words[i-15],18) ^ (words[i-15] >> 3)
                let s1 = rotate(words[i-2],17) ^ rotate(words[i-2],19) ^ (words[i-2] >> 10)
                words[i] = words[i-16] &+ s0 &+ words[i-7] &+ s1
            }
            var a=state[0], b=state[1], c=state[2], d=state[3], e=state[4], f=state[5], g=state[6], h=state[7]
            for i in 0..<64 {
                let s1 = rotate(e,6) ^ rotate(e,11) ^ rotate(e,25)
                let choose = (e & f) ^ (~e & g)
                let t1 = h &+ s1 &+ choose &+ constants[i] &+ words[i]
                let s0 = rotate(a,2) ^ rotate(a,13) ^ rotate(a,22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ majority
                h=g; g=f; f=e; e=d &+ t1; d=c; c=b; b=a; a=t1 &+ t2
            }
            for (i,value) in [a,b,c,d,e,f,g,h].enumerated() { state[i] = state[i] &+ value }
        }
        return state.flatMap { value in [24,16,8,0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    }
}

package enum EngineeringPatchPolicy {
    package static let lineLimit = 512
    package static let lineByteLimit = 4_096

    private struct Line: Equatable {
        let data: Data
        let text: String
        let ending: EngineeringPatchLineEnding
        static func == (lhs: Line, rhs: Line) -> Bool { lhs.data == rhs.data }
    }

    /// Split on bytes, not Swift grapheme/String equality. CRLF and final
    /// newline are distinct; reject lone CR rather than concealing changes.
    private static func lines(_ data: Data) throws -> [Line] {
        var result: [Line] = []
        var current = Data()
        func append(_ content: Data, ending: EngineeringPatchLineEnding) throws {
            guard result.count < lineLimit, content.count <= lineByteLimit else { throw EngineeringPatchIssue.tooComplex }
            guard !content.contains(13), let value = String(data: content, encoding: .utf8) else {
                throw EngineeringPatchIssue.unsupportedLineEnding
            }
            var bytes = content
            if ending == .lf { bytes.append(10) }
            else if ending == .crlf { bytes.append(contentsOf: [13,10]) }
            result.append(Line(data: bytes, text: value, ending: ending))
        }
        for byte in data {
            if byte == 10 {
                if current.last == 13 {
                    current.removeLast()
                    try append(current, ending: .crlf)
                } else { try append(current, ending: .lf) }
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(byte)
                guard current.count <= lineByteLimit + 1 else { throw EngineeringPatchIssue.tooComplex }
            }
        }
        if !current.isEmpty { try append(current, ending: .none) }
        return result
    }

    /// Export only a full, already byte-reconstructable single-file diff.
    /// No path quoting ambiguity, no metadata/mode changes or binary patch.
    /// Preserve CRLF bytes and explicit EOF markers in unified format.
    static func unifiedHandoff(_ patch: EngineeringPatchPreview) throws -> String {
        let path = patch.binding.relativePath
        guard path.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                                   (48...57).contains($0) || [45,46,47,95].contains($0) }) else {
            throw EngineeringPatchIssue.unsafeHandoffPath
        }
        let old = patch.rows.filter { $0.kind != .added }
        let new = patch.rows.filter { $0.kind != .removed }
        let oldBytes = old.reduce(into: Data()) { $0.append($1.utf8Data) }
        let newBytes = new.reduce(into: Data()) { $0.append($1.utf8Data) }
        guard EngineeringPatchHash.sha256(oldBytes) == patch.baseSHA256,
              EngineeringPatchHash.sha256(newBytes) == patch.replacementSHA256,
              oldBytes.count == patch.baseBytes, newBytes.count == patch.replacementBytes,
              oldBytes != newBytes else { throw EngineeringPatchIssue.changedBase }
        var result = Data(("--- a/" + path + "\n+++ b/" + path + "\n@@ -" +
            (old.isEmpty ? "0" : "1") + "," + String(old.count) + " +" +
            (new.isEmpty ? "0" : "1") + "," + String(new.count) + " @@\n").utf8)
        for row in patch.rows {
            result.append(row.kind == .removed ? 45 : row.kind == .added ? 43 : 32)
            result.append(row.utf8Data)
            if row.ending == .none {
                result.append(contentsOf: "\n\\ No newline at end of file\n".utf8)
            }
            guard result.count <= EngineeringCreatePolicy.limit else { throw EngineeringPatchIssue.tooComplex }
        }
        let output = try EngineeringReadPolicy.validateText(result)
        guard Data(output.utf8) == result else { throw EngineeringPatchIssue.unsupportedLineEnding }
        return output
    }

    /// Build a complete deterministic LCS line diff. Both inputs are bounded
    /// UTF-8/secret-screened, max 512 lines × 512 lines. No hidden overflow
    /// or truncated hunks; larger material is deliberately unsupported.
    static func prepare(binding: EngineeringPatchBinding, base: Data, replacement: Data) throws -> EngineeringPatchPreview {
        _ = try EngineeringReadPolicy.validateText(base)
        _ = try EngineeringReadPolicy.validateText(replacement)
        guard base != replacement else { throw EngineeringPatchIssue.noChanges }
        let old = try lines(base), new = try lines(replacement)
        let columns = new.count + 1
        var dp = [Int](repeating: 0, count: (old.count + 1) * columns)
        if !old.isEmpty && !new.isEmpty {
            for i in stride(from: old.count - 1, through: 0, by: -1) {
                for j in stride(from: new.count - 1, through: 0, by: -1) {
                    let k = i * columns + j
                    dp[k] = old[i] == new[j] ? 1 + dp[k + columns + 1] : max(dp[k + columns], dp[k + 1])
                }
            }
        }
        var rows: [EngineeringPatchRow] = []
        var i = 0, j = 0
        func row(_ value: Line, kind: EngineeringPatchRowKind, oldNumber: Int?, newNumber: Int?) -> EngineeringPatchRow {
            EngineeringPatchRow(id: rows.count, kind: kind, oldLine: oldNumber, newLine: newNumber,
                text: value.text, ending: value.ending, byteCount: value.data.count)
        }
        while i < old.count || j < new.count {
            if i < old.count && j < new.count && old[i] == new[j] {
                rows.append(row(old[i], kind: .unchanged, oldNumber: i+1, newNumber: j+1)); i += 1; j += 1
            } else if i < old.count && (j == new.count || dp[(i+1)*columns+j] >= dp[i*columns+j+1]) {
                rows.append(row(old[i], kind: .removed, oldNumber: i+1, newNumber: nil)); i += 1
            } else {
                rows.append(row(new[j], kind: .added, oldNumber: nil, newNumber: j+1)); j += 1
            }
        }
        // Defense against text decoding that might silently normalize or
        // discard UTF-8 bytes (e.g. BOM). Refuse rather than misrepresent.
        let rebuiltOld = rows.filter { $0.kind != .added }.reduce(into: Data()) { $0.append($1.utf8Data) }
        let rebuiltNew = rows.filter { $0.kind != .removed }.reduce(into: Data()) { $0.append($1.utf8Data) }
        guard rebuiltOld == base, rebuiltNew == replacement else { throw EngineeringPatchIssue.unsupportedLineEnding }
        return EngineeringPatchPreview(id: UUID(), binding: binding, baseSHA256: EngineeringPatchHash.sha256(base),
            replacementSHA256: EngineeringPatchHash.sha256(replacement), baseBytes: base.count,
            replacementBytes: replacement.count, rows: rows)
    }
}
