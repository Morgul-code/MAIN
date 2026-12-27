import Foundation
import Testing
@testable import MainCore

@MainActor struct EngineeringFileChecksTests {
    private func check(_ input: String, path: String = "Sample.json") throws -> EngineeringFileCheckReport {
        let binding = try EngineeringPatchBinding(scopeID: UUID(), projectID: UUID(), entryID: UUID(),
                                                    readRevision: UUID(), relativePath: path)
        return try EngineeringFileChecks.check(Data(input.utf8), binding: binding)
    }

    @Test func strictJSONPositiveAndInvalidSyntax() throws {
        for valid in [#"{"a":[true,false,null,0,-0,1.25e+2],"b":"\u0061"}"#,
                      #"{"a":{},"b":{"a":1}}"#, #"{"é":1,"e\u0301":2}"#, "true", "1e999"] {
            #expect(try check(valid).jsonStatus == .accepted)
        }
        for invalid in ["", "{} {}", "[1,]", "01", "-01", "1.", "1e", "NaN", "/*x*/{}",
                        #"{"a":1,}"#, #"{"a":"\x"}"#, #"{"a":"\uZZZZ"}"#, #"{"a":"\uD800"}"#] {
            #expect(try check(invalid).jsonStatus == .malformed)
        }
        #expect(try check("{\n\"a\":1,\n}").jsonErrorLine == 3)
    }

    @Test func duplicateDecodedKeysAndStructuralLimits() throws {
        #expect(try check(#"{"a":1,"\u0061":2}"#).jsonStatus == .duplicateKey)
        #expect(try check(#"{"k":{"x":1,"x":2}}"#).jsonStatus == .duplicateKey)
        #expect(try check(String(repeating: "[", count: 40) + "0" + String(repeating: "]", count: 40)).jsonStatus == .limit)
    }

    @Test func heuristicIssuesBoundedNoSourceTextInReport() throws {
        let text = "<<<<<<< branch\nhello \r\n" + String(repeating: "a", count: 241)
        let result = try check(text, path: "Sample.swift")
        #expect(result.jsonStatus == .notJSON)
        #expect(result.findings.map(\.line) == [1,2,3])
        #expect(result.findings.map(\.kind) == [.conflictMarker,.trailingWhitespace,.longLine])
        let many = try check(String(repeating: "x \n", count: 80), path: "Sample.txt")
        #expect(many.findings.count == 64 && many.omittedFindings == 16)
    }

    @Test func exactReviewedFileCheckCannotReplayAfterChangeOrRevoke() throws {
        let (base, project) = try EngineeringInspectorFixture.make(prefix: "main-local-check-")
        defer { try? FileManager.default.removeItem(at: base) }
        let file = project.appendingPathComponent("Sample.json")
        let bytes = Data(#"{"a":1}"#.utf8)
        try bytes.write(to: file)
        let session = EngineeringReadSession(), projectID = UUID()
        try session.openSelected(project, projectID: projectID, ownerConfirmed: true)
        let index = try #require(session.index), row = try #require(index.entries.first)
        try session.readSelected(scopeID: index.scopeID, projectID: projectID, entryID: row.id, ownerConfirmed: true)
        let preview = try #require(session.preview)
        #expect(throws: EngineeringReadIssue.denied) {
            try session.checkSelectedFile(scopeID: index.scopeID, projectID: projectID, entryID: row.id,
                                          readRevision: preview.revision, ownerConfirmed: false)
        }
        try session.checkSelectedFile(scopeID: index.scopeID, projectID: projectID, entryID: row.id,
                                      readRevision: preview.revision, ownerConfirmed: true)
        let result = try #require(session.fileCheckReport)
        #expect(result.jsonStatus == .accepted && result.sha256 == EngineeringPatchHash.sha256(bytes))
        #expect(result.binding.readRevision == preview.revision && result.binding.projectID == projectID)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(throws: EngineeringPatchIssue.stalePreview) {
            try session.checkSelectedFile(scopeID: index.scopeID, projectID: UUID(), entryID: row.id,
                                          readRevision: preview.revision, ownerConfirmed: true)
        }
        #expect(session.fileCheckReport == nil)
        try Data(#"{"a":2}"#.utf8).write(to: file)
        #expect(throws: EngineeringPatchIssue.changedBase) {
            try session.checkSelectedFile(scopeID: index.scopeID, projectID: projectID, entryID: row.id,
                                          readRevision: preview.revision, ownerConfirmed: true)
        }
        session.revoke()
        #expect(session.fileCheckReport == nil && session.preview == nil)
    }
}
