import Foundation
import Testing
@testable import MainCore

@MainActor struct EngineeringReadNativeTests {
    private func fixture() throws -> (URL, URL) {
        // Canonicalize ONLY the synthetic test temp base: on macOS /var is
        // normally a symlink, which the production inspector must reject.
        // Darwin's per-user temporary path may use system aliases or
        // symlinked ancestors even after URL canonicalization. Keep the
        // production nofollow policy intact: use a unique owned synthetic
        // directory under the test process home on macOS only.
        #if os(macOS)
        let fixtureRoot = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        #else
        let fixtureRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        #endif
        let base = fixtureRoot.appendingPathComponent("main-inspector-" + UUID().uuidString)
        let project = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        return (base, project)
    }
    private func write(_ text: String, _ url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    @Test func metadataSkipsHiddenLinksHardlinksAndCredentialFilesThenReadsOnlySelectedRow() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let source = project.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let safe = "let answer = 2 + 2\n"
        try write(safe, source.appendingPathComponent("Example.swift"))
        try write("", project.appendingPathComponent("Empty.txt"))
        try write("fixture", project.appendingPathComponent(".env"))
        try write("fixture", project.appendingPathComponent("credentials.json"))
        try write("fixture", project.appendingPathComponent("keys.txt"))
        let dependency = project.appendingPathComponent("node_modules")
        try FileManager.default.createDirectory(at: dependency, withIntermediateDirectories: false)
        try write("fixture", dependency.appendingPathComponent("Skip.js"))
        try Data(repeating: 65, count: EngineeringReadPolicy.fileLimit + 1).write(to: project.appendingPathComponent("Big.txt"))
        let outside = base.appendingPathComponent("outside.swift")
        try write("outside fixture", outside)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("Linked.swift"), withDestinationURL: outside)
        try FileManager.default.linkItem(at: outside, to: project.appendingPathComponent("Hard.swift"))
        let externalFolder = base.appendingPathComponent("outsideFolder")
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: false)
        try write("outside fixture", externalFolder.appendingPathComponent("Hidden.swift"))
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("LinkedDir"), withDestinationURL: externalFolder)

        let session = EngineeringReadSession(), ownerProject = UUID()
        #expect(throws: EngineeringReadIssue.denied) {
            try session.openSelected(project, projectID: ownerProject, ownerConfirmed: false)
        }
        try session.openSelected(project, projectID: ownerProject, ownerConfirmed: true)
        let index = try #require(session.index)
        #expect(index.entries.map(\.relativePath) == ["Empty.txt", "src/Example.swift"])
        #expect(index.omitted >= 7 && session.preview == nil)
        let entry = try #require(index.entries.first(where: { $0.relativePath == "src/Example.swift" }))
        #expect(throws: EngineeringReadIssue.denied) {
            try session.readSelected(scopeID: index.scopeID, projectID: ownerProject, entryID: entry.id, ownerConfirmed: false)
        }
        try session.readSelected(scopeID: index.scopeID, projectID: ownerProject, entryID: entry.id, ownerConfirmed: true)
        #expect(session.preview?.text == safe)
        session.clearPreview()
        #expect(session.preview == nil)
        try session.refresh(projectID: ownerProject, ownerConfirmed: true)
        #expect(throws: EngineeringReadIssue.staleSelection) {
            try session.readSelected(scopeID: index.scopeID, projectID: ownerProject, entryID: entry.id, ownerConfirmed: true)
        }
        session.revoke()
        #expect(!session.isOpen && session.preview == nil && session.index == nil)
    }

    @Test func symlinkInAnySelectedRootAncestorDenied() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let parent = project.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try write("fixture", parent.appendingPathComponent("Example.swift"))
        let linked = base.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: project)
        let session = EngineeringReadSession(), id = UUID()
        for unsafe in [linked, linked.appendingPathComponent("nested")] {
            #expect(throws: EngineeringReadIssue.unsafeRoot) { try session.openSelected(unsafe, projectID: id, ownerConfirmed: true) }
            #expect(!session.isOpen)
        }
        try session.openSelected(parent, projectID: id, ownerConfirmed: true)
        #expect(session.index?.entries.map(\.relativePath) == ["Example.swift"])
    }

    @Test func changedIdentityAndSymlinkSwapNeverExposeReplacement() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let file = project.appendingPathComponent("Example.swift")
        try write("let value = 2\n", file)
        let session = EngineeringReadSession(), id = UUID()
        try session.openSelected(project, projectID: id, ownerConfirmed: true)
        let index = try #require(session.index)
        let row = try #require(index.entries.first)
        let outside = base.appendingPathComponent("Outside.swift")
        try write("outside fixture", outside)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(throws: EngineeringReadIssue.changed) {
            try session.readSelected(scopeID: index.scopeID, projectID: id, entryID: row.id, ownerConfirmed: true)
        }
        #expect(session.preview == nil)
        try FileManager.default.removeItem(at: file)
        try write("let value = 3\n", file)
        try session.refresh(projectID: id, ownerConfirmed: true)
        let second = try #require(session.index)
        let current = try #require(second.entries.first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        #expect(throws: EngineeringReadIssue.changed) {
            try session.readSelected(scopeID: second.scopeID, projectID: id, entryID: current.id, ownerConfirmed: true)
        }
        #expect(session.preview == nil)
    }

    @Test func secretAndUnsupportedTextBlockedOnlyAfterExplicitSelection() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        try write("api_key = \"fictional-demo-credential\"", project.appendingPathComponent("Example.py"))
        try Data([0xff, 0x00, 0x12]).write(to: project.appendingPathComponent("Binary.swift"))
        let session = EngineeringReadSession(), id = UUID()
        try session.openSelected(project, projectID: id, ownerConfirmed: true)
        let index = try #require(session.index)
        #expect(index.entries.count == 2 && session.preview == nil)
        for entry in index.entries {
            let expected: EngineeringReadIssue = entry.relativePath == "Example.py" ? .sensitiveText : .unsupportedText
            #expect(throws: expected) {
                try session.readSelected(scopeID: index.scopeID, projectID: id, entryID: entry.id, ownerConfirmed: true)
            }
            #expect(session.preview == nil)
        }
    }

    @Test func swappedNestedAncestorAndDepthBoundaryFailClosed() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let nested = project.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try write("let value = 2", nested.appendingPathComponent("Example.swift"))
        var deep = project
        for i in 0...EngineeringReadPolicy.depthLimit {
            deep = deep.appendingPathComponent("Level" + String(i))
        }
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try write("fixture", deep.appendingPathComponent("TooDeep.swift"))
        let session = EngineeringReadSession(), id = UUID()
        try session.openSelected(project, projectID: id, ownerConfirmed: true)
        let index = try #require(session.index)
        #expect(index.truncated && index.entries.map(\.relativePath) == ["src/Example.swift"])
        let row = try #require(index.entries.first)
        let moved = project.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: nested, to: moved)
        try FileManager.default.createSymbolicLink(at: nested, withDestinationURL: moved)
        #expect(throws: EngineeringReadIssue.changed) {
            try session.readSelected(scopeID: index.scopeID, projectID: id, entryID: row.id, ownerConfirmed: true)
        }
        #expect(session.preview == nil)
    }

    @Test func boundedEnumerationCannotOpenUnlistedOrWrongProject() throws {
        let (base, project) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        for i in 0..<(EngineeringReadPolicy.resultLimit + 6) {
            try write("let value = 1", project.appendingPathComponent("Example-\(i).swift"))
        }
        let session = EngineeringReadSession(), id = UUID()
        try session.openSelected(project, projectID: id, ownerConfirmed: true)
        let index = try #require(session.index)
        #expect(index.entries.count == EngineeringReadPolicy.resultLimit && index.truncated)
        let row = try #require(index.entries.first)
        #expect(throws: EngineeringReadIssue.staleSelection) {
            try session.readSelected(scopeID: index.scopeID, projectID: UUID(), entryID: row.id, ownerConfirmed: true)
        }
        #expect(throws: EngineeringReadIssue.staleSelection) {
            try session.readSelected(scopeID: index.scopeID, projectID: id, entryID: UUID(), ownerConfirmed: true)
        }
        #expect(session.preview == nil)
    }
}
