import Foundation
import Testing
@testable import MainCore

struct EngineeringPatchPolicyTests {
    private func binding() throws -> EngineeringPatchBinding {
        try .init(scopeID: UUID(), projectID: UUID(), entryID: UUID(), readRevision: UUID(), relativePath: "src/Example.swift")
    }
    private func preview(_ a: String, _ b: String) throws -> EngineeringPatchPreview {
        try EngineeringPatchPolicy.prepare(binding: binding(), base: Data(a.utf8), replacement: Data(b.utf8))
    }
    private func reconstructed(_ preview: EngineeringPatchPreview, excluding: EngineeringPatchRowKind) -> Data {
        preview.rows.filter { $0.kind != excluding }.reduce(into: Data()) { $0.append($1.utf8Data) }
    }
    @Test func standardDigestVectors() {
        #expect(EngineeringPatchHash.sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(EngineeringPatchHash.sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(EngineeringPatchHash.sha256(Data(repeating: 97, count: 1000)) == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }
    @Test func completeDiffReconstructsBothExactInputs() throws {
        let a = "let answer = 1\n// comment\nreturn answer\n"
        let b = "let answer = 2\n// comment\nreturn answer\n// extra\n"
        let diff = try preview(a, b)
        #expect(diff.removed == 1 && diff.added == 2)
        #expect(diff.rows.map(\.kind) == [.removed,.added,.unchanged,.unchanged,.added])
        #expect(reconstructed(diff, excluding: .added) == Data(a.utf8))
        #expect(reconstructed(diff, excluding: .removed) == Data(b.utf8))
        #expect(diff.baseBytes == a.utf8.count && diff.replacementBytes == b.utf8.count)
        #expect(diff.baseSHA256 != diff.replacementSHA256)
        #expect(diff.rows.first?.visibleText == "let·answer·=·1")
    }
    @Test func whitespaceLineEndingAndUnicodeByteChangesVisible() throws {
        let a = "let x = 1\r\n\t// café\nend"
        let b = "let x = 1\n // cafe\u{301}\nend\n"
        let diff = try preview(a,b)
        #expect(diff.removed == 3 && diff.added == 3)
        #expect(reconstructed(diff, excluding: .added) == Data(a.utf8))
        #expect(reconstructed(diff, excluding: .removed) == Data(b.utf8))
        #expect(diff.rows.contains { $0.ending == .crlf && $0.kind == .removed })
        #expect(diff.rows.contains { $0.ending == .none && $0.kind == .removed })
        #expect(diff.rows.contains { $0.visibleText.hasPrefix("⇥") && $0.kind == .removed })
        #expect(diff.rows.contains { $0.visibleText.contains("\\u{301}") && $0.kind == .added })
        let canonical = try preview("é", "e\u{301}")
        #expect(canonical.added == 1 && canonical.removed == 1)
        #expect(canonical.baseSHA256 != canonical.replacementSHA256)
    }
    @Test func completeEmptyReplacementAllowedButNoChangesAndLimitsDenied() throws {
        let removed = try preview("one\n", "")
        #expect(removed.rows.count == 1 && removed.removed == 1 && removed.added == 0)
        let added = try preview("", "one\n")
        #expect(added.rows.count == 1 && added.added == 1 && added.removed == 0)
        #expect(throws: EngineeringPatchIssue.noChanges) { _ = try preview("same", "same") }
        #expect(throws: EngineeringPatchIssue.tooComplex) {
            _ = try preview(String(repeating: "A\n", count: 513), "short")
        }
        #expect(throws: EngineeringPatchIssue.tooComplex) {
            _ = try preview("short", String(repeating: "A", count: 4_097))
        }
        #expect(throws: EngineeringPatchIssue.unsupportedLineEnding) { _ = try preview("one\rtwo", "two") }
        #expect(throws: EngineeringReadIssue.tooLarge) {
            _ = try preview("short", String(repeating: "A", count: 65_537))
        }
        let syntheticSecret = "api_" + "key = " + "\"fictional-not-real-credential\""
        #expect(throws: EngineeringReadIssue.sensitiveText) { _ = try preview("short", syntheticSecret) }
    }
}
