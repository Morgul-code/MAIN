import Foundation

// Only an explicit UI command can propose this single synthetic action. No provider receives it.
@MainActor package final class LocalAction {
    package struct Payload: Equatable, Codable, Sendable {
        let kind: String
        package let title: String
    }
    package struct Approval: Equatable, Identifiable {
        package let id: UUID
        package let payload: Payload
        let expires: Date
    }
    private struct Receipt: Codable {
        let operation: UUID
        let created: Date
        let payload: Payload
        let decision: String
    }
    package enum Issue: Error { case invalid, denied, expired, storage }
    package enum Result { case created, exists }
    package static let sample = Payload(kind: "create_test_task", title: "Проверить план на завтра")
    private let file: URL
    private var pending: Approval?

    package init(directory: URL) {
        file = directory.appendingPathComponent("test-task.json")
    }

    package func propose(_ payload: Payload, permitted: Bool, now: Date = Date()) throws -> Approval {
        pending = nil
        guard permitted else { throw Issue.denied }
        guard payload == Self.sample else { throw Issue.invalid }
        let approval = Approval(id: UUID(), payload: payload, expires: now.addingTimeInterval(60))
        pending = approval
        return approval
    }

    package func deny() { pending = nil }

    package func exists() throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? Int.max) < 4096,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file)),
              receipt.payload == Self.sample, receipt.decision == "confirmed" else { throw Issue.storage }
        return true
    }

    package func confirm(_ approval: Approval, permitted: Bool, now: Date = Date()) throws -> Result {
        defer { pending = nil }
        guard permitted, let expected = pending, approval == expected else { throw Issue.denied }
        guard now < expected.expires, now >= expected.expires.addingTimeInterval(-60) else { throw Issue.expired }
        if try exists() { return .exists }
        let record = Receipt(operation: expected.id, created: now, payload: expected.payload, decision: "confirmed")
        let folder = file.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              attrs[.posixPermissions] as? Int == 0o700 else { throw Issue.storage }
        try JSONEncoder().encode(record).write(to: file, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        guard try exists(), let check = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file)),
              check.operation == expected.id, check.payload == expected.payload else { throw Issue.storage }
        return .created
    }
}
