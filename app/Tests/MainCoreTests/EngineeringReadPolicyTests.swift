import Foundation
import Testing
@testable import MainCore

struct EngineeringReadPolicyTests {
    @Test func strictRelativeAndRootChoiceRules() {
        for unsafe in ["", "/", "../source.swift", "src/../source.swift", "/tmp/source.swift", "src//source.swift",
                       "src\\source.swift", "src/a%2fb.swift", ".git/config", ".env", "node_modules/a.js",
                       "src/.hidden.swift", "src/secret.swift", "src/Credentials.JSON", "src/id_rsa",
                       "src/api-key.json", "src/keys.txt", "src/auth.json", "config.json", "config.prod.json",
                       "src/" + "sk-" + "or-v1-fixturetoken123456.swift", "settings.local.yaml",
                       "src/a.pem", "src/a.jpg", "src/launch.app/a.swift", "src/build/a.swift", "src/a b.swift",
                       "src/релиз.swift", "src//x.swift"] {
            #expect(EngineeringReadPolicy.relativeComponents(unsafe) == nil)
        }
        for safe in ["Sources/Example.swift", "src/index.ts", "README.md", "Makefile", "src/model-test.py", "docs/guide.txt"] {
            #expect(EngineeringReadPolicy.relativeComponents(safe) != nil)
        }
        for unsafe in ["/", "/Users", "/Users/owner", "/Users/" + "owner/Desktop", "/Users/" + "owner/Documents",
                       "/Users/" + "owner/.ssh/project", "/Users/" + "owner/Library/Application Support/project",
                       "/private/etc/project", "/System/Library/project", "/Users/" + "owner//project",
                       "/Users/" + "owner/../project", "/tmp/project/", "/Users/" + "owner/credentials/project"] {
            #expect(EngineeringReadPolicy.rootComponents(unsafe) == nil)
        }
        #expect(EngineeringReadPolicy.rootComponents("/Users/" + "owner/Desktop/Example Project") == ["Users","owner","Desktop","Example Project"])
        #expect(EngineeringReadPolicy.rootComponents("/Users/" + "owner/Проекты/Учебный") != nil)
    }

    @Test func directoryURLHintAllowsOnlyOneTrailingSlashWithoutRelaxingRawPolicy() {
        let safe = "/Users/" + "owner/Desktop/Example Project"
        #expect(EngineeringReadPolicy.rootComponents(safe + "/") == nil)
        #expect(EngineeringReadPolicy.pickerRootComponents(safe + "/", directoryHint: true) ==
            EngineeringReadPolicy.rootComponents(safe))
        #expect(EngineeringReadPolicy.pickerRootComponents(safe + "/", directoryHint: false) == nil)
        #expect(EngineeringReadPolicy.pickerRootComponents(safe + "//", directoryHint: true) == nil)
        #expect(EngineeringReadPolicy.pickerRootComponents(safe + "/../", directoryHint: true) == nil)
        #expect(EngineeringReadPolicy.pickerRootComponents("/", directoryHint: true) == nil)
        #expect(EngineeringReadPolicy.pickerRootComponents("/Users/" + "owner/.ssh/project/", directoryHint: true) == nil)
    }

    @Test func volatileIndexRequiresExactScopeProjectRowAndConfirmation() throws {
        let project = UUID(), scope = UUID(), row = try EngineeringReadEntry(relativePath: "src/Example.swift", byteCount: 8)
        let index = try EngineeringReadIndex(scopeID: scope, projectID: project, entries: [row], truncated: false, omitted: 0)
        #expect(try index.selected(scopeID: scope, projectID: project, entryID: row.id, ownerConfirmed: true) == row)
        #expect(throws: EngineeringReadIssue.denied) {
            _ = try index.selected(scopeID: scope, projectID: project, entryID: row.id, ownerConfirmed: false)
        }
        for (s,p,e) in [(UUID(), project, row.id), (scope, UUID(), row.id), (scope, project, UUID())] {
            #expect(throws: EngineeringReadIssue.staleSelection) {
                _ = try index.selected(scopeID: s, projectID: p, entryID: e, ownerConfirmed: true)
            }
        }
        #expect(throws: EngineeringReadIssue.unsafePath) { _ = try EngineeringReadEntry(relativePath: "../read.swift", byteCount: 1) }
        #expect(throws: EngineeringReadIssue.unsafePath) { _ = try EngineeringReadEntry(relativePath: "safe.swift", byteCount: 65_537) }
        #expect(throws: EngineeringReadIssue.unsafePath) {
            _ = try EngineeringReadIndex(scopeID: scope, projectID: project, entries: [row, row], truncated: false, omitted: 0)
        }
    }

    @Test func textSizeUTF8AndCredentialScreenFailClosed() throws {
        let safe = "let answer = 2 + 2\n// пример\n"
        #expect(try EngineeringReadPolicy.validateText(Data(safe.utf8)) == safe)
        #expect(try EngineeringReadPolicy.validateText(Data()) == "")
        #expect(throws: EngineeringReadIssue.tooLarge) {
            _ = try EngineeringReadPolicy.validateText(Data(repeating: 65, count: 65_537))
        }
        for bytes in [Data([0xff, 0x00]), Data("a\0b".utf8), Data("x\u{202E}y".utf8)] {
            #expect(throws: EngineeringReadIssue.unsupportedText) { _ = try EngineeringReadPolicy.validateText(bytes) }
        }
        for secret in [
            "client_secret = \"fixture-not-real\"",
            "let api_key = " + "\"synthetic-example-key\"",
            "password: fixture-password", "token = \"fictional-token\"",
            "Authorization: Bearer " + "synthetic-token-value",
            "-----BEGIN OPENSSH " + "PRIVATE KEY-----",
            "sk-" + "or-v1-syntheticexample0123456789",
            "https://fakeuser:fakepassword" + "@" + "example.invalid",
            "file:///Users/" + "example/fake",
            "eyJ" + "abcdefghijk.abcdefghijk.abcdefghijk"
        ] {
            #expect(throws: EngineeringReadIssue.sensitiveText) { _ = try EngineeringReadPolicy.validateText(Data(secret.utf8)) }
        }
    }
}
